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
