#!/bin/zsh
# Single-file installer for PenRemote v1.2.0 (OPPO Pencil 2 / OnePlus Pencil macOS companion).

set -euo pipefail

DEST="${HOME}/erhai-pen-remote"
/bin/mkdir -p "$DEST"

/bin/cat > "${DEST}/PenRemote.m" <<'__PENREMOTE_EOF_PENREMOTE_M__'
// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Nomothings
//
// PenRemote.m (v1.2.0) — macOS companion for OPPO Pencil 2 / OnePlus Pencil on native macOS tablets
// (onepluspad-2pro-macos):
//
// 1) Side-button customizable remote (BLE HID F21 -> F20 -> CGEventTap):
//      - Voice (WeType) preset:      1x = Left Option, 2x = Return
//      - Voice (macOS Dictation):    1x = Double Left Control, 2x = Return
//      - Presentation (PPT) preset:  1x = Right Arrow, 2x = Left Arrow
//      - Zero-latency single click:  1x = immediate active single-click binding (0ms wait)
//      - Custom bindings:            Interactive key/modifier recorder for both 1x and 2x clicks
//
// 2) Pen-tip natural scroll + long-press select (filters strictly on ErhaiPenService
//    NX_SUBTYPE_TABLET_POINT; zero interference with fingers, mouse, or trackpad):
//      - Tap (< holdMs, <= 7pt):                Native click / double-click / triple-click
//      - Direct drag (> 7pt before holdMs):     1:1 pixel scroll + frame-rate-independent momentum
//      - Hold >= holdMs (0.20/0.26/0.35s):      Accent ring pulse -> native text selection / drag
//      - Interactive controls (menu bar / scrollbar / slider / splitter / titlebar): instant drag
//      - Drawing & note apps (built-in + per-app menu toggle): native pressure/tilt passthrough

#import <AppKit/AppKit.h>
#import <ApplicationServices/ApplicationServices.h>
#include <math.h>
#include <stdbool.h>
#include <stdint.h>

static const int64_t kPREventTag = 0x50454E52; // 'PENR'
static const CGKeyCode kPRTriggerVK = 0x5A;    // kVK_F20
static const CGKeyCode kPRLeftOptionVK = 0x3A; // kVK_Option
static const CGKeyCode kPRLeftCtrlVK = 0x3B;   // kVK_Control
static const CGKeyCode kPRReturnVK = 0x24;     // kVK_Return
static const CGKeyCode kPRLeftArrowVK = 0x7B;  // kVK_LeftArrow
static const CGKeyCode kPRRightArrowVK = 0x7C; // kVK_RightArrow
static const CGKeyCode kPREscapeVK = 0x35;     // kVK_Escape

static const CGEventFlags kPRDeviceLeftCtrlMask = (CGEventFlags)0x00000001ULL;
static const CGEventFlags kPRDeviceLeftShiftMask = (CGEventFlags)0x00000002ULL;
static const CGEventFlags kPRDeviceRightShiftMask = (CGEventFlags)0x00000004ULL;
static const CGEventFlags kPRDeviceLeftCmdMask = (CGEventFlags)0x00000008ULL;
static const CGEventFlags kPRDeviceRightCmdMask = (CGEventFlags)0x00000010ULL;
static const CGEventFlags kPRDeviceLeftAltMask = (CGEventFlags)0x00000020ULL;
static const CGEventFlags kPRDeviceRightAltMask = (CGEventFlags)0x00000040ULL;
static const CGEventFlags kPRDeviceRightCtrlMask = (CGEventFlags)0x00002000ULL;

static const NSTimeInterval kDoubleClickWindowSec = 0.35;
static const int64_t kModifierHoldMs = 60;
static const int64_t kDoubleTapGapMs = 110;

static const CGFloat kPenDragThresholdPt = 7.0;
static const CGFloat kPenDoubleTapMaxDistPt = 14.0;
static const CGFloat kMenuBarPassthroughHeightPt = 34.0;
static const CGFloat kMomentumFriction = 0.92;
static const CGFloat kMomentumStopSpeedPps = 35.0;
static const CGFloat kMomentumMaxSpeedPps = 3600.0;
static const NSTimeInterval kMomentumMaxPauseSec = 0.085;
static const NSTimeInterval kMomentumTickSec = 1.0 / 60.0;

// CGScrollPhase (CGEventTypes.h, field kCGScrollWheelEventScrollPhase)
static const int64_t kPRScrollPhaseBegan = 1;
static const int64_t kPRScrollPhaseChanged = 2;
static const int64_t kPRScrollPhaseEnded = 4;

// CGMomentumScrollPhase (CGEventTypes.h, field kCGScrollWheelEventMomentumPhase)
static const int64_t kPRMomentumNone = 0;
static const int64_t kPRMomentumBegin = 1;
static const int64_t kPRMomentumContinue = 2;
static const int64_t kPRMomentumEnd = 3;

typedef NS_ENUM(NSInteger, PRPreset) {
    PRPresetVoiceWeType = 0,    // 1x Left Option, 2x Return
    PRPresetVoiceDictation = 1, // 1x Double Left Control (macOS Dictation), 2x Return
    PRPresetPPT = 2,            // 1x Right Arrow, 2x Left Arrow
    PRPresetCustom = 3,         // User-recorded single & double click actions
};

typedef NS_ENUM(NSInteger, PRPenState) {
    PRPenStateIdle = 0,
    PRPenStatePending = 1,
    PRPenStateScrolling = 2,
    PRPenStatePassthroughDrag = 3,
};

typedef NS_ENUM(NSInteger, PRScrollAxisLock) {
    PRScrollAxisFree = 0,
    PRScrollAxisVertical = 1,
};

typedef struct {
    BOOL isModifierTap;
    CGKeyCode keyCode;
    CGEventFlags flags;
    CGEventFlags devMask;
    NSInteger tapCount;
} PRKeyBinding;

static PRKeyBinding prMakeKeyBinding(CGKeyCode vk, CGEventFlags flags) {
    PRKeyBinding b = {NO, vk, flags, 0, 1};
    return b;
}

static PRKeyBinding prMakeModBinding(CGKeyCode vk, CGEventFlags mask, CGEventFlags devMask, NSInteger taps) {
    PRKeyBinding b = {YES, vk, mask, devMask, taps > 0 ? taps : 1};
    return b;
}

static NSDictionary *prSerializeBinding(PRKeyBinding b) {
    return @{
        @"isMod": @(b.isModifierTap),
        @"vk": @(b.keyCode),
        @"flags": @((uint64_t)b.flags),
        @"devMask": @((uint64_t)b.devMask),
        @"taps": @(b.tapCount),
    };
}

static PRKeyBinding prDeserializeBinding(NSDictionary *dict, PRKeyBinding fallback) {
    if (![dict isKindOfClass:NSDictionary.class] || !dict[@"vk"]) return fallback;
    PRKeyBinding b;
    b.isModifierTap = [dict[@"isMod"] boolValue];
    b.keyCode = (CGKeyCode)[dict[@"vk"] unsignedShortValue];
    b.flags = (CGEventFlags)[dict[@"flags"] unsignedLongLongValue];
    b.devMask = (CGEventFlags)[dict[@"devMask"] unsignedLongLongValue];
    b.tapCount = [dict[@"taps"] integerValue];
    if (b.tapCount < 1 || b.tapCount > 2) b.tapCount = 1;
    return b;
}

static BOOL prModifierInfoForKeyCode(CGKeyCode vk, CGEventFlags *outMask, CGEventFlags *outDevMask) {
    switch (vk) {
        case 0x3A: *outMask = kCGEventFlagMaskAlternate;   *outDevMask = kPRDeviceLeftAltMask;    return YES;
        case 0x3D: *outMask = kCGEventFlagMaskAlternate;   *outDevMask = kPRDeviceRightAltMask;   return YES;
        case 0x3B: *outMask = kCGEventFlagMaskControl;     *outDevMask = kPRDeviceLeftCtrlMask;   return YES;
        case 0x3E: *outMask = kCGEventFlagMaskControl;     *outDevMask = kPRDeviceRightCtrlMask;  return YES;
        case 0x37: *outMask = kCGEventFlagMaskCommand;     *outDevMask = kPRDeviceLeftCmdMask;    return YES;
        case 0x36: *outMask = kCGEventFlagMaskCommand;     *outDevMask = kPRDeviceRightCmdMask;   return YES;
        case 0x38: *outMask = kCGEventFlagMaskShift;       *outDevMask = kPRDeviceLeftShiftMask;  return YES;
        case 0x3C: *outMask = kCGEventFlagMaskShift;       *outDevMask = kPRDeviceRightShiftMask; return YES;
        case 0x3F: *outMask = kCGEventFlagMaskSecondaryFn; *outDevMask = 0;                       return YES;
        default: return NO;
    }
}

