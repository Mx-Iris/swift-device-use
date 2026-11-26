# Draft - device-input 自成闭环：截图、读界面、转方向、更多手势与 App 控制

- **状态**: In Progress
- **作者**: JH
- **创建日期**: 2026-11-26
- **最后更新**: 2026-11-26
- **所属愿景**: 无
- **关联提案**: [0001 经 CoreDevice 远程 HID 控制真机输入的库与命令行](0001-physical-device-input.md)、[0002 随库发布的 agent 插件](0002-agent-plugin.md)、[`device-input run`：一次连接连续执行多步输入](draft-run-script.md)
- **实现分支 / PR**: `feature/self-contained-device-control`（从 `feature/run-script` 切出）
- **配套文档**: 待定 —— 落地时登记使用指南、实现说明与术语表的相应小节
- **网页版**: 同目录同名的 `.html`

## 摘要

让 `device-input` 不靠 sim-use、也不开 Xcode，就能走完“截图 → 读界面 → 操作 → 再截图”的整个循环，并补上 Xcode 27 设备交互有、本库还没有的操作。具体加五块：

1. **手势**：双击（`double-tap`）、按住后拖动（`drag`）、一到两根手指的关键帧触摸（`touch`），仍走远程 HID。
2. **截图**：`screenshot <path>`，经 `devicectl device capture screenshot`。
3. **App 控制**：`install`、`launch`（可带启动参数和环境变量）、`terminate`，都经 `devicectl`。
4. **读界面**：`ui` 列出前台 App 的界面元素和可直接交给 `tap` 的点击点。做法与 Xcode 相同：在进程里加载所选 Xcode 自带的 XCTest 框架，经设备上的 testmanagerd 拿 `XCUIElementSnapshot`。
5. **转方向**：`orientation` 读当前方向（经 `devicectl`），`orientation <value>` 设置模拟的设备方向（经 testmanagerd）。

所有新命令同时是 `device-input run` 的脚本步骤。库 `DeviceInput` 只做纯新增：`InputSession` 增加对应方法，另有 `TouchKeyframe`、`Screenshot`、`UserInterfaceSnapshot`、`DeviceOrientation` 等新类型和三个新错误码。读界面和转方向依赖未公开的 XCTest 接口，实现前先用一个探针在真机上验证设备端是否接受本进程；探针不通，这两块就移进后续项，前三块照常落地。命令行版本升到 0.3.0，插件版本升到 0.3.0。

## 动机

- **本库看不到屏幕**：skill 让 agent 配合 `sim-use ios-device screenshot` 或 `devicectl` 截图（`AgentPlugins/device-input/skills/device-input-cli/SKILL.md:46`），根命令的说明也指向 sim-use（`Sources/DeviceInputCommand/DeviceInputCommandLine.swift:12`）。用 `device-input` 的 agent 每轮都要切换两个工具，设备标识也要各写一遍。
- **读界面只有一个残缺的替代**：`sim-use ios-device ui` 经无障碍审计守护进程读界面，只对开发签名的前台 App 有效，而且不带坐标（`SKILL.md:57`；0001 提案“前期调研”），所以点哪里只能从截图估。SpringBoard、系统 App、第三方 App 都读不到。
- **缺 Xcode 设备交互有的手势**：`Sources/DeviceInputCommand/Commands/TouchCommands.swift` 只有 `tap`、`long-press`、`swipe`、`pinch`、`rotate`。
  - 列表重排、拖放要“按住不放再移动”。现在 `long-press` 抬起后 `swipe` 是另一次触摸，做不出来。
  - 双击只能写两条 `tap`：分成两条命令时，每条各要约 1 秒建连接；写进 `run` 时，两步之间隔着 barrier 和 100 ms 稳定时间，间隔由实现决定，调用方控制不了。
  - 任意的两指轨迹（比如两指同向滑动）没有命令能表达。
- **验证自己的 App 还得开 Xcode**：装 App、带参数重启、结束进程，现在要手写 `devicectl` 命令，还得自己从 `info processes` 里查 pid。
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
- **转方向另有出路**：同一次运行里 CoreDeviceService 列出的设备能力中有 `Device Orientation (com.apple.coredevice.feature.remote.devicecontrol.orientation)`，实现是 `…orientation.coredeviceaction.ddi`，状态 `available`。这与逆向时“只在模拟器插件里”的推测相反：这台真机的开发者磁盘映像就提供方向控制，`devicectl device orientation set` 很可能直接可用。还没有实际设置过（会改变设备状态）。
- **附带发现**：设备上的开发者磁盘映像来自 27.3 beta（Build Update 27C5020n，XCTest-25511），而选中的 Xcode 是 27.2（XCTest 25435）。与这次失败无关（失败发生在宿主侧的 `remoted`），记在这里供以后排查。

### 没有验证的（探针与真机验证要回答）

- 设备上的 testmanagerd 接不接受不是 Xcode 的客户端；`enableAutomationMode` 会不会在设备上弹确认框或要求输入密码。
- XCTest 在一个 Swift async 命令行里能不能工作：它要主线程和运行中的 run loop，而 `AsyncParsableCommand` 的主线程由 `dispatch_main` 驱动。
- 同一进程里远程 HID 连接和 XCTest 自动化会不会互相干扰（比如 0.5 秒能力等待那类丢事件的问题）。
- `devicectl orientation set` 在这台 iPhone 上能不能用；用 testmanagerd 设置后，`orientation get` 读到的是不是模拟方向。
- 横屏 App 下 `devicectl` 截图是按竖屏还是横屏出图。

