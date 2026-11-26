# 0004 - device-input 补齐截图、转方向、更多手势与 App 控制

- **状态**: Implemented
- **作者**: JH
- **创建日期**: 2026-11-26
- **最后更新**: 2026-11-26
- **所属愿景**: 无
- **关联提案**: [0001 经 CoreDevice 远程 HID 控制真机输入的库与命令行](0001-physical-device-input.md)、[0002 随库发布的 agent 插件](0002-agent-plugin.md)、[0003 `device-input run`：一次连接连续执行多步输入](0003-run-script.md)
- **实现分支 / PR**: `feature/self-contained-device-control`（从 `feature/run-script` 切出）
- **配套文档**: [使用指南](../Guides/CommandLineUsage.md)“截图”“设备方向”“安装、启动、结束 App”“双击、拖动与关键帧触摸”四节、[实现说明](../Internal/CoreDeviceBinding.md)、[术语表](../Glossary.md)“keyframe”
- **网页版**: 同目录同名的 `.html`

## 摘要

让 `device-input` 不靠 sim-use、也不开 Xcode，就能完成真机上“截图 → 操作 → 再截图”的循环，并补上 Xcode 27 设备交互有、本库还没有的操作。实际交付四块：

1. **手势**：双击（`double-tap`）、按住后拖动（`drag`）、一到两根手指的关键帧触摸（`touch`），走远程 HID。
2. **截图**：`screenshot <path>`，经 `devicectl device capture screenshot`。
3. **App 控制**：`install`、`launch`（可带启动参数和环境变量）、`terminate`，经 `devicectl`。
4. **转方向**：`orientation` 读当前方向，`orientation <value>` 让设备报告另一个方向，都经 `devicectl device orientation`。

所有新命令同时是 `device-input run` 的脚本步骤。库 `DeviceInput` 只做纯新增：`InputSession` 增加对应方法，另有 `TouchKeyframe`、`Screenshot`、`DeviceOrientation` 三个新类型和一个新错误码 `applicationNotFound`。命令行与插件版本都升到 0.3.0。

原计划的第五块“读界面”（`ui`，照 Xcode 的做法加载 XCTest、经设备上的 testmanagerd 取界面快照）没有做：探针证实 macOS 的 `remoted` 不允许 Xcode 以外的进程建立这条连接（见“探针结果”）。读界面按用户决定移进后续工作，skill 里读界面仍指向 sim-use。转方向原本也计划走 testmanagerd，探针中发现这台真机的开发者磁盘映像直接提供方向能力，改走 `devicectl` 并在真机上验证通过。

## 动机

- **本库看不到屏幕**：skill 让 agent 配合 `sim-use ios-device screenshot` 或 `devicectl` 截图（原 `AgentPlugins/device-input/skills/device-input-cli/SKILL.md:46`），根命令的说明也指向 sim-use（原 `Sources/DeviceInputCommand/DeviceInputCommandLine.swift:12`）。用 `device-input` 的 agent 每轮都要切换两个工具，设备标识也要各写一遍。
- **读界面只有一个残缺的替代**：`sim-use ios-device ui` 经无障碍审计守护进程读界面，只对开发签名的前台 App 有效，而且不带坐标（原 `SKILL.md:57`；0001 提案“前期调研”），所以点哪里只能从截图估。本提案调研了 Xcode 的做法，但它对第三方进程不开放，这个问题留给后续工作。
- **缺 Xcode 设备交互有的手势**：原 `Sources/DeviceInputCommand/Commands/TouchCommands.swift` 只有 `tap`、`long-press`、`swipe`、`pinch`、`rotate`。
  - 列表重排、拖放要“按住不放再移动”。`long-press` 抬起后 `swipe` 是另一次触摸，做不出来。
  - 双击只能写两条 `tap`：分成两条命令时，每条各要约 1 秒建连接；写进 `run` 时，两步之间隔着 barrier 和 100 ms 稳定时间，间隔由实现决定，调用方控制不了。
  - 任意的两指轨迹（比如两指同向滑动）没有命令能表达。
- **验证自己的 App 还得开 Xcode**：装 App、带参数重启、结束进程，要手写 `devicectl` 命令，还得自己从 `info processes` 里查 pid。
- **转方向做不到**：横屏界面没法从命令行触发，0001 记下的“横屏坐标换算”后续项也就一直没法在真机上核实。

## 前期调研

### `devicectl` 实测

环境：iPhone 11，iOS 27.2.1，有线连接；CoreDevice 689.2（`/Library/Developer/PrivateFrameworks/CoreDevice.framework/Versions/A/Resources/bin/devicectl`）；2026-11-26。以下命令都不发输入。

- `device capture screenshot --device <id> --destination <path>`：0.84 秒，桌面截图为 828×1792 的 PNG（16 位 RGB），与 `--space pixels` 是同一套坐标。JSON 的 `result` 是 `{destination, deviceIdentifier, width, height, imageFormat}`。
- `device orientation get --device <id>`：0.34 秒，`result` 是 `{deviceOrientation: "faceUp", deviceOrientationNonFlat: "landscapeRight", deviceIsOrientationLocked: false}`（手机平放在桌上）。`orientation set <portrait|portraitUpsideDown|landscapeLeft|landscapeRight|faceUp|faceDown>` 和 `orientation rotate <left|right>` 也存在，帮助写的是“Query or set simulated device physical orientation (for devices that supported it)”。设置没有试，因为会改变设备状态。
- `device info apps --device <id>`：0.70 秒，默认只列开发者装的 App；`--include-all-apps` 列全部，`--bundle-id <id>` 精确匹配。每项有 `bundleIdentifier`、`name`、`url`（`file:///private/var/containers/Bundle/Application/<UUID>/Excel.app/`）、`builtByDeveloper` 等。
- `device info processes --device <id>`：0.38 秒，`result.runningProcesses` 每项是 `{executable: <file URL>, processIdentifier}`，615 个进程。按 App 的 `url` 前缀匹配 `executable`，就能从 bundle ID 找到 pid。
- `device process launch [--terminate-existing] [-e <JSON>] [--activate|--no-activate] <bundle-id> [-- <arguments>]`：默认把 App 调到前台；`-e` 收一个 JSON 字典。没有运行。
- `device process terminate --device <id> --pid <pid> [--kill]`：只按 pid。没有运行。
- `device install app --device <id> <path>`：帮助说结果里有 `launchServicesIdentifier`。没有运行，返回的 JSON 字段等第 3 步用真实安装核对。

### Xcode 27.2（27B52）设备交互的逆向结论

静态分析，没有连设备。地址与完整调用链记在 `/Volumes/RE/Xcode/27.2-27B52/README.md` 的 “Device interaction on a physical device” 一节，数据库在同目录的 `IDEDeviceInteraction`、`XCUIAutomation`、`XCTest`、`XCTDaemonControl`、`XCTDaemonControlMobileDevice`、`XCTAutomationSupport` 下。标【反编译】的是对照过反汇编的，标【推测】的没有。