static NSString *prKeyNameForCode(CGKeyCode vk) {
    switch (vk) {
        case 0x24: return @"Return ↩";
        case 0x4C: return @"Enter ⌤";
        case 0x30: return @"Tab ⇥";
        case 0x31: return @"Space ␣";
        case 0x33: return @"Delete ⌫";
        case 0x35: return @"Esc ⎋";
        case 0x7B: return @"←";
        case 0x7C: return @"→";
        case 0x7D: return @"↓";
        case 0x7E: return @"↑";
        case 0x3A: return @"左 Option ⌥";
        case 0x3D: return @"右 Option ⌥";
        case 0x3B: return @"左 Control ⌃";
        case 0x3E: return @"右 Control ⌃";
        case 0x37: return @"左 Command ⌘";
        case 0x36: return @"右 Command ⌘";
        case 0x38: return @"左 Shift ⇧";
        case 0x3C: return @"右 Shift ⇧";
        case 0x3F: return @"Fn / Globe 🌐";
        case 0x7A: return @"F1";
        case 0x78: return @"F2";
        case 0x63: return @"F3";
        case 0x76: return @"F4";
        case 0x60: return @"F5";
        case 0x61: return @"F6";
        case 0x62: return @"F7";
        case 0x64: return @"F8";
        case 0x65: return @"F9";
        case 0x6D: return @"F10";
        case 0x67: return @"F11";
        case 0x6F: return @"F12";
        default: {
            static NSDictionary<NSNumber *, NSString *> *ansiMap = nil;
            static dispatch_once_t once;
            dispatch_once(&once, ^{
                ansiMap = @{
                    @(0x00):@"A", @(0x01):@"S", @(0x02):@"D", @(0x03):@"F", @(0x04):@"H", @(0x05):@"G",
                    @(0x06):@"Z", @(0x07):@"X", @(0x08):@"C", @(0x09):@"V", @(0x0B):@"B", @(0x0C):@"Q",
                    @(0x0D):@"W", @(0x0E):@"E", @(0x0F):@"R", @(0x10):@"Y", @(0x11):@"T", @(0x12):@"1",
                    @(0x13):@"2", @(0x14):@"3", @(0x15):@"4", @(0x16):@"6", @(0x17):@"5", @(0x18):@"=",
                    @(0x19):@"9", @(0x1A):@"7", @(0x1B):@"-", @(0x1C):@"8", @(0x1D):@"0", @(0x1E):@"]",
                    @(0x1F):@"O", @(0x20):@"U", @(0x21):@"[", @(0x22):@"I", @(0x23):@"P", @(0x25):@"L",
                    @(0x26):@"J", @(0x27):@"'", @(0x28):@"K", @(0x29):@";", @(0x2A):@"\\", @(0x2B):@",",
                    @(0x2C):@"/", @(0x2D):@"N", @(0x2E):@"M", @(0x2F):@".", @(0x32):@"`",
                };
            });
            NSString *ch = ansiMap[@(vk)];
            return ch ?: [NSString stringWithFormat:@"Key(0x%02X)", (unsigned)vk];
        }
    }
}

static NSString *prDescribeBinding(PRKeyBinding b) {
    NSString *base = prKeyNameForCode(b.keyCode);
    if (b.isModifierTap) {
        return (b.tapCount >= 2) ? [NSString stringWithFormat:@"连按2次 %@", base] : base;
    }
    NSMutableString *s = [NSMutableString string];
    if (b.flags & kCGEventFlagMaskControl)   [s appendString:@"⌃"];
    if (b.flags & kCGEventFlagMaskAlternate) [s appendString:@"⌥"];
    if (b.flags & kCGEventFlagMaskShift)     [s appendString:@"⇧"];
    if (b.flags & kCGEventFlagMaskCommand)   [s appendString:@"⌘"];
    [s appendString:base];
    return s;
}

static CGEventSourceRef prEventSource(void) {
    static CGEventSourceRef src = NULL;
    if (!src) src = CGEventSourceCreate(kCGEventSourceStateHIDSystemState);
    return src;
}

static inline bool prIsStylusEvent(CGEventRef event) {
    if (CGEventGetIntegerValueField(event, kCGMouseEventSubtype) == kCGEventMouseSubtypeTabletPoint) {
        return true;
    }
    return CGEventGetDoubleValueField(event, kCGTabletEventPointPressure) > 0.0;
}

static void prPostKeyTap(CGKeyCode vk, CGEventFlags flags) {
    CGEventRef down = CGEventCreateKeyboardEvent(prEventSource(), vk, true);
    CGEventRef up = CGEventCreateKeyboardEvent(prEventSource(), vk, false);
    if (down) {
        CGEventSetFlags(down, flags);
        CGEventSetIntegerValueField(down, kCGEventSourceUserData, kPREventTag);
        CGEventPost(kCGHIDEventTap, down);
        CFRelease(down);
    }
    if (up) {
        CGEventSetFlags(up, flags);
        CGEventSetIntegerValueField(up, kCGEventSourceUserData, kPREventTag);
        CGEventPost(kCGHIDEventTap, up);
        CFRelease(up);
    }
}

static void prPostSingleModifierTap(CGKeyCode vk, CGEventFlags mask, CGEventFlags devMask) {
    CGEventFlags baseFlags = CGEventSourceFlagsState(kCGEventSourceStateHIDSystemState);
    CGEventRef down = CGEventCreateKeyboardEvent(prEventSource(), vk, true);
    if (down) {
        CGEventSetType(down, kCGEventFlagsChanged);
        CGEventSetFlags(down, baseFlags | mask | devMask);
        CGEventSetIntegerValueField(down, kCGEventSourceUserData, kPREventTag);
        CGEventPost(kCGHIDEventTap, down);
        CFRelease(down);
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, kModifierHoldMs * (int64_t)NSEC_PER_MSEC),
                   dispatch_get_main_queue(), ^{
        CGEventFlags curFlags = CGEventSourceFlagsState(kCGEventSourceStateHIDSystemState);
        CGEventRef up = CGEventCreateKeyboardEvent(prEventSource(), vk, false);
        if (up) {
            CGEventSetType(up, kCGEventFlagsChanged);
            CGEventSetFlags(up, curFlags & ~(mask | devMask));
            CGEventSetIntegerValueField(up, kCGEventSourceUserData, kPREventTag);
            CGEventPost(kCGHIDEventTap, up);
            CFRelease(up);
        }
    });
}

static void prExecuteBinding(PRKeyBinding b) {
    if (b.isModifierTap) {
        prPostSingleModifierTap(b.keyCode, b.flags, b.devMask);
        if (b.tapCount >= 2) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (kModifierHoldMs + kDoubleTapGapMs) * (int64_t)NSEC_PER_MSEC),
                           dispatch_get_main_queue(), ^{
                prPostSingleModifierTap(b.keyCode, b.flags, b.devMask);
            });
        }
    } else {
        prPostKeyTap(b.keyCode, b.flags);
    }
}

static void prPostMouseMove(CGPoint pt) {
    CGEventRef mv = CGEventCreateMouseEvent(prEventSource(), kCGEventMouseMoved, pt, kCGMouseButtonLeft);
    if (mv) {
        CGEventSetIntegerValueField(mv, kCGEventSourceUserData, kPREventTag);
        CGEventPost(kCGHIDEventTap, mv);
        CFRelease(mv);
    }
}

static void prPostLeftMouse(CGEventType type, CGPoint pt, int64_t clickState, CGEventFlags flags) {
    CGEventRef ev = CGEventCreateMouseEvent(prEventSource(), type, pt, kCGMouseButtonLeft);
    if (ev) {
        CGEventSetFlags(ev, flags);
        CGEventSetIntegerValueField(ev, kCGMouseEventClickState, clickState);
        CGEventSetIntegerValueField(ev, kCGEventSourceUserData, kPREventTag);
        CGEventPost(kCGHIDEventTap, ev);
        CFRelease(ev);
    }
}

static void prPostPixelScroll(int32_t dy, int32_t dx, int64_t scrollPhase, int64_t momentumPhase) {
    CGEventRef ev = CGEventCreateScrollWheelEvent2(prEventSource(), kCGScrollEventUnitPixel, 2, dy, dx, 0);
    if (ev) {
        CGEventSetIntegerValueField(ev, kCGScrollWheelEventIsContinuous, 1);
        CGEventSetIntegerValueField(ev, kCGScrollWheelEventScrollPhase, scrollPhase);
        CGEventSetIntegerValueField(ev, kCGScrollWheelEventMomentumPhase, momentumPhase);
        CGEventSetIntegerValueField(ev, kCGEventSourceUserData, kPREventTag);
        CGEventPost(kCGHIDEventTap, ev);
        CFRelease(ev);
    }
}

static void prRunHidutilMapping(NSString *jsonArg) {
    NSTask *task = [NSTask new];
    task.executableURL = [NSURL fileURLWithPath:@"/usr/bin/hidutil"];
    task.arguments = @[@"property", @"--set", jsonArg];
    task.standardOutput = [NSPipe pipe];
    task.standardError = [NSPipe pipe];
    NSError *err = nil;
    if ([task launchAndReturnError:&err]) {
        [task waitUntilExit];
    }
}

static bool prShouldPassthroughAXControlAt(CGPoint pt) {
    AXUIElementRef sys = AXUIElementCreateSystemWide();
    if (!sys) return false;
    AXUIElementSetMessagingTimeout(sys, 0.015f);
    AXUIElementRef el = NULL;
    AXError err = AXUIElementCopyElementAtPosition(sys, (float)pt.x, (float)pt.y, &el);
    CFRelease(sys);
    if (err != kAXErrorSuccess || !el) return false;

    bool pass = false;
    CFTypeRef roleVal = NULL;
    if (AXUIElementCopyAttributeValue(el, kAXRoleAttribute, &roleVal) == kAXErrorSuccess && roleVal) {
        if (CFGetTypeID(roleVal) == CFStringGetTypeID()) {
            NSString *role = (__bridge NSString *)roleVal;
            static NSSet<NSString *> *kDirectDragRoles = nil;
            static dispatch_once_t onceToken;
            dispatch_once(&onceToken, ^{
                kDirectDragRoles = [NSSet setWithArray:@[
                    @"AXScrollBar",
                    @"AXValueIndicator",
                    @"AXSlider",
                    @"AXSplitter",
                    @"AXMenuBar",
                    @"AXMenuBarItem",
                    @"AXMenu",
                    @"AXMenuItem",
                    @"AXTitleBar",
                    @"AXGrowArea",
                    @"AXPopUpButton",
                    @"AXTabButton",
                    @"AXIncrementor",
                ]];
            });
            pass = [kDirectDragRoles containsObject:role];
        }
        CFRelease(roleVal);
    }
    CFRelease(el);
    return pass;
}