## 提议方案

### 三条通道，各管一块

| 通道 | 负责 | 何时建立 |
|---|---|---|
| 远程 HID（已有） | 全部触摸、按键、键盘、粘贴里的 Command-V | 建会话时连接，能力按需取得 |
| `devicectl` 公开 JSON（已有） | 截图、读方向、App 安装/启动/结束、剪贴板、设备与屏幕信息 | 每次调用起一个子进程 |
| XCTest 远程自动化（新增） | 读界面、设置方向 | 会话里第一次读界面或设置方向时建立，之后复用 |

触摸不改走 XCTest：远程 HID 已经验证过，延迟低，也不依赖 Xcode 的私有 Objective-C 接口；读界面失败时，输入照样可用。

### 命令行

```sh
# See the screen
device-input screenshot /tmp/screen.png
device-input ui                        # foreground apps: elements and tap points, in screenshot pixels
device-input ui --json

# More gestures
device-input double-tap 414 896
device-input drag 700 600 700 1200 --hold 0.5 --duration 1
device-input touch 300,900+528,900 0.5 380,900+448,900 0.2   # two fingers pinching in

# Orientation
device-input orientation               # the current device orientation
device-input orientation landscape-left

# Apps
device-input install Build/Products/Debug-iphoneos/MyApp.app
device-input launch com.example.MyApp --terminate-existing --environment DEBUG_MODE=1 -- --reset-state
device-input terminate com.example.MyApp
```

脚本里同样能用，`screenshot` 照常写路径，`ui` 在脚本里必须带 `--output <path>`，保证每步只输出一行：

```text
launch com.example.MyApp --terminate-existing
wait 2
screenshot /tmp/before.png
ui --output /tmp/before.txt
drag 414 1500 414 400 --hold 0.6
screenshot /tmp/after.png
```

### 库

```swift
let session = try await InputSession(device: "JH's Test iPhone")

// Simplest: look at the screen.
let screenshot = try await session.screenshot()
try screenshot.pngRepresentation.write(to: URL(filePath: "/tmp/screen.png"))

// Common: find an element and tap it.
let interface = try await session.userInterface()
if let login = interface.elements.first(where: { $0.label == "Log In" }), let hitPoint = login.hitPoint {
    try await session.tap(at: hitPoint)
}

// Most involved: relaunch an app in landscape and reorder a list.
try await session.launchApplication(
    bundleIdentifier: "com.example.MyApp",
    arguments: ["--reset-state"],
    environment: ["DEBUG_MODE": "1"],
    terminatingExisting: true)
try await session.setOrientation(.landscapeLeft)
try await session.press(at: .pixels(x: 700, y: 600), forDuration: .milliseconds(600), thenDragTo: .pixels(x: 700, y: 1200))
try await session.touch(through: [
    TouchKeyframe(.pixels(x: 300, y: 900), .pixels(x: 528, y: 900), duration: .milliseconds(500)),
    TouchKeyframe(.pixels(x: 380, y: 900), .pixels(x: 448, y: 900), duration: .milliseconds(200)),
])
```

### 非目标

- 触摸改走 XCTest 的事件合成，或支持三根以上手指：远程 HID 最多两指，现有两指手势已覆盖缩放与旋转。
- 同一段 `touch` 里中途增减手指：每个关键帧的手指数必须相同。远程 HID 在“两指变一指”时的行为没有验证过，Xcode 的 `mt` 支持这种写法，本提案不支持。
- 编译 App：Xcode 的 InstallAndRun 会先构建，本库只安装已经构建好的 `.app`。
- 按标签点击、等元素出现（类似 `tap --label "Log In"`）：先由调用方读 `ui`、用点击点去点。按条件查找另写提案。
- Xcode 的 `activationBundleId`（多个 App 窗口重叠时先激活哪个 App）：本提案列出全部前台 App，激活用 `launch`。
- 读界面与转方向支持 Xcode 26：所需接口 27 才有，低于 27 时报 `automationUnavailable`。
- 按截图坐标点击时做横屏换算：只有 `ui` 的点击点会按界面方向换算成竖屏坐标。截图在横屏下怎么出图，只在真机验证里核实并写进文档，换算本身留作后续项。
- 模拟器、Wi‑Fi 连接的设备、录屏、打开 URL、后台常驻进程。

## 改动地图