- **Xcode 的设备交互不经远程 HID**：插件 `Xcode.app/Contents/PlugIns/IDEDeviceInteraction.framework` 链接 XCTest、XCTAutomationSupport、XCTHarness，不链接 CoreDevice。读界面、转方向、发触摸都经 XCUIAutomation 的进程内远程自动化客户端，由它与设备上的 testmanagerd 通信【反编译】。
- **建会话**【反编译】：`HardwareDestinationProvider.provide(uuid:)` 依次调用：
  1. `+[XCUIRemoteDeviceManager setPrefersDDIServices:YES]`；
  2. `-[XCUIRemoteDeviceManager uncachedDeviceWithCoreDeviceIdentifier:name:nil platform:2 error:]`（iOS 为 2）；
  3. `-[XCUIDevice enableAutomationMode:]`；
  4. `-[XCUIDevice system]`。
  每个进程第一次用之前调一次 C 函数 `XCUIEnableRemoteAutomationNoTests(&error)`：它装上一份 `XCTestConfiguration`（initializeForUITesting、runsInNonTest、initializeForMultiDevice 为 YES），让 `+[XCUIDevice localDevice]` 不去自动化本机。所有 XCUI 调用都放在主线程上。
- **通道**【反编译】：`XCTDaemonControlMobileDevice` 调 `RemoteDevice.connect()`，持有一个使用断言让设备开启开发者磁盘映像服务，等设备报告 `developerDiskImageServicesEnabled` 后，用 CoreDevice 的 `createServiceSocket` 打开服务 `com.apple.dt.testmanagerd.remote.automation`，在上面跑 DTX 消息协议，对端协议是 `XCTDRemoteAutomationServer`（`_XCTD_*` 消息）。不需要在设备上装测试 App，也不需要 workspace 或 xctestrun。
- **截界面**【反编译】：`-[XCUISystem activeForegroundApplications]` 取前台 App，逐个检查 `hasAutomationSession`（失败时清缓存重试一次），再调 `-[XCUIElement snapshotForDeviceInteractionOrError:]`，参数 `{PreTransformFrames: YES}`，对应 `_XCTD_fetchSnapshotForElement:attributes:parameters:`。宿主侧没有签名限制，所以 SpringBoard 和第三方 App 应该都能读【推测】。
- **点击点由 Xcode 自己算**【反编译】：不是 XCTest 的 `hitPoint`。从屏幕范围出发，每遇到一个尺寸为正的 Window，就把裁剪范围收窄为“窗口 ∩ 当前裁剪”；元素的点击点是“frame ∩ 裁剪”的中心。Application 元素、远程叶子（类型 `0x1000` 且没有子元素，即由别的进程托管、无障碍没展开的内容）和交集为空的元素没有点击点；完全在裁剪范围外的元素，除非子元素还有输出，否则整行省略。
- **方向**【反编译】：“Device orientation” 来自 `-[XCUIDevice orientation]`（`_XCTD_getDeviceOrientation`），“Application UI orientation” 来自 `-[XCUIApplication interfaceOrientation]`（`_XCTD_getInterfaceOrientation`，整台设备一个值）。设置走 `setOrientation:` → `_XCTD_updateDeviceOrientation:`，即 XCUITest 用的模拟方向。CoreDevice 的方向能力只出现在 `SimulatorCoreDevicePlugin`（字符串写着只适用于 iPhone 模拟器）和 `CoreDevicePopCoreDeviceExtension` 里，所以 `devicectl device orientation set` 在零售 iPhone 上多半不能用【推测】。
- **坐标**【反编译】：`PreTransformFrames` 下的 frame 是 App 当前界面方向下的点。`OrientationAwareXCUIDeviceInteractor` 把它换算成竖屏坐标（W、H 是竖屏宽高）：倒置为 (W−x, H−y)，landscapeRight 为 (W−y, x)，landscapeLeft 为 (y, H−x)。这个换算与远程 HID 的竖屏坐标对得上【推测】。
- **触摸的时间安排**【反编译】：Xcode 用 `XCSynthesizedEventRecord` 与 `XCPointerEventPath`，经 testmanagerd 合成。
  - 单击按住 0.05 秒。
  - 双击是两段：0–0.05 秒、0.15–0.2 秒。
  - 拖动先按住，在 hold（默认 0.5 秒）时报告一次起点，在 hold + move（默认 1.0 秒）时到达终点，然后抬起。
  - 多指 `mt` 每根手指一条路径。第 k 个关键帧的时间是前面各段时长之和，最后一段时长是抬起前的停留。
- **版本**：Xcode 26.6 没有 `XCUIEnableRemoteAutomationNoTests`、`setPrefersDDIServices:` 和 `snapshotForDeviceInteractionOrError:`，27.3 beta 都有。本机实查：`Xcode.app/Contents/SharedFrameworks/XCTest.framework/XCTest` 导出 `_XCUIEnableRemoteAutomationNoTests` 与 `_XCUIDisableRemoteAutomationNoTests`，并重导出 `XCTestCore` 与 `XCUIAutomation`；同目录还有 `XCTAutomationSupport`、`XCTDaemonControl`、`XCTDaemonControlMobileDevice`、`XCTHarness`。
- **宿主侧没有权限门槛**【反编译】：唯一的 `SecTaskCopyValueForEntitlement` 只用来决定 `prefersDDIServices` 的默认值，显式调用 setter 就绕过了。CoreDevice 的 `createServiceSocket` 没找到权限检查【推测】，它和本库已在用的能力查找是同一套机制。

### 本库现状

- 远程 HID 的触摸一次最多两根手指：`digitizer.send(pointOne:pointTwo:eventType:edge:target:)`（`Sources/DeviceInput/Transport/CoreDeviceInputTransport.swift:51`），`TouchContacts` 也只有 `primary` 与 `secondary`（`Sources/DeviceInput/Transport/InputTransport.swift`）。
- 所有手势都由纯计算的 `GesturePlanner` 排出带时间的触点表，再由 `InputSession.perform(_:)` 发送（`Sources/DeviceInput/Gestures/GesturePlanner.swift`、`Sources/DeviceInput/InputSession.swift`），失败时保证抬起手指。新手势照这个模式加。
- `devicectl` 都经 `DevicectlClient.runJSONCommand`，测试替换这个闭包、喂样本 JSON（`Sources/DeviceInput/Devicectl/DevicectlClient.swift`）。新增的 `devicectl` 调用照这个模式加。
- `ScreenGeometry.rotationFromNativeOrientation` 已能从 `devicectl device info displays` 读出界面旋转角度，但坐标一律按原生竖屏解释（实现说明“已知降级”）。

### 探针结果（2026-11-26，第 4 步）

探针源码在 `/Volumes/DerivedData/Agents.noindex/claude/Probes/xctest-remote-automation/main.swift`（不进仓库），在 iPhone 11（iOS 27.2.1）上跑了三次，结论一致：**不是 Xcode 的进程拿不到 testmanagerd 的自动化连接。**