@interface PRRingView : NSView
@end

@implementation PRRingView
- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    NSRect inset = NSInsetRect(self.bounds, 4.0, 4.0);
    NSBezierPath *path = [NSBezierPath bezierPathWithOvalInRect:inset];
    [[NSColor.controlAccentColor colorWithAlphaComponent:0.20] setFill];
    [path fill];
    [[NSColor.controlAccentColor colorWithAlphaComponent:0.88] setStroke];
    path.lineWidth = 2.5;
    [path stroke];
}
@end

@interface PRController : NSObject <NSApplicationDelegate, NSMenuDelegate, NSWindowDelegate>
- (void)handlePenTriggerDown;
- (CGEventRef)handleTapEvent:(CGEventType)type event:(CGEventRef)event;
- (void)installTapIfNeeded;
- (void)rebuildMenu;
@end

static CGEventRef prEventTapCB(CGEventTapProxy proxy, CGEventType type, CGEventRef event, void *refcon) {
    (void)proxy;
    PRController *ctrl = (__bridge PRController *)refcon;
    if (type == kCGEventTapDisabledByTimeout || type == kCGEventTapDisabledByUserInput) {
        dispatch_async(dispatch_get_main_queue(), ^{ [ctrl installTapIfNeeded]; });
        return event;
    }
    if (CGEventGetIntegerValueField(event, kCGEventSourceUserData) == kPREventTag) {
        return event;
    }
    return [ctrl handleTapEvent:type event:event];
}

@implementation PRController {
    NSStatusItem *_statusItem;
    CFMachPortRef _tap;
    CFRunLoopSourceRef _tapSource;

    // Side button state
    NSTimer *_clickTimer;
    NSTimer *_axWaitTimer;
    BOOL _sideEnabled;
    BOOL _zeroLatencySingle;
    PRPreset _preset;
    PRKeyBinding _customSingle;
    PRKeyBinding _customDouble;
    NSInteger _pendingClicks;

    // Shortcut capture HUD
    BOOL _capturingKey;
    BOOL _capturingForDouble;
    NSPanel *_capturePanel;
    id _captureMonitor;
    BOOL _modPending;
    CGKeyCode _modPendingVK;
    CGEventFlags _modPendingMask;
    CGEventFlags _modPendingDevMask;

    // Pen-tip scroll / long-press select state
    BOOL _penScrollEnabled;
    BOOL _reverseScroll;
    NSTimeInterval _longPressSec;
    NSMutableSet<NSString *> *_excludedBundleIDs;
    NSString *_cachedFrontBundleID;
    BOOL _cachedFrontExcluded;

    PRPenState _penState;
    PRScrollAxisLock _scrollAxisLock;
    uint64_t _penGestureID;
    CGPoint _downPoint;
    CGPoint _lastPoint;
    CGEventFlags _downFlags;
    NSTimer *_longPressTimer;

    double _accumX;
    double _accumY;
    double _velXPps;
    double _velYPps;
    NSTimeInterval _lastMoveTime;
    NSTimer *_momentumTimer;
    BOOL _momentumActive;

    NSTimeInterval _lastTapTime;
    CGPoint _lastTapPoint;
    int64_t _lastTapCount;

    NSWindow *_ringWindow;
    uint64_t _ringSeq;
}

+ (NSSet<NSString *> *)defaultDrawingAppBundleIDs {
    return [NSSet setWithArray:@[
        @"com.apple.freeform",
        @"com.apple.Preview",
        @"com.adobe.Photoshop",
        @"com.adobe.illustrator",
        @"org.krita",
        @"com.goodnotesapp.x",
        @"com.gingerlabs.Notability",
        @"com.microsoft.onenote.mac",
        @"md.obsidian",
        @"com.figma.Desktop",
        @"com.bohemiancoding.sketch3",
        @"org.blenderfoundation.blender",
        @"jp.co.celsys.CLIPSTUDIOPAINT",
        @"com.seriflabs.affinitydesigner2",
        @"com.seriflabs.affinityphoto2",
        @"com.adilhanney.saber",
        @"com.github.xournalpp.xournalpp",
        @"com.excalidraw.desktop",
    ]];
}

- (void)applicationDidFinishLaunching:(NSNotification *)note {
    (void)note;
    NSUserDefaults *ud = NSUserDefaults.standardUserDefaults;
    _sideEnabled = [ud objectForKey:@"enabled"] ? [ud boolForKey:@"enabled"] : YES;
    _zeroLatencySingle = [ud objectForKey:@"zeroLatencySingle"] ? [ud boolForKey:@"zeroLatencySingle"] : NO;
    _preset = [ud objectForKey:@"preset"] ? (PRPreset)[ud integerForKey:@"preset"] : PRPresetVoiceWeType;
    if (_preset < PRPresetVoiceWeType || _preset > PRPresetCustom) {
        _preset = PRPresetVoiceWeType;
    }

    PRKeyBinding defSingle = prMakeModBinding(kPRLeftOptionVK, kCGEventFlagMaskAlternate, kPRDeviceLeftAltMask, 1);
    PRKeyBinding defDouble = prMakeKeyBinding(kPRReturnVK, 0);
    _customSingle = prDeserializeBinding([ud dictionaryForKey:@"customSingle"], defSingle);
    _customDouble = prDeserializeBinding([ud dictionaryForKey:@"customDouble"], defDouble);

    _penScrollEnabled = [ud objectForKey:@"penScrollEnabled"] ? [ud boolForKey:@"penScrollEnabled"] : YES;
    _reverseScroll = [ud objectForKey:@"reverseScroll"] ? [ud boolForKey:@"reverseScroll"] : NO;
    double savedLongPress = [ud objectForKey:@"longPressSec"] ? [ud doubleForKey:@"longPressSec"] : 0.26;
    if (savedLongPress < 0.15 || savedLongPress > 0.60) savedLongPress = 0.26;
    _longPressSec = savedLongPress;

    NSArray<NSString *> *savedExcluded = [ud stringArrayForKey:@"excludedBundleIDs"];
    if (savedExcluded) {
        _excludedBundleIDs = [NSMutableSet setWithArray:savedExcluded];
    } else {
        _excludedBundleIDs = [NSMutableSet setWithSet:[PRController defaultDrawingAppBundleIDs]];
    }

    [self refreshFrontAppCache];
    [self setupRingOverlay];
    [self applyHidMapping];
    [self setupStatusBar];
    [self installTapIfNeeded];
    [self rebuildMenu];

    NSNotificationCenter *wnc = NSWorkspace.sharedWorkspace.notificationCenter;
    [wnc addObserver:self selector:@selector(handleSystemDidWake:) name:NSWorkspaceDidWakeNotification object:nil];
    [wnc addObserver:self selector:@selector(handleFrontAppChanged:) name:NSWorkspaceDidActivateApplicationNotification object:nil];

    if (_tap == NULL) {
        if (!AXIsProcessTrusted()) {
            NSDictionary *opts = @{(__bridge id)kAXTrustedCheckOptionPrompt: @YES};
            AXIsProcessTrustedWithOptions((__bridge CFDictionaryRef)opts);
        }
        __weak typeof(self) weakSelf = self;
        _axWaitTimer = [NSTimer scheduledTimerWithTimeInterval:2.0 repeats:YES block:^(NSTimer *t) {
            __strong typeof(weakSelf) s = weakSelf;
            if (!s) { [t invalidate]; return; }
            if (AXIsProcessTrusted()) {
                [s installTapIfNeeded];
                if (s->_tap != NULL) {
                    [t invalidate];
                    s->_axWaitTimer = nil;
                    [s rebuildMenu];
                }
            }
        }];
    }
}

- (void)setupRingOverlay {
    NSRect frame = NSMakeRect(0, 0, 44, 44);
    _ringWindow = [[NSWindow alloc] initWithContentRect:frame
                                              styleMask:NSWindowStyleMaskBorderless
                                                backing:NSBackingStoreBuffered
                                                  defer:NO];
    _ringWindow.opaque = NO;
    _ringWindow.backgroundColor = NSColor.clearColor;
    _ringWindow.ignoresMouseEvents = YES;
    _ringWindow.hasShadow = NO;
    _ringWindow.level = NSPopUpMenuWindowLevel;
    _ringWindow.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces
                                   | NSWindowCollectionBehaviorFullScreenAuxiliary
                                   | NSWindowCollectionBehaviorStationary;
    _ringWindow.contentView = [[PRRingView alloc] initWithFrame:frame];
}