| 文件 / 类型 | 动作 | 改什么 | 为什么 | 步骤 |
|---|---|---|---|---|
| `Sources/DeviceInput/Gestures/GesturePlanner.swift` · `GesturePlanner` | 修改 | 加 `doubleTap(at:)`、`pressThenDrag(from:to:holdDuration:duration:frameInterval:)`、`keyframes(_:frameInterval:)` | 新手势的触点表仍由纯函数排出，可单测 | 1 |
| `Sources/DeviceInput/Gestures/TouchKeyframe.swift` · `TouchKeyframe` | 新增 | 公开值类型：一到两个 `ScreenLocation` 加一段时长 | `touch(through:)` 的参数 | 1 |
| `Sources/DeviceInput/InputSession.swift` · `InputSession` | 修改 | 加 `doubleTap(at:)`、`press(at:forDuration:thenDragTo:duration:)`、`touch(through:)` | 库的公开入口 | 1 |
| `Sources/DeviceInputCommand/Commands/TouchCommands.swift` | 修改 | 加 `DoubleTapCommand`、`DragCommand`、`TouchCommand`，都遵循 `InputStep` | 命令行与脚本步骤 | 1 |
| `Sources/DeviceInputCommand/Options.swift` · `TouchKeyframeArgument` | 修改 | 解析 `x,y` 与 `x,y+x,y` 形式的关键帧 | `touch` 的参数格式 | 1 |
| `Sources/DeviceInputCommand/Script/InputScript.swift` · `ScriptStepParser` | 修改 | 子命令列表加入每一步的新命令 | 新命令都能写进脚本 | 1、2、3、5、6 |
| `Sources/DeviceInputCommand/DeviceInputCommandLine.swift` | 修改 | 注册新子命令；版本 0.3.0；说明里去掉 sim-use，改指 `screenshot` 与 `ui` | 根命令 | 1、2、3、5、6、7 |
| `Sources/DeviceInput/Screenshot.swift` · `Screenshot` | 新增 | 公开值类型：`pngRepresentation`、`pixelWidth`、`pixelHeight` | `screenshot()` 的返回值 | 2 |
| `Sources/DeviceInput/Devicectl/DevicectlClient.swift` | 修改 | 加 `captureScreenshot`、`installApplication`、`launchApplication`、`applications(withBundleIdentifier:)`、`runningProcesses`、`terminateProcess`、`deviceOrientation` | 都是 `devicectl` 的公开 JSON | 2、3、6 |
| `Sources/DeviceInput/Devicectl/DevicectlModels.swift` | 修改 | 对应的解码模型 | 同上 | 2、3、6 |
| `Sources/DeviceInput/InputSession.swift` · `InputSession` | 修改 | 加 `screenshot()`、`installApplication(at:)`、`launchApplication(bundleIdentifier:arguments:environment:terminatingExisting:)`、`terminateApplication(bundleIdentifier:)` | 库的公开入口 | 2、3 |
| `Sources/DeviceInputCommand/Commands/ScreenshotCommand.swift` | 新增 | `ScreenshotCommand`（`screenshot <path>`） | 命令行与脚本步骤 | 2 |
| `Sources/DeviceInputCommand/Commands/ApplicationCommands.swift` | 新增 | `InstallCommand`、`LaunchCommand`、`TerminateCommand` | 命令行与脚本步骤 | 3 |
| `Sources/DeviceInput/DeviceInputError.swift` · `DeviceInputError.Code` | 修改 | 加 `applicationNotFound`（3）、`automationUnavailable`、`automationFailed`（5） | 新的失败种类 | 3、5 |
| 探针（不进仓库，放 `/Volumes/DerivedData/Agents.noindex/claude/Probes/xctest-remote-automation/`） | 新增 | 加载 XCTest、建远程自动化、截一次界面、打印耗时与概要 | 实现读界面前先证明设备端接受本进程 | 4 |
| `Sources/DeviceInput/Automation/UserInterfaceAutomation.swift` · `UserInterfaceAutomation` | 新增 | package 协议：前台 App 快照、读写方向；外加原始快照类型 `RawElementSnapshot`、`RawApplicationSnapshot` | 替换点：测试用假实现，像 `InputTransport` | 5 |
| `Sources/DeviceInput/Automation/XCTestRemoteAutomation.swift` · `XCTestRemoteAutomation` | 新增 | 全包唯一碰 XCTest 的文件：找 Xcode、`dlopen`、检查接口、建会话、取快照、设方向，都在主线程 | 与 `CoreDeviceInputTransport` 对 CoreDevice 的隔离一样 | 5、6 |
| `Sources/DeviceInput/UserInterface/UserInterfaceSnapshot.swift` | 新增 | 公开类型 `UserInterfaceSnapshot`、`ApplicationSnapshot`、`UserInterfaceElement`、`UserInterfaceElement.ElementType` | `userInterface()` 的返回值 | 5 |
| `Sources/DeviceInput/UserInterface/SnapshotSummarizer.swift` · `SnapshotSummarizer` | 新增 | 纯计算：窗口裁剪、点击点、远程叶子、按界面方向换算成竖屏点 | 移植 Xcode 的算法，可单测 | 5、6 |
| `Sources/DeviceInput/InputSession.swift` · `InputSession` | 修改 | 加 `userInterface()`、`orientation`、`setOrientation(_:)`；`package init` 多收一个自动化工厂 | 库的公开入口，测试可注入 | 5、6 |
| `Sources/DeviceInput/DeviceOrientation.swift` · `DeviceOrientation` | 新增 | 公开枚举，六个方向 | 快照与 `orientation` 用 | 5、6 |
| `Sources/DeviceInputCommand/Commands/UserInterfaceCommand.swift` | 新增 | `UserInterfaceCommand`（`ui [--output <path>] [--space] [--json]`），文本与 JSON 两种输出 | 命令行与脚本步骤 | 5 |
| `Sources/DeviceInputCommand/CommandOutput.swift` | 修改 | `ui --json` 的载荷 `UserInterfaceResult` | 结构化输出 | 5 |
| `Sources/DeviceInputCommand/Commands/OrientationCommand.swift` | 新增 | `OrientationCommand`（`orientation [<value>]`） | 命令行与脚本步骤 | 6 |
| `Tests/TestingSupport/Fakes/RecordingUserInterfaceAutomation.swift` | 新增 | 返回预置快照、记录方向设置的假实现 | 测试 `InputSession` 与命令行不连设备 | 5、6 |
| `Tests/TestingSupport/Fixtures/` | 修改 | `devicectl` 截图、App、进程、安装、启动、方向的样本 JSON；一份按真机快照整理的原始快照样本 | 解码与整理按真实数据测 | 2、3、5、6 |
| `Tests/DeviceInputTests/InputSessionGestureTests.swift` | 新增 | 双击、拖动、关键帧的事件与时间 | 第 1 步行为 | 1 |
| `Tests/DeviceInputTests/DevicectlClientTests.swift` | 修改 | 新命令的参数与解码 | 第 2、3、6 步行为 | 2、3、6 |
| `Tests/DeviceInputTests/InputSessionApplicationTests.swift` | 新增 | 安装、启动、结束（含找 pid、没在运行） | 第 3 步行为 | 3 |
| `Tests/DeviceInputTests/SnapshotSummarizerTests.swift` | 新增 | 裁剪、点击点、省略规则、四种界面方向的换算 | 第 5、6 步行为 | 5、6 |
| `Tests/DeviceInputCommandTests/` 各文件 | 修改 / 新增 | 新命令的解析、校验、输出，脚本里的新步骤，`ui` 的文本与 JSON | 命令行行为 | 1、2、3、5、6 |
| `Tests/DeviceInputTests/OnDeviceTests.swift` | 修改 | 加只读的真机测试：截图尺寸等于屏幕尺寸、读方向 | 不发输入，可随时跑 | 2、6 |
| `Documentations/Guides/CommandLineUsage.md` | 修改 | 每步一节：新手势、截图、App 控制、读界面、方向；点击点的坐标约定；读界面的前提与主线程要求 | 调用方契约 | 1、2、3、5、6 |
| `Documentations/Internal/CoreDeviceBinding.md` | 修改 | 新增“XCTest 远程自动化”一节：怎么加载、为什么用 Objective-C 运行时、调用顺序、版本检查、真机实测 | 维护者会踩的决策 | 5、6、7 |
| `Documentations/Glossary.md` | 修改 | 加 testmanagerd、远程自动化、界面快照、点击点、触摸关键帧 | 新术语 | 1、5、7 |
| `README.md` | 修改 | 命令列表与示例 | 对外文档 | 1、2、3、5、6 |
| `AgentPlugins/device-input/skills/device-input-cli/SKILL.md`、`references/troubleshooting.md` | 修改 | 每步同批更新；第 7 步把“截图 → 操作 → 再截图”的循环改成只用 `device-input`，去掉对 sim-use 的依赖 | skill 与命令行同批更新是项目规则 | 1、2、3、5、6、7 |
| `AgentPlugins/device-input/.claude-plugin/plugin.json`、`.codex-plugin/plugin.json` | 修改 | 版本 0.2.0 → 0.3.0（第 1 步改一次，之后不再改） | skill 有改动就要升版本 | 1 |
| `Documentations/Evolutions/README.md`、`Documentations/README.md` | 修改 | 登记本提案 | 文档索引 | 建档 |