- **前几步都通了**：`dlopen` XCTest 用 0.05 秒；`XCUIEnableRemoteAutomationNoTests` 返回成功；`XCTDaemonControl` 日志显示“DDI Services already enabled”，并成功拿到使用断言（“Initialized for XCUI testing”），设备状态为可用。调用签名都先从框架里静态核对过：两个 C 函数是 `BOOL f(NSError **)`，`uncachedDeviceWithCoreDeviceIdentifier:name:platform:error:` 的编码是 `@48@0:8@16@24q32^@40`，`enableAutomationMode:` 是 `B24@0:8^@16`，`snapshotForDeviceInteractionOrError:` 是 `@24@0:8^@16`。
- **卡在建 socket**：`-[XCUIRemoteDeviceManager uncachedDeviceWithCoreDeviceIdentifier:…]` 返回 `CoreDeviceError 4000`（“A connection to this device could not be established.”，底层 POSIX 83）。本进程没有直连设备服务的权限，CoreDevice 把 `CreateServiceSocketActionDeclaration` 转给 CoreDeviceService（另一个进程）执行；系统日志里 `remoted` 记录 `service_handler: Client lacks privilege to interact with service with name com.apple.dt.testmanagerd.remote.automation (client="pid/<CoreDeviceService>")`，随后 CoreDeviceService 报 `remote_service_connect_socket failed … (errno=83)`。每隔 1 秒重试 15 次，结果相同，不是设备还没被发现的时序问题。
- **为什么 Xcode 能通（推测，未验证）**：Xcode 的签名带着 Apple 私有的测试权限 `com.apple.private.dt.xctest.interaction-client`、`com.apple.dt.testmanagerd.control.client`、`com.apple.private.dt.xcode.set-responsible-process-for-ui-testing`，CoreDeviceService 带的是 `com.apple.private.dt.testmanagerd.client` 与 `com.apple.private.remoted.coredevice`。第三方签名的程序不能声明 `com.apple.private.*` 权限。本库不去绕开这道权限检查。
- **转方向另有出路**：同一次运行里 CoreDeviceService 列出的设备能力中有 `Device Orientation (com.apple.coredevice.feature.remote.devicecontrol.orientation)`，实现是 `…orientation.coredeviceaction.ddi`，状态 `available`。这与逆向时“只在模拟器插件里”的推测相反：这台真机的开发者磁盘映像就提供方向控制，`devicectl device orientation set` 很可能直接可用。随后经用户同意在真机上实测通过，见下一节。
- **附带发现**：设备上的开发者磁盘映像来自 27.3 beta（Build Update 27C5020n，XCTest-25511），而选中的 Xcode 是 27.2（XCTest 25435）。与这次失败无关（失败发生在宿主侧的 `remoted`），记在这里供以后排查。
### 转方向实测（2026-11-26，经用户同意）

在桌面第一页上依次执行，都不发触摸或按键：

- `devicectl device orientation set --device <id> landscapeLeft`：0.29 秒，输出 `New Device Orientation: landscapeLeft`；JSON 的 `result` 是 `{deviceIdentifier, deviceIsOrientationLocked: false, deviceOrientation: "landscapeLeft", deviceOrientationNonFlat: "landscapeLeft"}`。
- 随后 `orientation get` 读到 `landscapeLeft`（手机其实平放在桌上，之前读到的是 `faceUp`），说明读到的是设置的值。
- `device info displays` 仍是 828×1792、`rot0`，截图也仍是 828×1792：iPhone 的桌面不转横屏，所以这次看不出横屏 App 的截图怎么出图。
- `orientation set portrait` 后读回 `portrait`，设备留在竖屏。

### 真机输入验证（2026-11-26，经用户同意）

用这个分支编出的 `device-input`，在 iPhone 11 的地图 App 里逐步截图确认（截图在 `/Volumes/DerivedData/Agents.noindex/claude/Logs/self-contained-device-control/verify-*.png`，不进仓库）：

- `launch com.apple.Maps --json`：1.1 秒，返回 `Launched com.apple.Maps (pid 640)`，地图到了前台。`devicectl` 的 `result.process.processIdentifier` 与实现假设的一致。
- `double-tap 560 640`（公园空地）：地图放大一级，地名与楼块明显变大，底部搜索面板随之收起。
- `touch 164,900+664,900 0.5 364,900+464,900 0`：两指捏合，地图缩小好几级。
- `drag 414 1150 414 550 --hold 0.2 --duration 0.6`：地图上移，定位点从 y≈820 到 y≈182（拖动 600 像素加少许惯性）。按住时间特意缩短到 0.2 秒：地图里按住 0.5 秒会落下标记点。
- `terminate com.apple.Maps`：约 2 秒，地图结束、回到桌面；再执行一次输出 `com.apple.Maps was not running`，退出码 0；`terminate com.example.NotInstalled --json` 报 `applicationNotFound`，退出码 1。
- 结束后设备停在桌面第一页、竖屏。

### 还没有验证的

- 横屏 App 下 `devicectl` 截图是按竖屏还是横屏出图，以及截图坐标与远程 HID 坐标在横屏下的关系（0001 留下的后续项）。
- `devicectl install app` 的实际效果（没有可装的 `.app`），以及对已在运行的 App 再 `launch`（不带 `--terminate-existing`）的表现。
- `drag` 用默认 0.5 秒按住时，能否在可重排的列表里拿起一行（这次只在地图里用 0.2 秒验证了“按住后不抬手地移动”）。

## 提议方案

### 两条通道，各管一块

| 通道 | 负责 | 何时建立 |
|---|---|---|
| 远程 HID（已有） | 全部触摸、按键、键盘、粘贴里的 Command-V | 建会话时连接，能力按需取得 |
| `devicectl` 公开 JSON（已有，扩充） | 截图、读写方向、App 安装/启动/结束、剪贴板、设备与屏幕信息 | 每次调用起一个子进程 |

原计划的第三条通道“XCTest 远程自动化”（读界面、设置方向）被 `remoted` 的权限检查挡住，没有加入，见“探针结果”与“读界面：为什么这次不做”。触摸始终走远程 HID：它已经验证过、延迟低，也不依赖 Xcode 的私有 Objective-C 接口。

### 命令行

```sh
# See the screen
device-input screenshot /tmp/screen.png

# More gestures
device-input double-tap 414 896
device-input drag 700 600 700 1200 --hold 0.5 --duration 1
device-input touch 300,900+528,900 0.5 380,900+448,900 0.2   # two fingers pinching in

# Orientation
device-input orientation               # the current device orientation
device-input orientation landscape-left
device-input orientation portrait      # set it back when done

# Apps
device-input install Build/Products/Debug-iphoneos/MyApp.app
device-input launch com.example.MyApp --terminate-existing --environment DEBUG_MODE=1 -- --reset-state
device-input terminate com.example.MyApp
```

脚本里同样能用，`screenshot` 照常写路径：

```text
launch com.example.MyApp --terminate-existing
wait 2
screenshot /tmp/before.png
drag 414 1500 414 400 --hold 0.6
screenshot /tmp/after.png
```

### 库

```swift
let session = try await InputSession(device: "JH's Test iPhone")

// Simplest: look at the screen.
let screenshot = try await session.screenshot()
try screenshot.pngRepresentation.write(to: URL(filePath: "/tmp/screen.png"))

// Common: double-tap, then reorder a list row.
try await session.doubleTap(at: .pixels(x: 414, y: 896))
try await session.press(at: .pixels(x: 700, y: 600), forDuration: .milliseconds(600), thenDragTo: .pixels(x: 700, y: 1200))

// Most involved: relaunch an app in landscape and pinch with two fingers.
try await session.launchApplication(
    bundleIdentifier: "com.example.MyApp",
    arguments: ["--reset-state"],
    environment: ["DEBUG_MODE": "1"],
    terminatingExisting: true)
try await session.setOrientation(.landscapeLeft)
try await session.touch(through: [
    TouchKeyframe(.pixels(x: 300, y: 900), .pixels(x: 528, y: 900), duration: .milliseconds(500)),
    TouchKeyframe(.pixels(x: 380, y: 900), .pixels(x: 448, y: 900), duration: .milliseconds(200)),
])
try await session.setOrientation(.portrait)
```