- (void)flashLongPressRingAtQuartzPoint:(CGPoint)pt {
    if (!_ringWindow) return;
    CGFloat primaryH = CGDisplayBounds(CGMainDisplayID()).size.height;
    CGFloat size = 44.0;
    NSPoint origin = NSMakePoint(pt.x - size * 0.5, (primaryH - pt.y) - size * 0.5);
    _ringSeq += 1;
    uint64_t seq = _ringSeq;

    [_ringWindow setFrameOrigin:origin];
    _ringWindow.alphaValue = 1.0;
    [_ringWindow orderFrontRegardless];

    [NSAnimationContext runAnimationGroup:^(NSAnimationContext *ctx) {
        ctx.duration = 0.24;
        self->_ringWindow.animator.alphaValue = 0.0;
    } completionHandler:^{
        if (self->_ringSeq == seq) {
            [self->_ringWindow orderOut:nil];
        }
    }];
}

- (void)refreshFrontAppCache {
    NSRunningApplication *front = NSWorkspace.sharedWorkspace.frontmostApplication;
    _cachedFrontBundleID = front.bundleIdentifier ?: @"";
    _cachedFrontExcluded = (_cachedFrontBundleID.length > 0 && [_excludedBundleIDs containsObject:_cachedFrontBundleID]);
}

- (void)handleFrontAppChanged:(NSNotification *)note {
    (void)note;
    [self refreshFrontAppCache];
}

- (void)handleSystemDidWake:(NSNotification *)note {
    (void)note;
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 1 * (int64_t)NSEC_PER_SEC),
                   dispatch_get_main_queue(), ^{
        __strong typeof(weakSelf) s = weakSelf;
        if (!s) return;
        [s applyHidMapping];
        [s installTapIfNeeded];
        [s rebuildMenu];
    });
}

- (void)applicationWillTerminate:(NSNotification *)note {
    (void)note;
    [self endKeyCapture];
    [NSWorkspace.sharedWorkspace.notificationCenter removeObserver:self];
    [_clickTimer invalidate];
    [_axWaitTimer invalidate];
    [_longPressTimer invalidate];
    [self stopMomentumEmitEnd:NO];
    if (_tap) {
        CGEventTapEnable(_tap, false);
        if (_tapSource) {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), _tapSource, kCFRunLoopCommonModes);
            CFRelease(_tapSource);
            _tapSource = NULL;
        }
        CFRelease(_tap);
        _tap = NULL;
    }
    prRunHidutilMapping(@"{\"UserKeyMapping\":[]}");
}

- (void)applyHidMapping {
    if (_sideEnabled) {
        // Map pen's unique F21 (0x700000070) -> F20 (0x70000006F, kVK_F20 = 0x5A)
        prRunHidutilMapping(@"{\"UserKeyMapping\":[{\"HIDKeyboardModifierMappingSrc\":30064771184,\"HIDKeyboardModifierMappingDst\":30064771183}]}");
    } else {
        prRunHidutilMapping(@"{\"UserKeyMapping\":[]}");
    }
}

- (void)installTapIfNeeded {
    if (_tap) {
        CGEventTapEnable(_tap, true);
        return;
    }
    if (!AXIsProcessTrusted()) return;
    CGEventMask mask = CGEventMaskBit(kCGEventKeyDown)
                     | CGEventMaskBit(kCGEventKeyUp)
                     | CGEventMaskBit(kCGEventLeftMouseDown)
                     | CGEventMaskBit(kCGEventLeftMouseDragged)
                     | CGEventMaskBit(kCGEventLeftMouseUp)
                     | CGEventMaskBit(kCGEventTabletProximity);
    _tap = CGEventTapCreate(kCGHIDEventTap, kCGHeadInsertEventTap, kCGEventTapOptionDefault,
                            mask, prEventTapCB, (__bridge void *)self);
    if (!_tap) {
        _tap = CGEventTapCreate(kCGSessionEventTap, kCGHeadInsertEventTap, kCGEventTapOptionDefault,
                                mask, prEventTapCB, (__bridge void *)self);
    }
    if (_tap) {
        _tapSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, _tap, 0);
        CFRunLoopAddSource(CFRunLoopGetMain(), _tapSource, kCFRunLoopCommonModes);
        CGEventTapEnable(_tap, true);
    }
}

#pragma mark - Unified Event Tap Dispatch

- (CGEventRef)handleTapEvent:(CGEventType)type event:(CGEventRef)event {
    if (_capturingKey) return event;

    // 1. Side button (F20 remapped from F21)
    if (type == kCGEventKeyDown || type == kCGEventKeyUp) {
        CGKeyCode vk = (CGKeyCode)CGEventGetIntegerValueField(event, kCGKeyboardEventKeycode);
        if (vk != kPRTriggerVK) return event;
        if (type == kCGEventKeyDown && CGEventGetIntegerValueField(event, kCGKeyboardEventAutorepeat) == 0) {
            dispatch_async(dispatch_get_main_queue(), ^{ [self handlePenTriggerDown]; });
        }
        return NULL; // Swallow raw F20
    }

    // 2. Pen proximity leave cleanup
    if (type == kCGEventTabletProximity) {
        int64_t entering = CGEventGetIntegerValueField(event, kCGTabletProximityEventEnterProximity);
        if (entering == 0 && _penState != PRPenStateIdle) {
            [_longPressTimer invalidate];
            _longPressTimer = nil;
            if (_penState == PRPenStateScrolling) {
                prPostPixelScroll(0, 0, kPRScrollPhaseEnded, kPRMomentumNone);
            }
            _penState = PRPenStateIdle;
        }
        return event;
    }

    // 3. Pen-tip scroll / long-press select
    if (!_penScrollEnabled) return event;
    if (type != kCGEventLeftMouseDown && type != kCGEventLeftMouseDragged && type != kCGEventLeftMouseUp) {
        return event;
    }

    if (type == kCGEventLeftMouseDown) {
        if (!prIsStylusEvent(event)) {
            [self stopMomentumEmitEnd:YES];
            return event;
        }
        [self stopMomentumEmitEnd:YES];

        CGPoint pt = CGEventGetLocation(event);
        if (_cachedFrontExcluded || pt.y < kMenuBarPassthroughHeightPt) {
            _penState = PRPenStatePassthroughDrag;
            return event;
        }

        // Enter PENDING: wait up to _longPressSec to distinguish Tap / Direct Scroll / Long-Press Select
        [_longPressTimer invalidate];
        _longPressTimer = nil;
        _penGestureID += 1;
        uint64_t gid = _penGestureID;
        _penState = PRPenStatePending;
        _scrollAxisLock = PRScrollAxisFree;
        _downPoint = pt;
        _lastPoint = pt;
        _downFlags = CGEventGetFlags(event);
        _accumX = 0.0;
        _accumY = 0.0;
        _velXPps = 0.0;
        _velYPps = 0.0;
        _lastMoveTime = NSProcessInfo.processInfo.systemUptime;

        // Ensure cursor moves under pen tip so scrolling targets the exact pane under the pen
        prPostMouseMove(pt);

        __weak typeof(self) weakSelf = self;
        _longPressTimer = [NSTimer scheduledTimerWithTimeInterval:_longPressSec repeats:NO block:^(NSTimer *t) {
            (void)t;
            __strong typeof(weakSelf) s = weakSelf;
            if (!s || s->_penGestureID != gid || s->_penState != PRPenStatePending) return;
            s->_longPressTimer = nil;
            [s promotePendingToSelectShowRing:YES];
        }];

        // Non-blocking AX probe: if pen landed on scrollbar/slider/splitter/titlebar/menu, drag immediately
        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) s = weakSelf;
            if (!s || s->_penGestureID != gid || s->_penState != PRPenStatePending) return;
            if (prShouldPassthroughAXControlAt(pt)) {
                [s promotePendingToSelectShowRing:NO];
            }
        });
        return NULL;
    }

    if (_penState == PRPenStateIdle) {
        return event;
    }

    if (_penState == PRPenStatePassthroughDrag) {
        if (type == kCGEventLeftMouseUp) {
            _penState = PRPenStateIdle;
        }
        return event;
    }

    if (type == kCGEventLeftMouseDragged) {
        CGPoint pt = CGEventGetLocation(event);
        if (_penState == PRPenStatePending) {
            double totalDx = pt.x - _downPoint.x;
            double totalDy = pt.y - _downPoint.y;
            if (hypot(totalDx, totalDy) <= kPenDragThresholdPt) {
                _lastPoint = pt;
                return NULL;
            }
            // Moved before long-press threshold -> enter direct smooth scroll mode
            [_longPressTimer invalidate];
            _longPressTimer = nil;
            _penState = PRPenStateScrolling;
            _scrollAxisLock = (fabs(totalDy) >= 1.35 * fabs(totalDx)) ? PRScrollAxisVertical : PRScrollAxisFree;

            double sign = _reverseScroll ? -1.0 : 1.0;
            double dy = totalDy * sign;
            double dx = (_scrollAxisLock == PRScrollAxisVertical) ? 0.0 : (totalDx * sign);
            NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
            double dt = fmax(0.006, fmin(0.05, now - _lastMoveTime));
            _lastMoveTime = now;
            _lastPoint = pt;
            _velYPps = fmax(-kMomentumMaxSpeedPps, fmin(kMomentumMaxSpeedPps, dy / dt));
            _velXPps = fmax(-kMomentumMaxSpeedPps, fmin(kMomentumMaxSpeedPps, dx / dt));
            [self emitScrollDeltaY:dy deltaX:dx phase:kPRScrollPhaseBegan];
            return NULL;
        }

        if (_penState == PRPenStateScrolling) {
            double sign = _reverseScroll ? -1.0 : 1.0;
            double stepY = (pt.y - _lastPoint.y) * sign;
            double stepX = (_scrollAxisLock == PRScrollAxisVertical) ? 0.0 : ((pt.x - _lastPoint.x) * sign);
            NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
            double dt = fmax(0.004, fmin(0.05, now - _lastMoveTime));
            _lastMoveTime = now;
            _lastPoint = pt;
            double instY = fmax(-kMomentumMaxSpeedPps, fmin(kMomentumMaxSpeedPps, stepY / dt));
            double instX = fmax(-kMomentumMaxSpeedPps, fmin(kMomentumMaxSpeedPps, stepX / dt));
            _velYPps = _velYPps * 0.55 + instY * 0.45;
            _velXPps = _velXPps * 0.55 + instX * 0.45;
            [self emitScrollDeltaY:stepY deltaX:stepX phase:kPRScrollPhaseChanged];
            return NULL;
        }
    }

    if (type == kCGEventLeftMouseUp) {
        [_longPressTimer invalidate];
        _longPressTimer = nil;

        if (_penState == PRPenStatePending) {
            // Crisp tap -> emit Down + Up with native multi-click counting
            _penState = PRPenStateIdle;
            NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
            NSTimeInterval dblInterval = NSEvent.doubleClickInterval > 0 ? NSEvent.doubleClickInterval : 0.45;
            double dist = hypot(_downPoint.x - _lastTapPoint.x, _downPoint.y - _lastTapPoint.y);
            int64_t clicks = (now - _lastTapTime <= dblInterval && dist <= kPenDoubleTapMaxDistPt)
                             ? (_lastTapCount < 3 ? _lastTapCount + 1 : 3)
                             : 1;
            _lastTapTime = now;
            _lastTapPoint = _downPoint;
            _lastTapCount = clicks;

            prPostLeftMouse(kCGEventLeftMouseDown, _downPoint, clicks, _downFlags);
            prPostLeftMouse(kCGEventLeftMouseUp, _downPoint, clicks, _downFlags);
            return NULL;
        }

        if (_penState == PRPenStateScrolling) {
            _penState = PRPenStateIdle;
            prPostPixelScroll(0, 0, kPRScrollPhaseEnded, kPRMomentumNone);
            [self startMomentumIfNeeded];
            return NULL;
        }
    }

    return event;
}