## 架构图

改了什么：

```text
DeviceInputCommand/
├── Commands/
│   ├── TouchCommands.swift        ~ + DoubleTapCommand, DragCommand, TouchCommand
│   ├── ScreenshotCommand.swift    + screenshot <path>
│   ├── ApplicationCommands.swift  + install, launch, terminate
│   ├── UserInterfaceCommand.swift + ui
│   └── OrientationCommand.swift   + orientation
└── Script/InputScript.swift       ~ every new command is a script step

DeviceInput/
├── InputSession                   ~ + doubleTap, press(thenDragTo:), touch(through:)
│                                  ~ + screenshot, install/launch/terminateApplication
│                                  ~ + userInterface, orientation, setOrientation
├── Gestures/GesturePlanner        ~ + doubleTap, pressThenDrag, keyframes
├── Devicectl/DevicectlClient      ~ + screenshot, apps, processes, install, launch, terminate, orientation
├── Transport/ (remote HID)          unchanged
├── Automation/                    + new channel
│   ├── UserInterfaceAutomation    + package protocol (test seam)
│   └── XCTestRemoteAutomation     + the only file that touches XCTest (dlopen + Objective-C runtime)
└── UserInterface/
    ├── UserInterfaceSnapshot      + public snapshot types
    └── SnapshotSummarizer         + clipping, hit points, orientation mapping (pure)
```

读界面的调用链：

