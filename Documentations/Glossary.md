# 术语表

本项目专有名词与约定用法。跨项目通用的术语（ABI 与源码兼容性之别、library evolution、Mach-O、metadata、demangle 等）收录在 iCloud Global 镜像的 `Documentations/Glossary.md`，本表不重复登记。

提案或专题文章引入新术语时，同批次登记进本表。

## 术语

### background process（常驻进程）

`device-use` 的第一条要连设备的命令拉起的后台进程（`device-use daemon serve`）。每个可执行文件一个，为每台设备保持一条连接，之后的命令把整条命令行交给它执行；空闲 10 分钟或连接失效时退出，下一条命令再拉起。`device-use daemon status`、`daemon stop` 管理它，`DEVICE_USE_NO_DAEMON=1` 不用它。

- **主要出现在**：`Sources/DeviceUseCommand/Daemon/`、`Sources/DeviceUseCommand/CommandRouting.swift`、`Documentations/Guides/CommandLineUsage.md`

### barrier

发给设备的一个“先处理完之前所有事件”的请求，对应 CoreDevice 各 HID 协议的 `sendBarrier()`。本库每个动作都以 barrier 加 `settleDuration` 等待结束，保证调用返回时事件已送达。

- **主要出现在**：`Sources/DeviceUse/InputSession.swift`、`Sources/DeviceUse/Transport/InputTransport.swift`

### CoreDevice identifier（CoreDevice 标识）

CoreDevice 与 `devicectl` 给每台设备分配的 UUID，例如 `638B051D-4C1F-55B3-BF7B-4BC67D32627B`。它**不是** UDID：同一台设备的 UDID 形如 `00008030-001658391A9B402E`。本库用它在 `DeviceManager.devices` 里找设备；`--device` 两者都接受。

- **主要出现在**：`Sources/DeviceUse/DeviceDescription.swift`、`Sources/DeviceUse/Devicectl/DeviceResolver.swift`

### dtuhidd

设备上开发者磁盘映像里的远程 HID 服务进程（`/System/Developer/usr/libexec/dtuhidd`），接收 CoreDevice 经 `com.apple.coredevice.hid.indigo` 等服务发来的事件。每个能力连接是它的一个会话：会话里建五个虚拟 HID 服务，事件排队到 `backboardd` 接管后才送出。它每个会话泄漏一条到 `backboardd` 的管理连接，所以用久了触摸会被丢弃；结束它（`devicectl device process signal`）后设备按需重新拉起，泄漏清零。

- **主要出现在**：`Sources/DeviceUse/Transport/CapabilityLookupSettling.swift`、`Documentations/Internal/CoreDeviceBinding.md`、`Documentations/Guides/CommandLineUsage.md`

### input script（输入脚本）

`device-use run` 读入的文本：一行一步，写法是去掉 `device-use` 前缀的输入子命令（`tap 509 818`、`type "hello"`），外加只在脚本里有的 `wait <seconds>`；按 shell 规则拆词但不做展开，`#` 起注释。整份脚本先校验再连接，在同一个会话上按序执行，遇到第一个失败的步骤即停。

- **主要出现在**：`Sources/DeviceUseCommand/Script/`、`Sources/DeviceUseCommand/Commands/RunCommand.swift`

### keyframe（触摸关键帧）

`touch` / `touch(through:)` 里的一个时刻：一到两根手指各在哪里，以及到下一时刻（最后一帧是到抬起）还有多久。命令行写成 `x,y` 或 `x,y+x,y`，后面跟秒数；手指在相邻两帧之间走直线。同一段触摸里每帧的手指数相同。

- **主要出现在**：`Sources/DeviceUse/Gestures/TouchKeyframe.swift`、`Sources/DeviceUse/Gestures/GesturePlanner.swift`、`Sources/DeviceUseCommand/Options.swift`

### normalized coordinates（归一化坐标）

屏幕上的位置写成宽、高的 0–1 比例，原点在设备原生竖屏方向的左上角。CoreDevice 的 digitizer 只收这种坐标；`pixels` 与 `points` 都先换算成它。调用方传的位置按截图方向量（`--orientation` / `ScreenOrientation`），横屏时先转成原生竖屏再交给 digitizer，所以 `--space normalized` 在横屏下是横屏截图上的比例，不等于这里的值。

- **主要出现在**：`Sources/DeviceUse/ScreenLocation.swift`

### remote HID（远程 HID）

CoreDevice 经设备隧道把 HID 事件（触摸、键盘、按键、滚动）注入设备的能力，功能标识为 `com.apple.coredevice.feature.remote.hid.*`，设备端服务为 `com.apple.coredevice.hid.indigo`、`com.apple.coredevice.hid.universalhid` 等。Xcode 27 的 Device Hub 用它实现鼠标键盘操控；本库发的所有输入都走它。

- **主要出现在**：`Sources/DeviceUse/Transport/CoreDeviceInputTransport.swift`
- **延伸阅读**：[配套提案的前期调研](Evolutions/0001-physical-device-input.md#前期调研)

### settle duration（稳定时间）

每个动作发完 barrier 之后的等待时间，`InputSession.Configuration.settleDuration`，默认 100 ms。它只保证事件送达，不包括 App 处理事件、播放动画的时间。

- **主要出现在**：`Sources/DeviceUse/InputSession.swift`

### still screen（画面静止）

`wait-for-stable-screen` / `waitForStableScreen(for:timeout:in:)` 等的状态：连续若干秒（`--for`，默认 1 秒）里，每张截图与这段时间的第一张相比，变化的像素不超过整张截图的 0.03%（任一通道差超过 2/255 才算这个像素变了）。闪烁的光标、状态栏时钟、毛玻璃的渲染噪声不算变化。它与 [settle duration（稳定时间）](#settle-duration稳定时间)无关：稳定时间是每个动作送达之后固定等的 100 毫秒，画面静止是看截图判断界面不再变化。

- **主要出现在**：`Sources/DeviceUse/InputSession.swift`、`Sources/DeviceUse/ScreenshotPixels.swift`、`Sources/DeviceUseCommand/Commands/WaitForStableScreenCommand.swift`

### stub XCFramework（桩 XCFramework）

`Frameworks/CoreDevice.xcframework`：不含可执行代码，只有手写的 `.swiftinterface` 与 `tapi` 生成的 `.tbd` 符号桩，让 SwiftPM 能在不用 `unsafeFlags` 的情况下 `import CoreDevice` 并链接；运行时加载的是 Xcode 安装的真框架。

- **主要出现在**：`Frameworks/`、`Scripts/GenerateCoreDeviceStub.sh`
- **延伸阅读**：[实现说明](Internal/CoreDeviceBinding.md)

### text recognition（截图找字）

用 Mac 的 Vision 框架从设备的全分辨率截图上按行读出文字，得到每行的文字、置信度和截图上的像素矩形（`RecognizedText`），再按“去空白、不分大小写与全半角，整行等于优先于包含”的规则找某段文字。`find-text` 列出读到的行，`tap --text` 等点击命令点在唯一命中那一行的中心，`wait-for-text` 反复读屏等文字出现或消失，`paste --allow-prompt` 靠它认出系统的粘贴确认框。它只认截图上的字，不读界面层级与无障碍信息。

- **主要出现在**：`Sources/DeviceUse/TextRecognition/`、`Sources/DeviceUse/InputSession.swift`、`Sources/DeviceUseCommand/Commands/TextCommands.swift`
- **延伸阅读**：[截图找字的提案](Evolutions/0009-screen-text-recognition.md)、[使用指南](Guides/CommandLineUsage.md)