- (void)promotePendingToSelectShowRing:(BOOL)showRing {
    if (_penState != PRPenStatePending) return;
    [_longPressTimer invalidate];
    _longPressTimer = nil;
    _penState = PRPenStatePassthroughDrag;
    if (showRing) {
        [self flashLongPressRingAtQuartzPoint:_lastPoint];
    }
    prPostLeftMouse(kCGEventLeftMouseDown, _lastPoint, 1, _downFlags);
}

- (void)emitScrollDeltaY:(double)dy deltaX:(double)dx phase:(int64_t)phase {
    _accumY += dy;
    _accumX += dx;
    int32_t iy = (int32_t)trunc(_accumY);
    int32_t ix = (int32_t)trunc(_accumX);
    _accumY -= (double)iy;
    _accumX -= (double)ix;
    if (iy != 0 || ix != 0 || phase == kPRScrollPhaseBegan) {
        prPostPixelScroll(iy, ix, phase, kPRMomentumNone);
    }
}

- (void)startMomentumIfNeeded {
    NSTimeInterval sinceMove = NSProcessInfo.processInfo.systemUptime - _lastMoveTime;
    if (sinceMove > kMomentumMaxPauseSec) return;
    if (hypot(_velXPps, _velYPps) < 160.0) return;
    [self stopMomentumEmitEnd:NO];
    _momentumActive = YES;
    __block BOOL firstTick = YES;
    __block double remX = 0.0;
    __block double remY = 0.0;
    __weak typeof(self) weakSelf = self;
    _momentumTimer = [NSTimer scheduledTimerWithTimeInterval:kMomentumTickSec repeats:YES block:^(NSTimer *t) {
        __strong typeof(weakSelf) s = weakSelf;
        if (!s || !s->_momentumActive) {
            [t invalidate];
            return;
        }
        s->_velYPps *= kMomentumFriction;
        s->_velXPps *= kMomentumFriction;
        if (hypot(s->_velXPps, s->_velYPps) < kMomentumStopSpeedPps) {
            [s stopMomentumEmitEnd:YES];
            return;
        }
        remY += s->_velYPps * kMomentumTickSec;
        remX += s->_velXPps * kMomentumTickSec;
        int32_t iy = (int32_t)trunc(remY);
        int32_t ix = (int32_t)trunc(remX);
        remY -= (double)iy;
        remX -= (double)ix;
        if (iy == 0 && ix == 0) return;
        int64_t mPhase = firstTick ? kPRMomentumBegin : kPRMomentumContinue;
        firstTick = NO;
        prPostPixelScroll(iy, ix, 0, mPhase);
    }];
}

- (void)stopMomentumEmitEnd:(BOOL)emitEnd {
    [_momentumTimer invalidate];
    _momentumTimer = nil;
    if (_momentumActive) {
        _momentumActive = NO;
        if (emitEnd) {
            prPostPixelScroll(0, 0, 0, kPRMomentumEnd);
        }
    }
}

#pragma mark - Side Button Actions & Custom Shortcut Recorder

- (PRKeyBinding)activeSingleBinding {
    switch (_preset) {
        case PRPresetVoiceWeType:
            return prMakeModBinding(kPRLeftOptionVK, kCGEventFlagMaskAlternate, kPRDeviceLeftAltMask, 1);
        case PRPresetVoiceDictation:
            return prMakeModBinding(kPRLeftCtrlVK, kCGEventFlagMaskControl, kPRDeviceLeftCtrlMask, 2);
        case PRPresetPPT:
            return prMakeKeyBinding(kPRRightArrowVK, 0);
        case PRPresetCustom:
            return _customSingle;
    }
}

- (PRKeyBinding)activeDoubleBinding {
    switch (_preset) {
        case PRPresetVoiceWeType:
        case PRPresetVoiceDictation:
            return prMakeKeyBinding(kPRReturnVK, 0);
        case PRPresetPPT:
            return prMakeKeyBinding(kPRLeftArrowVK, 0);
        case PRPresetCustom:
            return _customDouble;
    }
}

- (void)handlePenTriggerDown {
    if (!_sideEnabled || _capturingKey) return;

    if (_zeroLatencySingle) {
        prExecuteBinding([self activeSingleBinding]);
        return;
    }

    _pendingClicks += 1;
    if (_pendingClicks >= 2) {
        [_clickTimer invalidate];
        _clickTimer = nil;
        _pendingClicks = 0;
        prExecuteBinding([self activeDoubleBinding]);
        return;
    }

    [_clickTimer invalidate];
    __weak typeof(self) weakSelf = self;
    _clickTimer = [NSTimer scheduledTimerWithTimeInterval:kDoubleClickWindowSec repeats:NO block:^(NSTimer *t) {
        (void)t;
        __strong typeof(weakSelf) s = weakSelf;
        if (!s) return;
        s->_clickTimer = nil;
        if (s->_pendingClicks == 1) {
            s->_pendingClicks = 0;
            prExecuteBinding([s activeSingleBinding]);
        } else {
            s->_pendingClicks = 0;
        }
    }];
}

- (void)beginKeyCaptureForDouble:(BOOL)isDouble {
    [self endKeyCapture];
    _capturingKey = YES;
    _capturingForDouble = isDouble;
    _modPending = NO;

    NSRect frame = NSMakeRect(0, 0, 380, 148);
    _capturePanel = [[NSPanel alloc] initWithContentRect:frame
                                               styleMask:(NSWindowStyleMaskTitled | NSWindowStyleMaskClosable)
                                                 backing:NSBackingStoreBuffered
                                                   defer:NO];
    _capturePanel.title = isDouble ? @"录制「双击笔侧」快捷键" : @"录制「单击笔侧」快捷键";
    _capturePanel.level = NSFloatingWindowLevel;
    _capturePanel.delegate = self;
    [_capturePanel center];

    NSView *cv = _capturePanel.contentView;
    NSString *msg = [NSString stringWithFormat:@"请按下要绑定到「%@」的按键或组合键。\n支持普通组合键（如 ⌘↩、→、空格）及单按修饰键（如 左 Option、Control、Fn）。\n按 Esc 取消。",
                     isDouble ? @"双击笔侧" : @"单击笔侧"];
    NSTextField *label = [NSTextField wrappingLabelWithString:msg];
    label.frame = NSMakeRect(20, 52, 340, 76);
    label.alignment = NSTextAlignmentCenter;
    [cv addSubview:label];

    NSButton *cancelBtn = [NSButton buttonWithTitle:@"取消 (Esc)" target:self action:@selector(endKeyCapture)];
    cancelBtn.frame = NSMakeRect(140, 14, 100, 28);
    [cv addSubview:cancelBtn];

    __weak typeof(self) weakSelf = self;
    _captureMonitor = [NSEvent addLocalMonitorForEventsMatchingMask:(NSEventMaskKeyDown | NSEventMaskFlagsChanged)
                                                            handler:^NSEvent * _Nullable(NSEvent *ev) {
        __strong typeof(weakSelf) s = weakSelf;
        if (!s || !s->_capturingKey) return ev;

        if (ev.type == NSEventTypeKeyDown) {
            s->_modPending = NO;
            CGKeyCode vk = ev.keyCode;
            NSEventModifierFlags mf = ev.modifierFlags & (NSEventModifierFlagShift | NSEventModifierFlagControl
                                                        | NSEventModifierFlagOption | NSEventModifierFlagCommand);
            if (vk == kPREscapeVK && mf == 0) {
                [s endKeyCapture];
                return nil;
            }
            CGEventFlags cgFlags = 0;
            if (mf & NSEventModifierFlagShift)   cgFlags |= kCGEventFlagMaskShift;
            if (mf & NSEventModifierFlagControl) cgFlags |= kCGEventFlagMaskControl;
            if (mf & NSEventModifierFlagOption)  cgFlags |= kCGEventFlagMaskAlternate;
            if (mf & NSEventModifierFlagCommand) cgFlags |= kCGEventFlagMaskCommand;
            [s commitCapturedBinding:prMakeKeyBinding(vk, cgFlags)];
            return nil;
        }

        if (ev.type == NSEventTypeFlagsChanged) {
            CGEventFlags mask = 0, devMask = 0;
            NSEventModifierFlags activeMods = ev.modifierFlags & (NSEventModifierFlagShift | NSEventModifierFlagControl
                                                                | NSEventModifierFlagOption | NSEventModifierFlagCommand
                                                                | NSEventModifierFlagFunction);
            if (prModifierInfoForKeyCode(ev.keyCode, &mask, &devMask)) {
                if (activeMods != 0) {
                    s->_modPending = YES;
                    s->_modPendingVK = ev.keyCode;
                    s->_modPendingMask = mask;
                    s->_modPendingDevMask = devMask;
                } else if (s->_modPending && ev.keyCode == s->_modPendingVK) {
                    PRKeyBinding b = prMakeModBinding(s->_modPendingVK, s->_modPendingMask, s->_modPendingDevMask, 1);
                    s->_modPending = NO;
                    [s commitCapturedBinding:b];
                }
            }
            return nil;
        }
        return ev;
    }];

    [NSApp activate];
    [_capturePanel makeKeyAndOrderFront:nil];
}