```text
device-input ui
└── UserInterfaceCommand.run
    └── InputSession.userInterface()
        ├── automation ?? makeAutomation()                  (first use only)
        │   └── XCTestRemoteAutomation(coreDeviceIdentifier:)   @MainActor
        │       ├── dlopen <Xcode>/Contents/SharedFrameworks/XCTest.framework/XCTest
        │       ├── XCUIEnableRemoteAutomationNoTests
        │       ├── XCUIRemoteDeviceManager.setPrefersDDIServices(true)
        │       ├── uncachedDeviceWithCoreDeviceIdentifier:name:platform:error:
        │       │   └── testmanagerd (com.apple.dt.testmanagerd.remote.automation, DTX over CoreDevice)
        │       └── enableAutomationMode
        ├── automation.foregroundApplications()  -> [RawApplicationSnapshot]
        ├── automation.interfaceOrientation()
        └── SnapshotSummarizer.summarize(...)    -> UserInterfaceSnapshot (points, native portrait)
            └── UserInterfaceCommand prints in --space (pixels by default)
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

- `install` 先检查路径存在、是以 `.app` 结尾的目录，再调 `devicectl device install app`，从结果里取 bundle ID。返回 JSON 的确切字段在第 3 步用真实安装核对。
- `launch` 对应 `devicectl device process launch`：`environment` 编成 JSON 交给 `-e`，`arguments` 放在 `--` 之后，`terminatingExisting` 对应 `--terminate-existing`，前台启动是默认行为。返回结果里的 pid。
- `terminate` 分三步：
  1. 用 `info apps --include-all-apps --bundle-id <id>` 取 App 的 `url`；没有这个 App 时报 `applicationNotFound`。
  2. 在 `info processes` 里找 `executable` 以该 `url` 开头的进程；没有就返回 `false`，命令行输出“was not running”，退出码 0，所以连续执行两次也不报错。
  3. 对每个匹配的 pid 调 `process terminate --pid <pid>`。默认发 SIGTERM，不提供 `--kill`。
- 命令行：

  ```text
  device-input install <path>
  device-input launch <bundle-id> [--terminate-existing] [--environment KEY=VALUE ...] [-- <argument> ...]
  device-input terminate <bundle-id>
  ```

  `--environment` 可以重复，等号左边不能为空，否则退出码 64。

### XCTest 远程自动化

`XCTestRemoteAutomation` 是全包唯一碰 XCTest 的文件，和 `CoreDeviceInputTransport` 隔离 CoreDevice 的做法一样。它不像 CoreDevice 那样写桩框架：要用的全是 Objective-C 类和一个 C 函数，在运行时找到就能调。

```swift
/// Reads the UI hierarchy and sets the orientation through XCTest's remote automation, the channel Xcode's
/// device interaction uses. It talks to testmanagerd on the device over a CoreDevice service.
@MainActor
final class XCTestRemoteAutomation: UserInterfaceAutomation {
    init(coreDeviceIdentifier: UUID) throws
    func foregroundApplications() async throws -> [RawApplicationSnapshot]
    func deviceOrientation() async throws -> DeviceOrientation
    func interfaceOrientation() async throws -> DeviceOrientation
    func setDeviceOrientation(_ orientation: DeviceOrientation) async throws
}

package protocol UserInterfaceAutomation: Sendable {
    func foregroundApplications() async throws -> [RawApplicationSnapshot]
    func deviceOrientation() async throws -> DeviceOrientation
    func interfaceOrientation() async throws -> DeviceOrientation
    func setDeviceOrientation(_ orientation: DeviceOrientation) async throws
}

/// One element as XCTest reported it: frames in points of the app's interface orientation.
package struct RawElementSnapshot: Hashable, Sendable {
    package var elementTypeRawValue: Int
    package var identifier: String
    package var label: String
    package var title: String
    package var value: String?
    package var placeholderValue: String?
    package var isEnabled: Bool
    package var isSelected: Bool
    package var hasFocus: Bool
    package var frame: CGRect
    package var children: [RawElementSnapshot]
}

package struct RawApplicationSnapshot: Hashable, Sendable {
    package var bundleIdentifier: String
    package var processIdentifier: Int32
    package var root: RawElementSnapshot
}
```

**找 Xcode 并加载。** 有 `DEVELOPER_DIR` 就用它，否则取 `/usr/bin/xcode-select -p` 的输出，得到 `<Xcode>/Contents/Developer`，再拼出 `<Xcode>/Contents/SharedFrameworks/XCTest.framework/XCTest`，用 `dlopen(path, RTLD_NOW)` 原地加载：`XCTDaemonControl` 按相对自己的路径去找 `XCTDaemonControlMobileDevice`，不能拷走。加载后检查四件事，缺一件就报 `automationUnavailable`，说明要装 Xcode 27 或更新的版本，并写出找到的 Xcode 路径：

1. `dlsym` 能找到 `XCUIEnableRemoteAutomationNoTests`；
2. `NSClassFromString("XCUIRemoteDeviceManager")` 存在，并响应 `setPrefersDDIServices:`；
3. 它的实例响应 `uncachedDeviceWithCoreDeviceIdentifier:name:platform:error:`；
4. `XCUIElement` 的实例响应 `snapshotForDeviceInteractionOrError:`。

**怎么调。** 每个要用的选择器在同一个文件里声明成 `@objc` 协议，Objective-C 对象经 `unsafeBitCast` 转成这些协议的存在类型后调用；带 `NSError **` 的方法用 `@objc(selector:)` 标注、声明成 `throws`。C 函数用 `dlsym` 加 `@convention(c)` 的函数类型调用。确切的签名（返回 `BOOL` 还是 `void`、参数类型）第 4 步由探针核对，再写进这个文件。

**调用顺序**照 Xcode：

1. 每个进程只调一次 `XCUIEnableRemoteAutomationNoTests`；
2. `setPrefersDDIServices: YES`；
3. `uncachedDeviceWithCoreDeviceIdentifier:<UUID 字符串> name:nil platform:2 error:`；
4. `enableAutomationMode:`；
5. 取 `system`。

之后每次读界面：

1. `activeForegroundApplications`；
2. 对每个 App 检查 `hasAutomationSession`，失败时清一次缓存再试；
3. `snapshotForDeviceInteractionOrError:` 取快照（这个方法的参数和 Xcode 一样带 `PreTransformFrames`）；
4. 把 `XCUIElementSnapshot` 递归转成 `RawElementSnapshot`。

会话结束时（`InputSession` 析构）调 `XCUIDisableRemoteAutomationNoTests`。

**线程。** 整个类型是 `@MainActor`。`InputSession` 是另一个 actor，跨过去调用。XCTest 等待期间自己转主线程的 run loop。库的使用方要让主线程保持空闲（不能在主线程上同步阻塞等待会话），这条写进使用指南。命令行的 async 主函数满足这一点，第 4 步的探针要用同样的结构确认。

**会话里只建一次。** `InputSession` 在第一次 `userInterface()` 或 `setOrientation(_:)` 时建立自动化，缓存到会话结束。只发输入的命令不加载 XCTest，耗时不变。`package init` 多一个参数 `makeAutomation: @Sendable (UUID) async throws -> any UserInterfaceAutomation`，测试传入 `RecordingUserInterfaceAutomation`。

**错误。** 找不到 Xcode、版本太旧、设备端拒绝连接或 `enableAutomationMode` 失败，报 `automationUnavailable`，并附上 XCTest 给出的原因。之后某次取快照或设方向失败，报 `automationFailed`；App 没有自动化会话时，消息里写出 bundle ID。

### 界面快照的整理与坐标

```swift
/// The foreground apps' interface at one moment, as XCTest's accessibility snapshot describes it.
public struct UserInterfaceSnapshot: Hashable, Sendable {
    public var deviceOrientation: DeviceOrientation
    /// The interface orientation the apps are drawn in; one of the four upright orientations.
    public var interfaceOrientation: DeviceOrientation
    public var applications: [ApplicationSnapshot]
    /// Every element of every application, parents before their children.
    public var elements: [UserInterfaceElement] { get }
}