### 非目标

- **读界面**（列出元素与点击点）：探针证实 Xcode 的通道不对第三方进程开放，移进后续工作。
- 触摸改走 XCTest 的事件合成，或支持三根以上手指：远程 HID 最多两指，现有两指手势已覆盖缩放与旋转。
- 同一段 `touch` 里中途增减手指：每个关键帧的手指数必须相同。远程 HID 在“两指变一指”时的行为没有验证过。
- 编译 App：Xcode 的 InstallAndRun 会先构建，本库只安装已经构建好的 `.app`。
- 按截图坐标点击时做横屏换算：坐标仍按原生竖屏解释，横屏换算留作后续项（0001 已记）。
- 模拟器、Wi‑Fi 连接的设备、录屏、打开 URL、后台常驻进程。

## 改动地图

| 文件 / 类型 | 动作 | 改什么 | 为什么 | 步骤 |
|---|---|---|---|---|
| `Sources/DeviceInput/Gestures/GesturePlanner.swift` · `GesturePlanner`、`PlannedKeyframe` | 修改 | 加 `doubleTap(at:)`、`pressThenDrag(from:to:holdDuration:duration:frameInterval:)`、`keyframes(_:frameInterval:)`；逐帧移动抽成私有的 `intermediatePositions`；`TouchContacts.interpolated(towards:fraction:)` | 新手势的触点表仍由纯函数排出，可单测 | 1 |
| `Sources/DeviceInput/Gestures/TouchKeyframe.swift` · `TouchKeyframe` | 新增 | 公开值类型：一到两个 `ScreenLocation` 加一段时长 | `touch(through:)` 的参数 | 1 |
| `Sources/DeviceInput/InputSession.swift` · `InputSession` | 修改 | 加 `doubleTap(at:)`、`press(at:forDuration:thenDragTo:duration:)`、`touch(through:)` | 库的公开入口 | 1 |
| `Sources/DeviceInputCommand/Commands/TouchCommands.swift` | 修改 | 加 `DoubleTapCommand`、`DragCommand`、`TouchCommand`，都遵循 `InputStep` | 命令行与脚本步骤 | 1 |
| `Sources/DeviceInputCommand/Options.swift` · `TouchKeyframeArgument` | 修改 | 解析 `x,y` 与 `x,y+x,y` 形式的关键帧与时长 | `touch` 的参数格式 | 1 |
| `Sources/DeviceInputCommand/Script/InputScript.swift` · `ScriptStepParser` | 修改 | 子命令列表加入每一步的新命令 | 新命令都能写进脚本 | 1、2、3、6 |
| `Sources/DeviceInputCommand/DeviceInputCommandLine.swift` | 修改 | 注册新子命令；版本 0.3.0；说明里截图改指 `screenshot`，概述改为“输入、截图、方向与 App” | 根命令 | 1、2、3、6、7 |
| `Sources/DeviceInput/Screenshot.swift` · `Screenshot` | 新增 | 公开值类型：`pngRepresentation`、`pixelWidth`、`pixelHeight` | `screenshot()` 的返回值 | 2 |
| `Sources/DeviceInput/Devicectl/DevicectlClient.swift` | 修改 | 加 `captureScreenshot`、`installApplication`、`launchApplication`、`applications(withBundleIdentifier:ofDevice:)`、`runningProcesses`、`terminateProcess`、`deviceOrientation`、`setDeviceOrientation`；`runCheckingOutcome`；`arguments(_:writingJSONTo:)` 把输出选项插在 `--` 之前 | 都是 `devicectl` 的公开 JSON | 2、3、6 |
| `Sources/DeviceInput/Devicectl/DevicectlModels.swift` | 修改 | `DevicectlScreenshot`、`DevicectlApplicationList`、`DevicectlProcessList`、`DevicectlLaunchedProcess`、`DevicectlOrientation` | 同上 | 2、3、6 |
| `Sources/DeviceInput/InputSession.swift` · `InputSession` | 修改 | 加 `screenshot()`、`orientation`、`setOrientation(_:)`、`installApplication(at:)`、`launchApplication(bundleIdentifier:arguments:environment:terminatingExisting:)`、`terminateApplication(bundleIdentifier:)` | 库的公开入口 | 2、3、6 |
| `Sources/DeviceInputCommand/Commands/ScreenshotCommand.swift` | 新增 | `ScreenshotCommand`（`screenshot <path>`） | 命令行与脚本步骤 | 2 |
| `Sources/DeviceInput/ApplicationBundle.swift` · `ApplicationBundle` | 新增 | 从 `.app` 的 `Info.plist` 读 bundle ID，不是 App 包就报 `applicationNotFound` | 安装前在本机核对路径，库与命令行共用 | 3 |
| `Sources/DeviceInputCommand/Commands/ApplicationCommands.swift` | 新增 | `InstallCommand`、`LaunchCommand`、`TerminateCommand` | 命令行与脚本步骤 | 3 |
| `Sources/DeviceInput/DeviceInputError.swift` · `DeviceInputError.Code` | 修改 | 加 `applicationNotFound` | 新的失败种类 | 3 |
| `Sources/DeviceInput/DeviceOrientation.swift` · `DeviceOrientation` | 新增 | 公开枚举，六个方向，原始值与 `devicectl` 相同 | `orientation` 与 `setOrientation(_:)` 用 | 6 |
| `Sources/DeviceInputCommand/Commands/OrientationCommand.swift` · `OrientationCommand`、`OrientationName` | 新增 | `orientation [<value>]`，取值用连字符 | 命令行与脚本步骤 | 6 |
| 探针（不进仓库，`/Volumes/DerivedData/Agents.noindex/claude/Probes/xctest-remote-automation/`） | 新增 | 加载 XCTest、建远程自动化、截一次界面、打印耗时与概要 | 实现读界面前先证明设备端接受本进程（结论：不接受） | 4 |
| `Tests/TestingSupport/Fakes/RecordingDevicectl.swift` · `RecordingDevicectl` | 新增 | 按命令返回预置 JSON、记录每条命令 | App 与方向测试不连设备 | 3 |
| `Tests/TestingSupport/Fixtures/DevicectlFixtures.swift`、`InputSessionFixtures.swift` | 修改 | 截图（按真机输出整理）、App 列表、进程列表、启动结果、方向的样本；`DevicectlClient.capturingScreenshots` 像 `devicectl` 一样把 PNG 写到 `--destination` | 解码与流程按真实数据测 | 2、3、6 |
| `Tests/DeviceInputTests/InputSessionGestureTests.swift` | 新增 | 双击、拖动、关键帧的事件与时间，失败时抬起手指 | 第 1 步行为 | 1 |
| `Tests/DeviceInputTests/InputSessionScreenTests.swift` | 新增 | 截图数据、尺寸、临时文件清理、文件缺失 | 第 2 步行为 | 2 |
| `Tests/DeviceInputTests/InputSessionApplicationTests.swift` | 新增 | 安装、启动、结束（含找 pid、没在运行、没装） | 第 3 步行为 | 3 |
| `Tests/DeviceInputTests/InputSessionOrientationTests.swift` | 新增 | 读写方向、未知方向名 | 第 6 步行为 | 6 |
| `Tests/DeviceInputTests/DevicectlClientTests.swift` | 修改 | 新命令的参数与解码；输出选项排在 `--` 之前 | 第 2、3、6 步行为 | 2、3、6 |
| `Tests/DeviceInputCommandTests/` 各文件 | 修改 | 新命令的解析、校验、步骤输出，脚本里的新步骤，版本号 | 命令行行为 | 1、2、3、6 |
| `Tests/DeviceInputTests/OnDeviceTests.swift` | 修改 | 只读的真机测试：截图尺寸等于屏幕尺寸、读方向 | 不发输入，可随时跑 | 2、6 |
| `Documentations/Guides/CommandLineUsage.md` | 修改 | 截图、设备方向、App、新手势四节；核心概念、深入、已知限制、验证 | 调用方契约 | 1、2、3、6 |
| `Documentations/Internal/CoreDeviceBinding.md` | 修改 | 新的 `devicectl` 命令与输出选项顺序、App 进程匹配、读界面探针的结论、转方向走 `devicectl` | 维护者会踩的决策 | 7 |
| `Documentations/Glossary.md` | 修改 | 加 keyframe（触摸关键帧） | 新术语 | 1 |
| `README.md` | 修改 | 命令列表与示例 | 对外文档 | 1、2、3、6 |
| `AgentPlugins/device-input/skills/device-input-cli/SKILL.md` | 修改 | 每步同批更新：命令、循环改用 `device-input screenshot`、方向与 App 的注意事项、错误码表；读界面仍指向 sim-use | skill 与命令行同批更新是项目规则 | 1、2、3、6 |
| `AgentPlugins/device-input/.claude-plugin/plugin.json`、`.codex-plugin/plugin.json` | 修改 | 版本 0.2.0 → 0.3.0（第 1 步改一次） | skill 有改动就要升版本 | 1 |
| `Documentations/Evolutions/README.md`、`Documentations/README.md` | 修改 | 登记本提案 | 文档索引 | 建档 |