- (void)commitCapturedBinding:(PRKeyBinding)binding {
    if (_capturingForDouble) {
        _customDouble = binding;
        [NSUserDefaults.standardUserDefaults setObject:prSerializeBinding(_customDouble) forKey:@"customDouble"];
    } else {
        _customSingle = binding;
        [NSUserDefaults.standardUserDefaults setObject:prSerializeBinding(_customSingle) forKey:@"customSingle"];
    }
    _preset = PRPresetCustom;
    _sideEnabled = YES;
    [NSUserDefaults.standardUserDefaults setInteger:_preset forKey:@"preset"];
    [NSUserDefaults.standardUserDefaults setBool:YES forKey:@"enabled"];
    [self applyHidMapping];
    [self endKeyCapture];
    [self rebuildMenu];
}

- (void)endKeyCapture {
    _capturingKey = NO;
    _modPending = NO;
    if (_captureMonitor) {
        [NSEvent removeMonitor:_captureMonitor];
        _captureMonitor = nil;
    }
    if (_capturePanel) {
        _capturePanel.delegate = nil;
        [_capturePanel orderOut:nil];
        _capturePanel = nil;
    }
}

- (void)windowWillClose:(NSNotification *)note {
    if (note.object == _capturePanel) {
        [self endKeyCapture];
    }
}

#pragma mark - Status Bar Menu

- (void)setupStatusBar {
    _statusItem = [NSStatusBar.systemStatusBar statusItemWithLength:NSVariableStatusItemLength];
    NSImage *icon = [NSImage imageWithSystemSymbolName:@"pencil.tip.crop.circle" accessibilityDescription:@"PenRemote"];
    if (!icon) icon = [NSImage imageWithSystemSymbolName:@"pencil" accessibilityDescription:@"PenRemote"];
    if (icon) {
        [icon setTemplate:YES];
        _statusItem.button.image = icon;
    }
    _statusItem.button.toolTip = @"PenRemote 手写笔增强";
}

- (void)menuNeedsUpdate:(NSMenu *)menu {
    [self refreshFrontAppCache];
    [self populateMenu:menu];
}

- (void)rebuildMenu {
    if (_statusItem.button.image) {
        _statusItem.button.title = (_tap != NULL) ? @"" : @"!";
    } else {
        _statusItem.button.title = (_tap != NULL) ? @"Pen" : @"Pen!";
    }
    if (!_statusItem.menu) {
        NSMenu *m = [[NSMenu alloc] initWithTitle:@"PenRemote"];
        m.delegate = self;
        _statusItem.menu = m;
    }
    [self populateMenu:_statusItem.menu];
}

- (void)populateMenu:(NSMenu *)m {
    [m removeAllItems];

    NSString *stText = [NSString stringWithFormat:@"PenRemote v1.2 (%@)",
                        (_tap != NULL) ? @"拦截已就绪" : @"⚠ 请在系统与App保护覆盖授权"];
    NSMenuItem *st = [[NSMenuItem alloc] initWithTitle:stText action:NULL keyEquivalent:@""];
    st.enabled = NO;
    [m addItem:st];
    [m addItem:NSMenuItem.separatorItem];

    // Section 1: Pen-tip scroll
    NSString *scrollTitle = [NSString stringWithFormat:@"✍️ 笔尖划屏滚动（长按 %.2fs 亮圈选中）", _longPressSec];
    NSMenuItem *scrollToggle = [[NSMenuItem alloc] initWithTitle:scrollTitle
                                                          action:@selector(menuTogglePenScroll) keyEquivalent:@""];
    scrollToggle.target = self;
    scrollToggle.state = _penScrollEnabled ? NSControlStateValueOn : NSControlStateValueOff;
    [m addItem:scrollToggle];

    // Long-press duration submenu
    NSMenuItem *lpParent = [[NSMenuItem alloc] initWithTitle:@"    长按选中触发时长" action:NULL keyEquivalent:@""];
    NSMenu *lpMenu = [[NSMenu alloc] initWithTitle:@"LongPress"];
    NSArray<NSNumber *> *lpChoices = @[@(0.20), @(0.26), @(0.35)];
    NSArray<NSString *> *lpLabels = @[@"0.20 秒（灵敏）", @"0.26 秒（推荐）", @"0.35 秒（稳健）"];
    for (NSUInteger i = 0; i < lpChoices.count; ++i) {
        NSMenuItem *it = [[NSMenuItem alloc] initWithTitle:lpLabels[i] action:@selector(menuPickLongPress:) keyEquivalent:@""];
        it.target = self;
        it.representedObject = lpChoices[i];
        it.state = (fabs(_longPressSec - lpChoices[i].doubleValue) < 0.015) ? NSControlStateValueOn : NSControlStateValueOff;
        [lpMenu addItem:it];
    }
    lpParent.submenu = lpMenu;
    lpParent.enabled = _penScrollEnabled;
    [m addItem:lpParent];

    NSMenuItem *revToggle = [[NSMenuItem alloc] initWithTitle:@"    滚屏方向反向（鼠标滚轮手感）"
                                                       action:@selector(menuToggleReverseScroll) keyEquivalent:@""];
    revToggle.target = self;
    revToggle.state = _reverseScroll ? NSControlStateValueOn : NSControlStateValueOff;
    revToggle.enabled = _penScrollEnabled;
    [m addItem:revToggle];

    NSRunningApplication *front = NSWorkspace.sharedWorkspace.frontmostApplication;
    if (front && front.bundleIdentifier.length > 0 && ![front.bundleIdentifier isEqualToString:NSBundle.mainBundle.bundleIdentifier]) {
        NSString *appName = front.localizedName ?: front.bundleIdentifier;
        BOOL isEx = [_excludedBundleIDs containsObject:front.bundleIdentifier];
        NSString *exTitle = isEx
            ? [NSString stringWithFormat:@"    恢复在「%@」启用笔滚屏", appName]
            : [NSString stringWithFormat:@"    在「%@」暂停笔滚屏（保留原生写画）", appName];
        NSMenuItem *exItem = [[NSMenuItem alloc] initWithTitle:exTitle action:@selector(menuToggleFrontAppExcluded:) keyEquivalent:@""];
        exItem.target = self;
        exItem.representedObject = front.bundleIdentifier;
        [m addItem:exItem];
    }

    [m addItem:NSMenuItem.separatorItem];

    // Section 2: Side button presets + custom recorder
    NSMenuItem *sideHdr = [[NSMenuItem alloc] initWithTitle:@"笔侧键快捷键" action:NULL keyEquivalent:@""];
    sideHdr.enabled = NO;
    [m addItem:sideHdr];

    NSString *customLabel = [NSString stringWithFormat:@"🎛️ 自定义（单击=%@ / 双击=%@）",
                             prDescribeBinding(_customSingle), prDescribeBinding(_customDouble)];
    NSArray<NSString *> *presetTitles = @[
        @"🎤 语音输入 · 微信输入法（单击=左 Option / 双击=回车）",
        @"🎙️ 语音输入 · macOS 听写（单击=双按左 Ctrl / 双击=回车）",
        @"📽️ PPT 翻页（单击=下一页 → / 双击=上一页 ←）",
        customLabel,
    ];
    for (NSInteger i = 0; i < (NSInteger)presetTitles.count; ++i) {
        NSMenuItem *it = [[NSMenuItem alloc] initWithTitle:presetTitles[i] action:@selector(menuPickPreset:) keyEquivalent:@""];
        it.target = self;
        it.tag = i;
        it.state = (_sideEnabled && _preset == i) ? NSControlStateValueOn : NSControlStateValueOff;
        [m addItem:it];
    }

    NSMenuItem *recSingle = [[NSMenuItem alloc] initWithTitle:@"    设置单击笔侧快捷键..."
                                                       action:@selector(menuRecordSingle) keyEquivalent:@""];
    recSingle.target = self;
    [m addItem:recSingle];

    NSMenuItem *recDouble = [[NSMenuItem alloc] initWithTitle:@"    设置双击笔侧快捷键..."
                                                       action:@selector(menuRecordDouble) keyEquivalent:@""];
    recDouble.target = self;
    [m addItem:recDouble];

    NSMenuItem *zeroLat = [[NSMenuItem alloc] initWithTitle:@"⚡ 零延迟纯单击（关闭双击等待）"
                                                     action:@selector(menuToggleZeroLatency) keyEquivalent:@""];
    zeroLat.target = self;
    zeroLat.state = _zeroLatencySingle ? NSControlStateValueOn : NSControlStateValueOff;
    zeroLat.enabled = _sideEnabled;
    [m addItem:zeroLat];

    NSMenuItem *tog = [[NSMenuItem alloc] initWithTitle:(_sideEnabled ? @"暂停笔侧键映射" : @"恢复笔侧键映射")
                                                 action:@selector(menuToggleSideEnabled) keyEquivalent:@""];
    tog.target = self;
    [m addItem:tog];

    if (_tap == NULL) {
        [m addItem:NSMenuItem.separatorItem];
        NSMenuItem *ax = [[NSMenuItem alloc] initWithTitle:@"打开隐私与安全性设置..."
                                                    action:@selector(menuOpenPrivacy) keyEquivalent:@""];
        ax.target = self;
        [m addItem:ax];
    }

    [m addItem:NSMenuItem.separatorItem];
    NSMenuItem *quit = [[NSMenuItem alloc] initWithTitle:@"退出 PenRemote" action:@selector(terminate:) keyEquivalent:@"q"];
    [m addItem:quit];
}