public struct ApplicationSnapshot: Hashable, Sendable {
    public var bundleIdentifier: String
    public var processIdentifier: Int32
    public var root: UserInterfaceElement
}

public struct UserInterfaceElement: Hashable, Sendable {
    /// The kind of element, named as in `XCUIElement.ElementType`, such as `Button` or `StaticText`.
    public struct ElementType: Hashable, Sendable, CustomStringConvertible {
        public let description: String
        public static let other: ElementType
        public static let application: ElementType
        public static let window: ElementType
        public static let button: ElementType
        // … one constant per XCUIElement.ElementType case
    }

    public var elementType: ElementType
    public var identifier: String
    public var label: String
    public var title: String
    public var value: String?
    public var placeholderValue: String?
    public var isEnabled: Bool
    public var isSelected: Bool
    public var hasFocus: Bool
    /// The element's frame in points, measured in the device's native portrait orientation.
    public var frame: CGRect
    /// Where a tap reaches the element: the middle of its part inside its window. `nil` for applications,
    /// for content another process draws, and for elements outside every window.
    public var hitPoint: ScreenLocation?
    /// The element shows content from another process whose elements the snapshot does not include;
    /// tap it by estimating from a screenshot.
    public var hasUnexpandedRemoteContent: Bool
    public var children: [UserInterfaceElement]
}

extension InputSession {
    /// Reads the interface of every app in the foreground.
    ///
    /// The first call in a session loads XCTest from the selected Xcode (27 or later) and starts remote
    /// automation on the device, which takes a moment; later calls reuse it.
    public func userInterface() async throws -> UserInterfaceSnapshot
}
```

`SnapshotSummarizer.summarize(_:interfaceOrientation:nativeScreenSizeInPoints:)` 是纯函数：

1. **裁剪与点击点**照 Xcode：从屏幕范围（界面方向下的点）出发，每个尺寸为正的 `Window` 把裁剪范围收窄为“窗口 ∩ 当前裁剪”；元素的点击点是“frame ∩ 裁剪”的中心。`Application` 元素、远程叶子（类型 `0x1000` 且没有子元素）、交集为空的元素没有点击点。
2. **省略**：完全落在裁剪范围外、子元素也全被省略的元素不出现在结果里。
3. **换算**：把 frame 的四个角和点击点按界面方向换算成原生竖屏的点（W、H 为竖屏宽高）。竖屏不变；倒置为 (W−x, H−y)；`landscapeRight` 为 (W−y, x)；`landscapeLeft` 为 (y, H−x)。frame 取换算后四个角的外接矩形；点击点存成 `.points(x:y:)`，可以直接交给 `tap(at:)`。
4. **类型名**：`elementTypeRawValue` 按 `XCUIElementTypes.h` 的取值表转成 `ElementType`；表里没有的值记作 `Unknown(<数值>)`。

`ElementType` 用字符串包装的开放结构体，和 `DeviceInputError.Code` 一样，将来 XCTest 加了新类型也不算破坏性变更。

### `ui` 的输出

```text
device-input ui [--space pixels|points|normalized] [--output <path>] [--json]
```

文本形式，坐标默认是截图像素，可以直接交给 `tap`：

```text
Device orientation: portrait
Interface orientation: portrait
Application com.apple.springboard, pid 37
  Application "SpringBoard"
    Window {{0, 0}, {828, 1792}}, hitPoint: {414, 896}
      Icon "Clock", identifier: "com.apple.mobiletimer" {{456, 760}, {106, 116}}, hitPoint: {509, 818}
      Icon "Maps" {{604, 760}, {106, 116}}, hitPoint: {657, 818}, disabled
      Other, remote content not expanded {{0, 1600}, {828, 192}}