原计划而没有做的：`Sources/DeviceInput/Automation/`（`UserInterfaceAutomation`、`XCTestRemoteAutomation`）、`Sources/DeviceInput/UserInterface/`（`UserInterfaceSnapshot`、`SnapshotSummarizer`）、`UserInterfaceCommand`、`CommandOutput` 的 `UserInterfaceResult`、`RecordingUserInterfaceAutomation`、`SnapshotSummarizerTests`，以及错误码 `automationUnavailable`、`automationFailed`。

## 架构图

改了什么：

```text
DeviceInputCommand/
├── Commands/
│   ├── TouchCommands.swift        ~ + DoubleTapCommand, DragCommand, TouchCommand
│   ├── ScreenshotCommand.swift    + screenshot <path>
│   ├── ApplicationCommands.swift  + install, launch, terminate
│   └── OrientationCommand.swift   + orientation [value]
├── Options.swift                  ~ + TouchKeyframeArgument
└── Script/InputScript.swift       ~ every new command is a script step

DeviceInput/
├── InputSession                   ~ + doubleTap, press(thenDragTo:), touch(through:)
│                                  ~ + screenshot, orientation, setOrientation
│                                  ~ + installApplication, launchApplication, terminateApplication
├── Gestures/                      ~ GesturePlanner + doubleTap, pressThenDrag, keyframes
│                                  + TouchKeyframe
├── Devicectl/DevicectlClient      ~ + capture screenshot, orientation get/set, info apps/processes,
│                                      install app, process launch/terminate; output options before --
├── ApplicationBundle              + bundle identifier from the .app's Info.plist
├── Screenshot, DeviceOrientation  + public value types
└── Transport/ (remote HID)          unchanged
```

结束 App 的调用链：

```text
device-input terminate com.example.MyApp
└── InputSession.terminateApplication(bundleIdentifier:)
    ├── devicectl device info apps --include-all-apps --bundle-id <id>
    │   └── none -> applicationNotFound
    ├── devicectl device info processes
    │   └── keep executables inside the bundle URL (without /private, with a trailing /)
    └── devicectl device process terminate --pid <pid>    for each match
        └── none matched -> false ("was not running", exit 0)
```

## 详细设计

### 新手势

`GesturePlanner` 新增三个纯函数，`InputSession` 照现有方式转成坐标、交给 `perform(_:)` 发送。失败时“已按下的手指一定抬起”的保证不变。

```swift
extension GesturePlanner {
    /// How long each touch of a double tap keeps the finger down, and the pause between them.
    package static let doubleTapHoldDuration = Duration.milliseconds(50)
    package static let doubleTapGap = Duration.milliseconds(100)

    /// Two short touches at one point: down at 0, up at 50 ms, down at 150 ms, up at 200 ms.
    package static func doubleTap(at point: NormalizedPoint) -> [TimedTouch]

    /// Touches down at `origin`, stays for `holdDuration`, moves to `destination` over `duration` reporting
    /// once per `frameInterval`, and lifts there.
    package static func pressThenDrag(
        from origin: NormalizedPoint,
        to destination: NormalizedPoint,
        holdDuration: Duration,
        duration: Duration,
        frameInterval: Duration
    ) -> [TimedTouch]

    /// Touches down at the first keyframe, moves in a straight line to each next keyframe over the earlier
    /// keyframe's duration, stays at the last keyframe for its duration and lifts.
    package static func keyframes(_ keyframes: [PlannedKeyframe], frameInterval: Duration) -> [TimedTouch]
}

/// A keyframe after its locations became normalized points.
package struct PlannedKeyframe: Hashable, Sendable {
    package var contacts: TouchContacts
    package var duration: Duration
}
```

- 双击的时间照抄 Xcode（按住 50 ms、间隔 100 ms），不复用单击的 80 ms：两次按下相隔 150 ms，落在系统双击识别的时间窗内。
- 拖动在按住期间不报告移动；按住结束时先在起点报告一次 `.move`（Xcode 也这样做，让长按识别器先判定为按住），再逐帧移到终点。
- 关键帧：时长为零的段直接跳到下一帧，不插中间帧；最后一帧时长为零时立刻抬起。

```swift
/// Where the fingers are at one moment of a `touch(through:)` gesture, and how long until the next moment.
public struct TouchKeyframe: Hashable, Sendable {
    /// One location per finger: one for one finger, two for two.
    public var locations: [ScreenLocation]
    /// For every keyframe but the last, how long the fingers take to move on to the next keyframe; for the
    /// last, how long they stay before lifting.
    public var duration: Duration

    public init(_ locations: ScreenLocation..., duration: Duration)
    public init(locations: [ScreenLocation], duration: Duration)
}

extension InputSession {
    /// Touches `location` twice in quick succession, as a double tap.
    public func doubleTap(at location: ScreenLocation) async throws

    /// Touches `start`, holds for `holdDuration`, then drags to `end` over `duration` without lifting, as
    /// for reordering a list or dragging an item.
    public func press(
        at start: ScreenLocation,
        forDuration holdDuration: Duration = .milliseconds(500),
        thenDragTo end: ScreenLocation,
        duration: Duration = .seconds(1)
    ) async throws

    /// Moves one or two fingers through `keyframes` in straight lines, then lifts them.
    ///
    /// Every keyframe must place the same number of fingers, one or two. Throws `.locationOutOfBounds` when
    /// any location is off the screen.
    public func touch(through keyframes: [TouchKeyframe]) async throws
}
```