- (void)menuTogglePenScroll {
    _penScrollEnabled = !_penScrollEnabled;
    if (!_penScrollEnabled) {
        [_longPressTimer invalidate];
        _longPressTimer = nil;
        [self stopMomentumEmitEnd:YES];
        _penState = PRPenStateIdle;
    }
    [NSUserDefaults.standardUserDefaults setBool:_penScrollEnabled forKey:@"penScrollEnabled"];
    [self rebuildMenu];
}

- (void)menuPickLongPress:(NSMenuItem *)sender {
    NSNumber *n = sender.representedObject;
    if (![n isKindOfClass:NSNumber.class]) return;
    _longPressSec = n.doubleValue;
    [NSUserDefaults.standardUserDefaults setDouble:_longPressSec forKey:@"longPressSec"];
    [self rebuildMenu];
}

- (void)menuToggleReverseScroll {
    _reverseScroll = !_reverseScroll;
    [NSUserDefaults.standardUserDefaults setBool:_reverseScroll forKey:@"reverseScroll"];
    [self rebuildMenu];
}

- (void)menuToggleFrontAppExcluded:(NSMenuItem *)sender {
    NSString *bid = sender.representedObject;
    if (![bid isKindOfClass:NSString.class] || bid.length == 0) return;
    if ([_excludedBundleIDs containsObject:bid]) {
        [_excludedBundleIDs removeObject:bid];
    } else {
        [_excludedBundleIDs addObject:bid];
    }
    [NSUserDefaults.standardUserDefaults setObject:_excludedBundleIDs.allObjects forKey:@"excludedBundleIDs"];
    [self refreshFrontAppCache];
    [self rebuildMenu];
}

- (void)menuPickPreset:(NSMenuItem *)sender {
    _preset = (PRPreset)sender.tag;
    _sideEnabled = YES;
    [NSUserDefaults.standardUserDefaults setInteger:_preset forKey:@"preset"];
    [NSUserDefaults.standardUserDefaults setBool:YES forKey:@"enabled"];
    [self applyHidMapping];
    [self rebuildMenu];
}

- (void)menuRecordSingle {
    [self beginKeyCaptureForDouble:NO];
}

- (void)menuRecordDouble {
    [self beginKeyCaptureForDouble:YES];
}

- (void)menuToggleZeroLatency {
    _zeroLatencySingle = !_zeroLatencySingle;
    [NSUserDefaults.standardUserDefaults setBool:_zeroLatencySingle forKey:@"zeroLatencySingle"];
    [self rebuildMenu];
}

- (void)menuToggleSideEnabled {
    _sideEnabled = !_sideEnabled;
    [NSUserDefaults.standardUserDefaults setBool:_sideEnabled forKey:@"enabled"];
    [self applyHidMapping];
    [self rebuildMenu];
}

- (void)menuOpenPrivacy {
    [NSWorkspace.sharedWorkspace openURL:[NSURL URLWithString:@"x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"]];
}
@end

static PRController *gPenRemoteController = nil;

int main(int argc, const char *argv[]) {
    (void)argc; (void)argv;
    @autoreleasepool {
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
        gPenRemoteController = [PRController new];
        NSApp.delegate = gPenRemoteController;
        [NSApp run];
    }
    return 0;
}
__PENREMOTE_EOF_PENREMOTE_M__

/bin/cat > "${DEST}/install.sh" <<'__PENREMOTE_EOF_INSTALL_SH__'
#!/bin/zsh
# Compile and install /Applications/PenRemote.app (v1.2.0) on macOS.

set -euo pipefail

if [[ "$(uname -s)" != "Darwin" ]]; then
    print -u2 "请在 macOS 终端中运行此脚本。"
    exit 1
fi

UID_NUM="$(/usr/bin/id -u)"
if [[ "$UID_NUM" -eq 0 ]]; then
    print -u2 "请不要直接用 sudo 运行 install.sh。"
    exit 1
fi

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
APP_PATH="/Applications/PenRemote.app"
BIN_PATH="${APP_PATH}/Contents/MacOS/PenRemote"
LABEL="io.github.nomothings.pen-remote"
AGENT_PLIST="${HOME}/Library/LaunchAgents/${LABEL}.plist"

if ! /usr/bin/xcode-select -p >/dev/null 2>&1 || ! /usr/bin/clang --version >/dev/null 2>&1; then
    print "未检测到 Xcode Command Line Tools (clang)，正在触发系统安装弹窗..."
    /usr/bin/xcode-select --install 2>/dev/null || true
    print "请点击弹窗里的「安装」，安装完成后再重新运行: zsh ${SCRIPT_DIR}/install.sh"
    exit 2
fi

NEED_SUDO=0
if [[ ! -w /Applications ]] || { [[ -e "$APP_PATH" ]] && [[ ! -w "$APP_PATH" ]]; }; then
    NEED_SUDO=1
    print "写入 ${APP_PATH} 需要管理员权限，请输入开机密码："
    sudo -v
fi

run_priv() {
    if [[ "$NEED_SUDO" -eq 1 ]]; then
        sudo "$@"
    else
        "$@"
    fi
}

print "==> 1/4 停止旧进程并重置笔侧键映射..."
/bin/launchctl bootout "gui/${UID_NUM}/${LABEL}" 2>/dev/null || true
/usr/bin/killall PenRemote 2>/dev/null || true
/usr/bin/hidutil property --set '{"UserKeyMapping":[]}' >/dev/null 2>&1 || true

print "==> 2/4 编译 /Applications/PenRemote.app (v1.2.0)..."
TMP_BIN="$(/usr/bin/mktemp /tmp/penremote.XXXXXX)"
trap '/bin/rm -f "$TMP_BIN"' EXIT

/usr/bin/clang -Wall -Wextra -Werror -O2 -fobjc-arc -fblocks \
    -framework AppKit -framework ApplicationServices -framework Foundation \
    "${SCRIPT_DIR}/PenRemote.m" -o "$TMP_BIN"

run_priv /bin/rm -rf "$APP_PATH"
run_priv /bin/mkdir -p "${APP_PATH}/Contents/MacOS"
run_priv /usr/bin/install -m 0755 "$TMP_BIN" "$BIN_PATH"
/bin/rm -f "$TMP_BIN"

run_priv /usr/bin/tee "${APP_PATH}/Contents/Info.plist" >/dev/null <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key><string>zh_CN</string>
  <key>CFBundleDisplayName</key><string>PenRemote</string>
  <key>CFBundleExecutable</key><string>PenRemote</string>
  <key>CFBundleIdentifier</key><string>io.github.nomothings.pen-remote</string>
  <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
  <key>CFBundleName</key><string>PenRemote</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.2.0</string>
  <key>CFBundleVersion</key><string>3</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
</dict>
</plist>
EOF
run_priv /usr/bin/codesign --force --deep --sign - "$APP_PATH" >/dev/null 2>&1 || true

print "==> 3/4 注册登录自启 LaunchAgent..."
/bin/mkdir -p "${HOME}/Library/LaunchAgents"
/bin/cat > "$AGENT_PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>${LABEL}</string>
  <key>ProgramArguments</key>
  <array>
    <string>${BIN_PATH}</string>
  </array>
  <key>LimitLoadToSessionType</key>
  <array>
    <string>Aqua</string>
  </array>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key>
  <dict>
    <key>SuccessfulExit</key><false/>
  </dict>
</dict>
</plist>
EOF
/bin/chmod 0644 "$AGENT_PLIST"

print "==> 4/4 启动 PenRemote..."
/bin/launchctl enable "gui/${UID_NUM}/${LABEL}" 2>/dev/null || true
/bin/launchctl bootstrap "gui/${UID_NUM}" "$AGENT_PLIST"