```

- 每行依次是：类型；有就写的 label（加引号）、identifier、value、placeholder；frame；点击点；有就写的状态 `disabled`、`selected`、`focused`、`remote content not expanded`。子元素缩进两格。
- 像素与点坐标取到整数，`normalized` 保留三位小数。
- `--json` 输出 `{"ok":true,"data":{"device":…,"deviceOrientation":…,"interfaceOrientation":…,"space":"pixels","applications":[{"bundleIdentifier":…,"processIdentifier":…,"root":{…}}]}}`。元素字段与库里的同名，坐标是 `{"x":…,"y":…}` 和 `{"x":…,"y":…,"width":…,"height":…}`，单位由 `space` 决定。
- `--output <path>` 把同样的内容写进文件，标准输出只打印一行 `Saved the interface of 2 applications (148 elements) to <path> on <device>.`。在脚本里 `ui` 必须带 `--output`，否则这一行报 `ui inside a script needs --output <path>`。

### 方向

```swift
/// A physical orientation of the device, as UIKit's `UIDeviceOrientation` names them.
public enum DeviceOrientation: String, Hashable, Sendable, CaseIterable {
    case portrait
    case portraitUpsideDown
    case landscapeLeft
    case landscapeRight
    case faceUp
    case faceDown
}

extension InputSession {
    /// The device's current physical orientation.
    public var orientation: DeviceOrientation { get async throws }