- 命名照 XCTest 的先例：`XCUIElement.doubleTap()`、`XCUICoordinate.press(forDuration:thenDragTo:)`，与本库已有的 `press(at:forDuration:)` 组成一组重载。
- `touch(through:)` 的关键帧为空、手指数不是 1 或 2、各帧手指数不同、时长为负，都是调用方的编程错误，用 `precondition`，与现有手势对时长的检查一致；命令行在建会话之前先校验，报退出码 64。

命令行：

```text
device-input double-tap <x> <y> [--space <space>]
device-input drag <x1> <y1> <x2> <y2> [--hold <seconds>] [--duration <seconds>] [--space <space>]
device-input touch <keyframe> <seconds> [<keyframe> <seconds> ...] [--space <space>]
```

- `drag` 默认 `--hold 0.5`、`--duration 1`，与 Xcode 相同。
- `touch` 的参数是关键帧与时长交替：关键帧写成 `x,y`（一指）或 `x,y+x,y`（两指），中间不留空格，在 shell 和脚本里都不用加引号；每个关键帧后面必须跟一个时长（秒，可以为 0）。解析出错时说明是第几个参数、期望什么，例如 `argument 3: expected a keyframe like 300,900 or 300,900+528,900`。

### 截图

```swift
/// A screenshot of the device's primary screen, as a PNG in full resolution.
public struct Screenshot: Sendable {
    public var pngRepresentation: Data
    public var pixelWidth: Int
    public var pixelHeight: Int
}

extension InputSession {
    /// Captures the device's primary screen. Its pixels are the coordinates `ScreenLocation.pixels` uses
    /// while the interface is in the native orientation.
    public func screenshot() async throws -> Screenshot
}
```

- `DevicectlClient.captureScreenshot(ofDevice:to:)` 让 `devicectl` 写到一个临时文件，解码 JSON 的 `width`、`height`；`InputSession` 读出数据后删掉临时文件。名字照 XCTest 的 `XCUIScreen.screenshot()` 与 `XCUIScreenshot.pngRepresentation`。
- 命令行 `screenshot <path>` 的路径必填：agent 自己给路径，就不用再从输出里解析。父目录不存在时报退出码 64；文件已存在就覆盖。输出 `Saved the screenshot (828 × 1792 pixels) to /tmp/screen.png on JH's Test iPhone.`。

### App 控制

```swift
extension InputSession {
    /// Installs a built app bundle (a `.app` directory for this device) and returns its bundle identifier.
    @discardableResult
    public func installApplication(at applicationURL: URL) async throws -> String

    /// Launches an installed app in the foreground and returns its process identifier.
    ///
    /// - Parameter terminatingExisting: Ends a running instance first, so the app starts fresh.
    @discardableResult
    public func launchApplication(
        bundleIdentifier: String,
        arguments: [String] = [],
        environment: [String: String] = [:],
        terminatingExisting: Bool = false
    ) async throws -> Int32

    /// Ends the running instance of an app. Returns `false` when it was not running.
    @discardableResult
    public func terminateApplication(bundleIdentifier: String) async throws -> Bool
}
```

- `install` 先由 `ApplicationBundle.bundleIdentifier(ofApplicationAt:)` 检查路径是以 `.app` 结尾的目录、读出 `Info.plist` 里的 `CFBundleIdentifier`（不是 App 包就报 `applicationNotFound`，命令行在连接之前报退出码 64），再调 `devicectl device install app`，返回读到的 bundle ID。不读 `devicectl` 的安装结果：它的字段没有核实过，`Info.plist` 才是 bundle ID 的权威来源。
- `launch` 对应 `devicectl device process launch`：`environment` 按键排序编成 JSON 交给 `--environment-variables`，`arguments` 放在 `--` 之后，`terminatingExisting` 对应 `--terminate-existing`，前台启动是默认行为。返回 `result.process.processIdentifier`。启动失败时才查一次 `info apps --bundle-id`：没装就报 `applicationNotFound`，装了就原样抛出 `devicectl` 的错误，成功路径不多花时间。
- `devicectl` 自己的输出选项（`--quiet --json-output <file>`）由 `DevicectlClient.arguments(_:writingJSONTo:)` 插在第一个 `--` 之前；原先一律追加在末尾，会被当成 App 的启动参数。
- `terminate` 分三步：
  1. 用 `info apps --include-all-apps --bundle-id <id>` 取 App 的 `url`；没有这个 App 时报 `applicationNotFound`。
  2. 在 `info processes` 里找 `executable` 以该 `url` 开头的进程（比较前两边都去掉 `/private`、补上结尾的 `/`，所以 `MyApp.app/` 不会匹配到 `MyApp.application/`；App 扩展的进程也在包内，一并结束）；没有就返回 `false`，命令行输出“was not running”，退出码 0，所以连续执行两次也不报错。
  3. 对每个匹配的 pid 调 `process terminate --pid <pid>`。默认发 SIGTERM，不提供 `--kill`。
- 命令行：

  ```text
  device-input install <path>
  device-input launch <bundle-id> [--terminate-existing] [--environment KEY=VALUE ...] [-- <argument> ...]
  device-input terminate <bundle-id>
  ```

  `--environment` 可以重复，等号左边不能为空，否则退出码 64。

### 方向

```swift
/// A physical orientation of the device, named as UIKit's `UIDeviceOrientation` names them.
public enum DeviceOrientation: String, Hashable, Sendable, CaseIterable {
    case portrait
    case portraitUpsideDown
    case landscapeLeft
    case landscapeRight
    case faceUp
    case faceDown
}

extension InputSession {
    /// The device's orientation: the one it was last set to, or else how it is physically held.
    public var orientation: DeviceOrientation { get async throws }

    /// Makes the device report `orientation`, so apps that follow the device rotate their interface.
    public func setOrientation(_ orientation: DeviceOrientation) async throws
}
```

- 读、写都走 `devicectl device orientation get/set`，各约 0.3 秒，不加载 XCTest、不发输入。原始值就是 `devicectl` 的方向名；`devicectl` 报告了别的名字（比如将来的 `unknown`）时抛 `devicectlFailed`。
- 设置后设备一直报告这个方向，直到再次设置；实测平放的手机设成 `landscapeLeft` 后读到的也是 `landscapeLeft`。所以 skill 要求用完设回 `portrait`。
- 坐标不随方向变：`ScreenLocation` 仍按原生竖屏解释。
- 命令行 `orientation [portrait|portrait-upside-down|landscape-left|landscape-right|face-up|face-down]`：不带参数时读，输出 `The orientation is face up`；带参数时设置，输出 `Set the orientation to landscape left`。取值用连字符，和 `long-press` 一致；`OrientationName` 负责与 `DeviceOrientation` 互相转换。

### 脚本里的新步骤

`ScriptStepParser.subcommands` 加入 `double-tap`、`drag`、`touch`、`screenshot`、`install`、`launch`、`terminate`、`orientation`。“未知步骤”的提示随 `stepNames` 自动更新。这些命令都遵循 `InputStep`，在 `run` 的同一个会话上执行；参数里的路径、关键帧、环境变量、方向名都在解析阶段校验，脚本有错时不连设备。

### 新的错误码

| 错误码 | 什么时候 |
|---|---|
| `applicationNotFound` | `install` 的路径不是 App 包；`launch` 失败且设备上没有这个 bundle ID；`terminate` 的 bundle ID 没有装 |

skill 的错误码表给出处理办法。