print ""
print "PenRemote v1.2.0 已安装并启动（菜单栏右上角会出现铅笔图标）。"
print "首次授权（macOS 27.3）："
print "  系统设置 → 隐私与安全性 → 系统与App保护覆盖 → 点「+」→ 选取 /Applications/PenRemote.app → 选「覆盖系统保护」"
print "  授权生效后，菜单栏铅笔旁的感叹号会在 2 秒内自动消失。"
print ""
print "卸载：zsh ${SCRIPT_DIR}/uninstall.sh"
__PENREMOTE_EOF_INSTALL_SH__

/bin/cat > "${DEST}/uninstall.sh" <<'__PENREMOTE_EOF_UNINSTALL_SH__'
#!/bin/zsh
# Uninstall PenRemote.app and clear UserKeyMapping.

set -euo pipefail

UID_NUM="$(/usr/bin/id -u)"
if [[ "$UID_NUM" -eq 0 ]]; then
    print -u2 "请不要直接用 sudo 运行 uninstall.sh。"
    exit 1
fi

LABEL="io.github.nomothings.pen-remote"
APP_PATH="/Applications/PenRemote.app"

/bin/launchctl bootout "gui/${UID_NUM}/${LABEL}" 2>/dev/null || true
/bin/rm -f "${HOME}/Library/LaunchAgents/${LABEL}.plist"
/usr/bin/killall PenRemote 2>/dev/null || true

if [[ -e "$APP_PATH" ]]; then
    if [[ -w /Applications && -w "$APP_PATH" ]]; then
        /bin/rm -rf "$APP_PATH"
    else
        sudo /bin/rm -rf "$APP_PATH"
    fi
fi

/usr/bin/hidutil property --set '{"UserKeyMapping":[]}' >/dev/null 2>&1 || true
print "PenRemote 已卸载，笔侧键映射已清零。"
__PENREMOTE_EOF_UNINSTALL_SH__

/bin/cat > "${DEST}/README.md" <<'__PENREMOTE_EOF_README_MD__'
# PenRemote

专为 **一加平板 2 Pro / OPPO Pad 4 Pro 原生 macOS（[`onepluspad-2pro-macos`](https://github.com/yzddmr6/onepluspad-2pro-macos)）+ OPPO Pencil 2 / OnePlus Pencil** 打造的极轻触控笔交互增强工具。

单文件 Objective-C 编译，零第三方依赖、常驻内存仅数 MB，解决平板装上 macOS 后手写笔最影响日常体验的两个问题：

| 痛点 | 原生驱动默认行为 | 安装 PenRemote 后 |
|---|---|---|
| **笔尖只能框选、不能滚屏** | 驱动为保留压感将笔上报为 Wacom 数位板事件，落笔拖动恒为左键划词/框选 | **直接划动 = 1:1 平滑惯性滚屏**；**原地长按 0.26s 亮蓝圈再拖 = 选中文字/拖拽**；画图与笔记 App 自动直通原生压感 |
| **蓝牙笔侧键闲置无用** | OPPO Pencil 2 蓝牙侧键上报空键码 `F21 (0x700000070)`，系统无响应 | **单按 / 双击自由自定义快捷键**，内置微信语音/系统听写+回车发送、PPT 翻页等预设 |

> 仅拦截 `ErhaiPenService` 上报的数位板事件（`NX_SUBTYPE_TABLET_POINT`）和笔独有的 `F21` 键码，**完全不影响手指触屏、鼠标、磁吸键盘与触控板，也不改动 ColorOS 分区**。

---

## 核心功能

### 1. 笔尖交互：直划滚屏 + 长按选中
- **轻点**：正常点击、双击选词、三击选段。
- **直接划动**：1:1 像素级平滑滚屏 + 帧率无关惯性滑行；松手前停顿即停，竖直划动自动锁定纵轴，避免 Safari / Chrome 误触左右翻页。
- **原地长按选中**：按住不动 **0.26 秒**（菜单栏支持 `0.20s / 0.26s / 0.35s` 三档切换），笔尖闪烁蓝色提示圈后直接拖动即可划词选中或框选。
- **控件与画画软件直通**：
  - 顶栏菜单、滚动条、滑块、分割条、窗口标题栏自动识别直通拖拽，无需等待长按；
  - 内置常见画图/笔记软件直通列表（无边记 Freeform、预览 Preview、Photoshop、Krita、GoodNotes、Notability、OneNote、Obsidian、Figma、Saber、Excalidraw 等），菜单栏也可一键将**当前前台应用**加入豁免列表。

### 2. 笔侧键：自定义单双击无线遥控
将 OPPO Pencil 2 / OnePlus Pencil 蓝牙侧键发出的 `F21` 经系统原生 `hidutil` 转为无冲突的 `F20`，再拆分为**单击**与**双击**（支持休眠唤醒与蓝牙断连自动恢复）：
- **🎤 语音输入 · 微信输入法（默认）**：单击 = `左 Option`（开关语音），连按 2 下 = `回车` 发送
- **🎙️ 语音输入 · macOS 听写**：单击 = `连按 2 次左 Control`（唤起系统听写），连按 2 下 = `回车` 发送
- **📽️ PPT 翻页**：单击 = 下一页 `→`，连按 2 下 = 上一页 `←`
- **🎛️ 自定义快捷键**：菜单栏点「设置单击/双击笔侧快捷键…」，直接按下任意组合键（如 `⌘↩`、`空格`、`F5`）或单个修饰键（`左/右 Option`、`Control`、`Command`、`Fn`）即可录制绑定
- **⚡ 零延迟纯单击**：可随时关闭双击等待窗口，单击 0ms 即时触发

---

## 快速安装

### 方式一：下载预编译包（推荐，无需 Xcode 命令行工具）
1. 前往右侧 **[Releases](https://github.com/Nomothings/PenRemote/releases)** 下载最新 `PenRemote-arm64.zip` 并解压；
2. 将 `PenRemote.app` 拖入 `/Applications` 并双击运行（可在「系统设置 → 通用 → 登录项」添加开机自启）。

### 方式二：终端一键源码编译安装（自动配置登录自启）
```zsh
curl -fsSL https://raw.githubusercontent.com/Nomothings/PenRemote/main/setup-pen-remote.sh | zsh
```
> 若尚未安装 Xcode Command Line Tools，脚本会触发系统安装提示；安装完成后重新执行 `zsh ~/erhai-pen-remote/install.sh` 即可。

### 首次授权（macOS 27.3 必做）
由于 macOS 27.3 的权限规则，无 Apple 辅助技术资格的 App 不会自动出现在「辅助功能」列表中（详见 [`onepluspad-2pro-macos` FAQ](https://github.com/yzddmr6/onepluspad-2pro-macos/blob/main/docs/FAQ.md)）：
1. 打开 **系统设置 → 隐私与安全性 → 系统与 App 保护覆盖**；
2. 点 **「+」** → 选取 `/Applications/PenRemote.app` → 选择 **「覆盖系统保护」**；
3. 菜单栏右上角铅笔图标旁的 `!` 会在 2 秒内自动消失，无需重启软件。

### 卸载
```zsh
zsh ~/erhai-pen-remote/uninstall.sh
```
（或直接退出菜单栏并删除 `/Applications/PenRemote.app`，退出时会自动清空 `UserKeyMapping`。）

---

## 工作原理
- **笔尖区分**：`onepluspad-2pro-macos` 驱动（`ErhaiPenService`）在每一帧笔触事件上附加 `NX_SUBTYPE_TABLET_POINT`（`kCGEventMouseSubtypeTabletPoint`）。`PenRemote` 通过 `CGEventTap` 仅过滤该子类型事件，普通鼠标/触控板与原生多点触屏零开销直通。
- **侧键区分**：OPPO Pencil 2 / OnePlus Pencil（`VID 0x330a / PID 0x0001`）通过 BLE HID 发送 `Usage 0x07/0x70 (F21)`。`PenRemote` 启动时通过 `hidutil` 将 `0x700000070` 映射到 `kVK_F20 (0x70000006F)` 并吞掉原始 `F20`，退出时自动清零。

---

## English Summary

**PenRemote** is a lightweight native Objective-C menu bar utility for **OnePlus Pad 2 Pro / OPPO Pad 4 Pro running native macOS ([`onepluspad-2pro-macos`](https://github.com/yzddmr6/onepluspad-2pro-macos))** with **OPPO Pencil 2 / OnePlus Pencil**.

- **Pen-tip natural scroll + long-press select**: Drag directly with the pen for 1:1 smooth inertial scrolling; hold still for `0.26s` (configurable: `0.20s / 0.26s / 0.35s`, visual accent ring indicator) to select text or drag. Interactive UI controls (menu bar, scrollbars, sliders, splitters, title bars) and drawing/note apps pass through natively.
- **Customizable side button (1x / 2x click)**: Remaps the pen's BLE `F21` keycode to conflict-free `F20` and dispatches single/double clicks with built-in presets (WeType voice / macOS Dictation + Send, PPT next/prev slide) plus an interactive key & modifier recorder.
- **Zero interference**: Strictly filters `kCGEventMouseSubtypeTabletPoint` and `F21`; finger touch, trackpad, mouse, and ColorOS are untouched.

## License

[MIT](LICENSE)
__PENREMOTE_EOF_README_MD__

/bin/chmod +x "${DEST}/install.sh" "${DEST}/uninstall.sh"
exec /bin/zsh "${DEST}/install.sh"