    /// Makes the device report `orientation`, the way UI tests simulate turning it.
    public func setOrientation(_ orientation: DeviceOrientation) async throws
}
```

- 读方向走 `devicectl device orientation get`（0.34 秒，不加载 XCTest）。如果第 6 步实测发现它读不到经 testmanagerd 设置的模拟方向，就改成在已有自动化连接时读 `XCUIDevice.orientation`，没有连接时仍用 `devicectl`，并把差异写进使用指南。
- 设置方向走 `XCTestRemoteAutomation.setDeviceOrientation`。第 4 步的探针一并确认 `devicectl orientation set` 在真机上是否可用：可用而且更快，就改用它；结论写进决策日志。
- 命令行 `orientation [portrait|portrait-upside-down|landscape-left|landscape-right|face-up|face-down]`：不带参数时读方向，带参数时设置方向。取值用连字符，和 `long-press` 一致；JSON 里用 camelCase，和 `devicectl` 一致。

### 脚本里的新步骤

`ScriptStepParser.subcommands` 加入 `double-tap`、`drag`、`touch`、`screenshot`、`install`、`launch`、`terminate`、`ui`、`orientation`。“未知步骤”的提示随 `stepNames` 自动更新。这些命令都遵循 `InputStep`，在 `run` 的同一个会话上执行，所以脚本里读过一次界面以后，后面的 `ui` 和 `orientation` 都复用同一个自动化连接。

### 新的错误码

| 错误码 | 什么时候 |
|---|---|
| `applicationNotFound` | `terminate` 的 bundle ID 没有装在设备上；`launch` 时 `devicectl` 报告找不到 App |
| `automationUnavailable` | 找不到 Xcode 或版本低于 27、所需接口缺失、设备端拒绝自动化连接 |
| `automationFailed` | 自动化已建立，某次取快照或设方向失败 |

skill 的 troubleshooting 按错误码给出处理办法。

### 第 4 步的探针

探针是一个不进仓库的 Swift 文件，用 `queued-build swiftc` 编在 `/Volumes/DerivedData/Agents.noindex/claude/Probes/xctest-remote-automation/`。它和命令行一样用 async 主函数：

1. 按上文的顺序加载 XCTest 并建立自动化；
2. 截一次前台 App 的界面；
3. 打印每一步的耗时、App 数、元素总数和前 40 行概要；
4. 调 `XCUIDisableRemoteAutomationNoTests` 后退出。

它不发任何输入。按项目规则，探针写完先给用户看，用户同意后才在真机上运行。转方向的检查（`devicectl orientation set` 和 XCTest 的 `setOrientation:`，最后都改回竖屏）会改变设备状态，另外单独征得用户同意。

探针要回答：

- 设备端是否接受；
- 有没有弹窗；
- 建立连接和截一次界面各要多久；
- SpringBoard 和第三方 App 能不能读；
- 同一进程先用远程 HID、后建自动化（以及反过来）会不会互相影响。最后一项只在用户另外同意发输入时才测，否则留给第 7 步的真机验证。

## 替代方案考量

- **直接实现 testmanagerd 的 DTX 协议**：不依赖 XCTest 框架，但要自己实现 DTX 消息格式、NSKeyedArchiver 编解码、能力协商，以及 XCTest 那套快照参数。工作量大很多，而且同样依赖未公开的协议。用户选了加载 XCTest。
- **无障碍审计守护进程（sim-use 的做法）**：只对开发签名的前台 App 有效，不带坐标，满足不了“读完就能点”。
- **触摸也改走 XCTest 的事件合成**：能支持三指以上，时间也和 Xcode 完全一致，但所有输入都会依赖 Xcode 的私有 Objective-C 接口和更重的连接，远程 HID 已有的验证也作废。只把读界面和转方向放在 XCTest 上，读界面坏了输入仍然可用。
- **为 XCTest 写桩框架（像 CoreDevice 那样）**：XCTest 的接口是 Objective-C，运行时按名字就能找到；写桩框架还得手写头文件和 `.tbd`，而且链接期依赖会让只发输入的命令也要加载 XCTest。
- **单独写一个 Objective-C target 当桥**：选择器调用更自然，但多一个 target 和一种语言。Swift 的 `@objc` 协议加 `unsafeBitCast` 已经够用，选择器集中在一个文件里。
- **截图在进程内调 CoreDevice**：能省掉起子进程的时间，但违背了“私有 API 只用于发输入”的既定分工（实现说明“背景与目标”）。0.84 秒可以接受，常驻进程提案会解决每条命令的固定开销。
- **截图、App 控制放到 `InputSession` 以外的新类型**：名字更贴切，但脚本里的每一步都在同一个 `InputSession` 上执行；拆出去，`run` 要同时管几个会话。改名 `InputSession` 又是破坏性变更，所以保留原名，在文档里说明“会话”指与一台设备的连接。
- **只发截图类命令时不连远程 HID**：能让 `screenshot` 从约 1.8 秒降到约 1 秒，但会改变 `InputSession.init` 报 `deviceNotConnected` 的时机，属于行为变化，留给常驻进程提案一起考虑。
- **`screenshot` 的路径可选、默认写临时文件**：agent 还得从输出里解析路径，不如让它自己给路径。

## 影响

### 源码兼容性（source compatibility）

纯新增：`InputSession` 的新方法、新的公开类型和 `DeviceInputError.Code` 的三个新常量。`Code` 的文档已经说明会新增种类、不要穷举匹配。现有调用点都不用改。

### ABI 兼容性（条件项）

不适用 —— 本库以 SPM 源码分发，使用方每次重新编译。

### 下游影响

- 本仓库：`DeviceInputCommand` 加子命令；插件 skill 改为只用 `device-input` 完成整个循环。
- 下游仓库：目前没有已知依赖 `DeviceInput` 的仓库。用插件的 agent 装到 0.3.0 后改用 `device-input screenshot` 与 `ui`，sim-use 仍可用于模拟器。
- 运行环境：读界面和转方向要求装有 Xcode 27 或更新的版本（以 `xcode-select` 或 `DEVELOPER_DIR` 选中的为准）；其他命令的要求不变。

### 文档与示例

README 的命令列表与示例；使用指南每个功能一节；实现说明新增“XCTest 远程自动化”；术语表新增五个词；skill 的循环、坐标说明与 troubleshooting。

## API 演进与废弃策略

- 没有被替代的旧 API。
- 命令行 0.2.0 → 0.3.0，库同为 minor 版本升级，不需要 major 跃迁。
- `UserInterfaceElement.ElementType` 和 `DeviceInputError.Code` 都是开放的结构体，以后新增取值不算破坏性变更。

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
3. **安装、启动、结束 App**（已完成，真机核对待用户同意） —— 第 3 步的各行
   - 行为：`installRejectsAPathThatIsNotAnAppBundle`
   - 行为：`installReturnsTheBundleIdentifierFromTheInfoPropertyList`
   - 行为：`launchPassesArgumentsAfterTheTerminatorAndEnvironmentAsJSON`
   - 行为：`launchReturnsTheProcessIdentifier`
   - 行为：`terminateFindsTheProcessByTheAppBundleURL`
   - 行为：`terminateReportsNotRunningWithoutFailing`
   - 行为：`terminateUnknownBundleIdentifierThrowsApplicationNotFound`
   - 真机核对 `install` 与 `launch` 的 JSON 字段（会在设备上装、启动 App，需用户另外同意）
4. **探针：独立进程能否经 XCTest 远程自动化读界面**（已完成：不能，见“探针结果”） —— 改动地图里的探针一行
   - 写好后先给用户看，用户同意后在真机上运行；转方向的检查另外征得同意。
   - 结论写进前期调研和决策日志。不通时把第 5、6 步移进后续项，直接做第 7 步。
5. **读界面 `ui`** —— 第 5 步的各行
   - 行为：`automationLoadingReportsUnavailableWithoutXcode27`
   - 行为：`summarizerClipsToWindowsAndCentersHitPoints`
   - 行为：`summarizerOmitsElementsOutsideEveryWindow`
   - 行为：`summarizerMarksRemoteLeavesWithoutHitPoints`
   - 行为：`userInterfaceStartsAutomationOnceAndReusesIt`
   - 行为：`inputOnlyCommandsNeverLoadXCTest`
   - 行为：`uiTextPrintsHitPointsInTheChosenSpace`
   - 行为：`uiJSONMatchesTheLibraryFields`
   - 行为：`uiInsideAScriptNeedsOutput`
6. **方向** —— 第 6 步的各行
   - 行为：`orientationReadsDevicectl`
   - 行为：`setOrientationGoesThroughAutomation`
   - 行为：`summarizerMapsEachInterfaceOrientationToNativePortrait`
   - 行为：`orientationCommandAcceptsHyphenatedNames`
   - 行为（真机只读测试）：`onDeviceOrientationReadsAValue`
7. **收尾：skill 去掉 sim-use、文档、真机验证**
   - 把 skill 的“截图 → 操作 → 再截图”循环改成只用 `device-input`。
   - 实现说明写“XCTest 远程自动化”一节，术语表补词。
   - 真机验证要发输入，先征得用户同意：
     - 双击放大地图、`drag` 在可重排的列表上移动一行、两指 `touch`；
     - 启动、结束自己的 App；
     - `ui` 读 SpringBoard 并按点击点点开一个 App；
     - 横屏下 `ui` 的点击点是否点得准，横屏截图怎么出图。

**收尾时要判断的两件事**：使用指南与实现说明按上表更新，并登记进头部“配套文档”；新术语（testmanagerd、远程自动化、界面快照、点击点、触摸关键帧）进 `Documentations/Glossary.md`。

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