### 读界面：为什么这次不做

原方案（第 5 步）是照 Xcode 27 的设备交互：在进程里 `dlopen` 所选 Xcode 的 `SharedFrameworks/XCTest.framework`，调 `XCUIEnableRemoteAutomationNoTests`、`+[XCUIRemoteDeviceManager setPrefersDDIServices:]`、`-uncachedDeviceWithCoreDeviceIdentifier:name:platform:error:`、`-[XCUIDevice enableAutomationMode:]`，再对每个前台 App 调 `snapshotForDeviceInteractionOrError:`，移植 Xcode 的窗口裁剪与点击点算法，输出 `ui` 文本与 JSON。第 4 步的探针在第三步就失败了：CoreDevice 替本进程建立 `com.apple.dt.testmanagerd.remote.automation` 的 socket 时被 `remoted` 以权限不足拒绝（证据见“探针结果”）。这道检查不是本库能合法满足的，所以第 5 步整体移进后续工作；原设计的细节（调用签名、快照属性名、裁剪规则）保留在“前期调研”里，供后续提案参考。

## 替代方案考量

- **经 XCTest 远程自动化读界面（原方案）**：做了探针，被 `remoted` 的权限检查挡住，见“探针结果”。
- **直接实现 testmanagerd 的 DTX 协议**：要自己实现 DTX 消息格式、NSKeyedArchiver 编解码与快照参数，工作量大很多；而且拒绝发生在建 socket 这一步，自己讲协议多半也过不了同一道检查（推测）。
- **无障碍审计守护进程（sim-use 的做法）**：只对开发签名的前台 App 有效，不带坐标，满足不了“读完就能点”。
- **装一个 UI 测试 runner App 读界面（类似 Appium 的 WebDriverAgent）**：由 `xcodebuild` 启动设备上的测试 App，再从它取界面。技术路线完全不同，工作量大，留给后续提案。
- **转方向走 XCTest 的 `setOrientation:`**：同样过不了 `remoted`；真机的开发者磁盘映像自带方向能力，`devicectl` 已经够用。
- **触摸也改走 XCTest 的事件合成**：能三指以上，但所有输入都依赖 Xcode 的私有接口和更重的连接，而且同样过不了 `remoted`。
- **截图在进程内调 CoreDevice**：能省掉起子进程的时间，但违背“私有 API 只用于发输入”的既定分工（实现说明“背景与目标”）；0.84 秒可以接受，常驻进程提案会解决每条命令的固定开销。
- **截图、方向、App 控制放到 `InputSession` 以外的新类型**：名字更贴切，但脚本里的每一步都在同一个 `InputSession` 上执行，拆出去 `run` 要同时管几个会话；改名 `InputSession` 又是破坏性变更。保留原名，文档里说明“会话”指与一台设备的连接。
- **只发截图类命令时不连远程 HID**：能让 `screenshot` 从约 1.8 秒降到约 1 秒，但会改变 `InputSession.init` 报 `deviceNotConnected` 的时机，留给常驻进程提案一起考虑。
- **`screenshot` 的路径可选、默认写临时文件**：agent 还得从输出里解析路径，不如让它自己给路径。
- **`install` 从 `devicectl` 的结果里取 bundle ID**：字段没有核实过；`Info.plist` 是权威来源，还能在连接之前就判断路径对不对。

## 影响

### 源码兼容性（source compatibility）

纯新增：`InputSession` 的新方法、新的公开类型 `TouchKeyframe`、`Screenshot`、`DeviceOrientation`，以及 `DeviceInputError.Code.applicationNotFound`。`Code` 的文档已经说明会新增种类、不要穷举匹配。现有调用点都不用改。

### ABI 兼容性（条件项）

不适用 —— 本库以 SPM 源码分发，使用方每次重新编译。

### 下游影响

- 本仓库：`DeviceInputCommand` 加子命令；插件 skill 的循环改用 `device-input screenshot`，读界面仍指向 sim-use。
- 下游仓库：目前没有已知依赖 `DeviceInput` 的仓库。用插件的 agent 装到 0.3.0 后改用 `device-input screenshot`。
- 运行环境：新命令都经 `devicectl`，要求与原来相同（Xcode 27 的 CoreDevice）。转方向依赖设备的开发者磁盘映像提供方向能力，iOS 27.2.1 的 iPhone 11 上已验证。

### 文档与示例

README 的命令列表与示例；使用指南新增四节；实现说明补新的 `devicectl` 命令、输出选项顺序与读界面探针的结论；术语表新增 keyframe；skill 的命令、循环、注意事项与错误码表。

## API 演进与废弃策略

- 没有被替代的旧 API。
- 命令行 0.2.0 → 0.3.0，库同为 minor 版本升级，不需要 major 跃迁。
- `DeviceInputError.Code` 是开放的结构体，以后新增取值不算破坏性变更。

## 落地步骤

1. **双击、拖动、关键帧触摸**（已完成） —— 改动地图里第 1 步的各行（含插件版本 0.3.0）
   - 行为：`doubleTapSendsTwoShortTouchesAtOnePoint`
   - 行为：`pressThenDragHoldsReportsTheStartThenMovesAndLifts`
   - 行为：`keyframesMoveInStraightLinesAndHoldTheLastFrame`
   - 行为：`zeroDurationKeyframeJumpsWithoutIntermediateFrames`
   - 行为：`touchLiftsEveryFingerWhenSendingFails`
   - 行为：`touchArgumentsAlternateKeyframesAndDurations`
   - 行为：`touchRejectsMixedFingerCountsBeforeConnecting`
   - 行为：`newGesturesRunAsScriptSteps`
2. **截图**（已完成） —— 第 2 步的各行
   - 行为：`screenshotWritesThePNGDevicectlCaptured`
   - 行为：`screenshotReportsPixelSizeFromDevicectl`
   - 行为：`screenshotCommandRequiresAPathWhoseDirectoryExists`
   - 行为：`screenshotRunsAsAScriptStep`
   - 行为（真机只读测试）：`onDeviceScreenshotMatchesTheScreenSize`
3. **安装、启动、结束 App**（已完成；`launch` 与 `terminate` 已在真机上验证，`install` 没有可装的 App 未验证） —— 第 3 步的各行
   - 行为：`installRejectsAPathThatIsNotAnAppBundle`
   - 行为：`installReturnsTheBundleIdentifierFromTheInfoPropertyList`
   - 行为：`launchPassesArgumentsAfterTheTerminatorAndEnvironmentAsJSON`
   - 行为：`launchReturnsTheProcessIdentifier`
   - 行为：`terminateFindsTheProcessByTheAppBundleURL`
   - 行为：`terminateReportsNotRunningWithoutFailing`
   - 行为：`terminateUnknownBundleIdentifierThrowsApplicationNotFound`
   - 行为：`outputOptionsGoBeforeTheArgumentTerminator`
4. **探针：独立进程能否经 XCTest 远程自动化读界面**（已完成：不能，见“探针结果”） —— 改动地图里的探针一行
5. **读界面 `ui`**（不做，移进后续工作，用户决定）
6. **方向**（已完成，改走 `devicectl`） —— 第 6 步的各行
   - 行为：`orientationReadsDevicectl`
   - 行为：`setOrientationPassesTheDevicectlName`
   - 行为：`unknownOrientationIsADevicectlFailure`
   - 行为：`orientationCommandAcceptsHyphenatedNames`
   - 行为：`orientationRunsAsAScriptStep`
   - 行为（真机只读测试）：`onDeviceOrientationReadsAValue`
   - 真机上设横屏再改回竖屏，读回的值与设置的一致（用户同意后做过）
7. **收尾**
   - 根命令概述、实现说明与术语表；按改后的提案重新生成网页版。
   - 真机验证（已完成，用户同意后在地图 App 里做）：`launch`、`double-tap`、两指 `touch`、`drag`、`terminate`，见“真机输入验证”。

### 后续工作

- **读界面**：两条可能的路，各需一份新提案。一是在设备上装一个 UI 测试 runner App，由 `xcodebuild test-without-building` 启动，从它读界面（类似 Appium 的 WebDriverAgent）；二是验证无障碍审计通道对非 Xcode 进程开放到什么程度（只对开发签名的前台 App 有效、不带坐标）。
- **横屏坐标换算**：有了 `orientation`，可以找一个会转横屏的 App，在真机上核实横屏截图怎么出图、截图坐标与远程 HID 坐标的关系（0001 的后续项）。
- 真机上的 `install`、对已在运行的 App 再 `launch` 的表现，以及默认 0.5 秒按住的 `drag` 在可重排列表里的效果。

**收尾时要判断的两件事**：使用指南与实现说明的相应小节已登记在头部“配套文档”；新术语 keyframe 已进 `Documentations/Glossary.md`，探针相关的名词（testmanagerd、remoted）只出现在提案与实现说明里，不进术语表。

## 决策日志

| 日期 | 变更 | 说明 |
|------|------|------|
| 2026-11-26 | Created as Draft | 起因：让 `device-input` 不靠 sim-use、也不开 Xcode，就能走完“截图 → 读界面 → 操作 → 再截图”的循环，并补上 Xcode 27 设备交互有而本库缺的手势和 App 控制 |
| 2026-11-26 | 读界面加载 Xcode 自带的 XCTest（用户决定） | 和 Xcode 走同一条路，代码量小；直接实现 testmanagerd 的 DTX 协议工作量大很多。代价是读界面和转方向要求 Xcode 27，私有接口会随版本变化 |
| 2026-11-26 | 全部放进一份提案，读界面和转方向排在最后（用户决定） | 低风险的手势、截图、App 控制先落地；读界面前有探针把关，不通就把读界面和转方向移进后续项 |
| 2026-11-26 | App 安装、启动、结束一起做（用户决定） | 验证自己的 App 时不用再开 Xcode |
| 2026-11-26 | 触摸仍走远程 HID | 已验证、延迟低、不依赖 Xcode 的私有 Objective-C 接口；XCTest 只负责读界面和转方向 |
| 2026-11-26 | 叠在 `feature/run-script` 上 | 新命令都是 `InputStep` 与脚本步骤，依赖还没落地的 `run` 提案 |
| 2026-11-26 | `screenshot` 的路径必填，`ui` 在脚本里必须带 `--output` | agent 自己给路径，就不必从输出里解析；脚本每步只输出一行 |
| 2026-11-26 | 用户批准，开始实现 | 状态改为 Accepted |
| 2026-11-26 | 提案随功能分支提交，不先落到 `main` | 本地 `main` 上还有 `run` 提案没推送的提交，不能单独推送这份草案；放在功能分支上推送，另一台机器同样拿得到 |
| 2026-11-26 | 第 1 步完成；`drag --hold` 必须为正数 | 按住时长为零的拖动就是 `swipe`，与其他时长参数一样要求为正；`touch` 的参数解析放在 `TouchKeyframeArgument` 这个只有静态方法的枚举里。全部 107 个测试通过，插件两项校验通过 |
| 2026-11-26 | 第 2 步完成 | 输出改成 `Saved the screenshot (828 × 1792 pixels) to <path>`，免得冠词随数字读音变化；skill 的循环改用 `device-input screenshot`，读界面仍指向 sim-use，到第 5 步再换。114 个单元测试通过；真机只读测试在 iPhone 11 上通过，截图尺寸等于屏幕尺寸 |
| 2026-11-26 | 第 3 步完成；`install` 的 bundle ID 读自 `.app` 的 `Info.plist` | `devicectl install app` 返回的 JSON 字段没有核实过，`Info.plist` 是 bundle ID 的权威来源，还能在连接设备之前就判断路径是不是 App 包。`launch` 失败时才查一次 App 列表，用来区分没装（`applicationNotFound`）和别的失败，成功路径不多花时间。`devicectl` 自己的输出选项改为插在 `--` 之前，否则会被当成 App 的启动参数。129 个测试通过；真机上的安装与启动核对要改变设备状态，留到第 7 步征得同意后做 |
| 2026-11-26 | 第 4 步完成：XCTest 远程自动化对独立进程不可用 | `remoted` 以权限不足拒绝为非 Xcode 进程建立 `com.apple.dt.testmanagerd.remote.automation` 的连接（详见“探针结果”）。按提案，读界面（第 5 步）不能照原方案做；同时发现真机的开发者磁盘映像直接提供方向控制能力，转方向可能改走 `devicectl`。下一步怎么走待用户决定 |
| 2026-11-26 | 读界面移进后续工作（用户决定） | XCTest 远程自动化不对第三方进程开放；另走测试 runner App 或无障碍审计都是不同的技术路线，各自另写提案 |
| 2026-11-26 | 转方向改走 `devicectl`，真机验证通过（用户同意后实测） | 设 `landscapeLeft` 0.29 秒，读回 `landscapeLeft`，改回 `portrait` 后读回 `portrait`；桌面不转横屏，所以截图与显示仍是竖屏。不再需要 XCTest，错误码 `automationUnavailable`、`automationFailed` 不加 |
| 2026-11-26 | 第 6 步完成；标题改为“补齐截图、转方向、更多手势与 App 控制” | 读界面没有做，原标题“自成闭环”言过其实；文件名 slug 不变。136 个单元测试通过，真机只读测试 4 个通过 |
| 2026-11-26 | 实现完成，待用户看过后收尾 | 第 1、2、3、6 步交付，第 5 步移进后续工作；文档判断：使用指南新增四节、实现说明补新的决策与探针结论、术语表新增 keyframe，已登记在头部“配套文档”。要发输入的真机验证（双击、拖动、两指关键帧，装、启动、结束 App）另行征得用户同意 |
| 2026-11-26 | 真机输入验证通过（用户同意后做） | 地图 App 里 `launch`、`double-tap`、两指 `touch`、`drag`、`terminate` 都按预期生效，`launch` 的 pid 字段与假设一致；`drag` 用 0.2 秒按住以免落下标记点。`install` 没有可装的 App，留作后续 |
| 2026-11-26 | Implemented，编号 0004 | 实现合进 `main`，在 0003 之后落地。核心能力里读界面没有实现，已在摘要与非目标里写明并移进后续工作；交付的四块都有单元测试，并在真机上验证过。文档判断：使用指南四节、实现说明（输出选项顺序、`Info.plist` 取 bundle ID、按安装位置找进程、读界面探针结论、方向走 `devicectl`）、术语表 keyframe 已随实现提交并登记在头部；收尾时没有新术语。后续项：读界面（测试 runner App 或无障碍审计，各写提案）、横屏坐标换算、真机上的 `install`、默认按住时长的 `drag` 在可重排列表里的效果 |
