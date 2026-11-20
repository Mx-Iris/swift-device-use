# 0001 - 经 CoreDevice 远程 HID 控制真机输入的库与命令行

- **状态**: Implemented
- **作者**: JH
- **创建日期**: 2026-11-20
- **最后更新**: 2026-11-20
- **所属愿景**: 无
- **关联提案**: 无
- **实现分支 / PR**: `feature/physical-device-input`
- **配套文档**: [使用指南](../Guides/CommandLineUsage.md)、[实现说明](../Internal/CoreDeviceBinding.md)、[术语表](../Glossary.md)
- **网页版**: 同目录同名的 `.html`

## 摘要

新建 Swift Package `swift-device-input`：库 `DeviceInput` 加命令行 `device-input`，让 agent 和其他工具能给有线连接的 iPhone / iPad 真机发送触摸（点击、长按、滑动、双指）、键盘（按键、组合键、打字、粘贴）和硬件按键（Home、锁屏、音量等）。走的是 Xcode 27 的 Device Hub 用鼠标键盘操控真机时用的同一条通道：CoreDevice 私有框架里的远程 HID 能力（`com.apple.coredevice.feature.remote.hid.*`）。不需要任何权限，也不需要 Device Hub 开着。CoreDevice 不带 Swift 模块，库通过一个随仓库提交的桩 XCFramework（手写的 `.swiftinterface` 加 `tapi` 生成的 `.tbd` 符号桩）引用它，运行时按绝对路径加载本机 Xcode 安装的真实框架。截图、读界面树仍交给 sim-use，本库只管输入。

## 动机

agent 在模拟器上能用 sim-use 完整操作 App，到了真机就几乎只剩“看”：

- sim-use 0.16.x 对真机只有三件事：`ui`（经 accessibility audit daemon 读无障碍树，只对开发签名的前台 App 有效）、按 `#id` / label 激活元素的 `tap`、走 `devicectl` 的 `screenshot`。按坐标点击、滑动、长按、打字、硬件按键、崩溃检测全部直接报错（`sim-use button home --device <真机>` 实测返回 `button is not supported on physical iOS devices`）。上游的设计文档 `docs/ai/007-physical-ios-device-backend/000-design.md` 把坐标输入列为非目标，目前也没有相关的 issue。
- 在系统界面、第三方 App、Flutter / 游戏这类没有无障碍信息的界面上，真机目前没有任何可用的输入手段，只能人手去点。
- Xcode 27 的 Device Hub 已经能用鼠标键盘操控真机，说明系统本身提供了这条通道，只是没有命令行入口：`devicectl` 的帮助和它的命令实现库 `CoreDeviceCLISupport` 里都没有 HID 相关子命令。

2026-11-20 用一次性探针在 iOS 27.2.1 的 iPhone 11 上验证了这条通道可以由普通进程调用（见前期调研），用户随即决定单独建库。

## 前期调研

以下均为 2026-11-20 在公司那台 Mac Studio（macOS 27.2，Xcode 27.2 加 27.3 beta，CoreDevice 689.2）上查证。

### Device Hub 用的通道

- `DeviceHub.app`（`/Applications/Xcode.app/Contents/Applications/DeviceHub.app`）本体很薄，逻辑在 `Contents/SharedFrameworks/DeviceKit.framework`。DeviceKit 链接了 `CoreDevice.framework/Frameworks/UniversalHID.framework`、`CoreDeviceMediaStreamSupport`、`ScreenSharing`、`AVConference`，交互状态由 `DeviceKit.DeviceInteractionModel` 管理。
- CoreDevice（`/Library/Developer/PrivateFrameworks/CoreDevice.framework`，Swift 编写、开启 library evolution、只有 arm64e 切片、无 Swift 模块）里有完整的 HID 客户端：
  - 协议 `HIDDigitizer`、`HIDKeyboard`、`HIDButton`、`HIDScroll`、`HIDPointer`、`HIDVendorDefined`、`UniversalHIDService`。
  - 实现类 `IndigoHIDDigitizer`、`IndigoHIDButton`、`IndigoHIDScroll`、`IndigoHIDVendorDefined`（都继承 `HIDXPCService`，持有 `Mercury.XPCPeerConnection` 与 `_featureIdentifier`），以及 `UniversalHIDKeyboard`、`UniversalHIDPointer`、`UniversalHIDButton`。
  - 能力标记 `DigitizerHIDCapability`、`KeyboardHIDCapability`、`ButtonHIDCapability` 等，各自遵循 `DeviceCapability`，`ProtocolType` / `ImplType` 就是上面的协议。
- 连上后真机的能力清单（`devicectl list devices --json-output -` 的 `capabilities`）包含 `com.apple.coredevice.feature.remote.hid.digitizer` / `keyboard` / `button` / `scroll` / `vendordefined`、`remote.universalhid`、`remote.universalhidservice`、`viewdevicescreen`、`startmediastream`。设备断开时只缓存 5 项基本能力。
- `/usr/libexec/remotectl show coredevice-<n>` 显示设备经 CoreDevice 隧道暴露 `com.apple.coredevice.hid.indigo`、`com.apple.coredevice.hid.universalhid`、`com.apple.coredevice.hid.universalhidservice`、`com.apple.coredevice.displayservice`、`com.apple.coredevice.screencaptureservice`，四个 HID / 显示服务都是 `UsesRemoteXPC: true`、`ServiceVersion: 1`，没有声明额外的 `Entitlement` 属性。

### 权限

- `DeviceHub.app` 的签名权限为空。
- 真实的 `devicectl`（`CoreDevice.framework/Versions/A/Resources/bin/devicectl`；`xcrun devicectl` 只是一个 zsh 包装脚本）只带 `com.apple.private.CoreDevice.takeDeviceSysdiagnose`、`com.apple.private.sysdiagnose`、`com.apple.videoconference.allow-conferencing`。
- CoreDevice 与 `CoreDeviceService.xpc` 的字符串里只出现 `com.apple.private.CoreDevice.takeDeviceSysdiagnose` 一个私有权限名。
- 结论：调用 HID 能力不需要权限；探针（未签名的 arm64 可执行文件）实测通过。

### 与模拟器侧的关系

- 模拟器里由 `dtuhidd` 提供同名服务 `com.apple.coredevice.feature.remote.hid.digitizer`。idb（`facebook/idb` 的 `FBSimulatorControl/HID/DTUHIDModels.swift`、`SimulatorDTUHIDConnection.swift`）直接经 XPC 发 `{messageType, isBarrier, featureIdentifier, payload}` 字典，触摸坐标为左上角起的 0–1 归一化值，`eventType` 0/1/2 为 start/position/end，`HIDButtonState` 1/2 为 down/up。CoreDevice 的 `HIDDigitizer.send(pointOne:pointTwo:eventType:edge:target:)` 与这些字段一一对应。
- sim-use 0.16 经 idb 的 `FBSimulatorDTUHIDTransport` 使用模拟器侧的这条通道，真机侧没有接。
- idb 的 `SimulatorHIDButtonIdentity.swift` 给出硬件按键的 Consumer 页（0x0C）用法码：Home 0x40（Menu）、锁屏 / 侧边键 0x30（Power）、Siri 0xCF、播放暂停 0xCD、音量加 0xE9、音量减 0xEA。
- sim-use 的 `docs/ai/001-daemon-and-hid-lifecycle/001-dtuhidd-short-lived-clients.md` 记录：`dtuhidd` 在宿主连接断开时立刻丢弃尚未消费的事件，短命进程发完就退会丢输入。真机侧的远程服务是否同样如此未单独验证（**推测**相同），探针每次发完都多等 500 ms。

### 探针（一次性实验，不进仓库）

源码在 `/tmp/claude/coredevice-hid-probe/`（`Interface/CoreDevice.swiftmodule/arm64-apple-macos.swiftinterface` 与 `Sources/main.swift`），用 `swiftc -I Interface -F /Library/Developer/PrivateFrameworks -framework CoreDevice` 编译。调用链：

```swift
let deviceManager = DeviceManager.shared
await deviceManager.awaitFullInitialization()
let remoteDevice = try deviceManager.deviceNamed("JH's Test iPhone")
let digitizer = try await remoteDevice.implementation(for: CapabilityStaticMember<DigitizerHIDCapability>())
try digitizer.send(pointOne: DigitizerPoint(x: 0.615, y: 0.456), pointTwo: nil, eventType: .start, edge: .none, target: .mainScreen)
// 80 ms later: .end at the same point, then sendBarrier() and a 500 ms wait
```

在 iOS 27.2.1 的 iPhone 11（有线，开发者磁盘镜像已挂载，Device Hub 未运行）上实测：

| 操作 | 拿到的实现 | 结果 |
|---|---|---|
| 解析三种能力 | `IndigoHIDDigitizer` / `UniversalHIDKeyboard` / `IndigoHIDButton` | 约 0.18 s 完成 |
| 点击时钟图标（归一化 0.615, 0.456） | `IndigoHIDDigitizer` | 时钟 App 打开 |
| Home 键（`sendCustomButton(usagePage: 0x0C, usageCode: 0x40, …)`） | `IndigoHIDButton` | 回到桌面 |
| 从右往左、从左往右滑动（每 16 ms 一个 `.position`，共 19 步） | `IndigoHIDDigitizer` | 桌面翻到第二页再翻回 |
| 点「搜索」后输入 `hello`（`HIDKeyboardUsageCode(rawValue:)`，按下 / 抬起各隔 30 ms） | `UniversalHIDKeyboard` | 搜索框出现 hello，但当时是拼音输入法，hello 成为待选拼音而非直接上屏 |

### 手写接口的依据

- CoreDevice 不随框架提供 `.swiftmodule` / `.swiftinterface`，但所需符号全部导出：`DeviceManager.shared` 的 getter、`awaitFullInitialization()` 与 `devices` getter 的 dispatch thunk、`deviceNamed(_:)`、`allDevices()`、`RemoteDevice.implementation(for:)` 的 dispatch thunk 与 async function pointer、`CapabilityStaticMember.init()`、各能力的 metadata accessor 与 `DeviceCapability` witness table、各 HID 协议要求的 dispatch thunk。
- `DigitizerPoint`、`DigitizerEventType`、`DigitizerEdge`、`DigitizerTarget`、`HIDButtonState`、`HIDKeyboardUsageCode` 定义在 CoreDevice 重导出的 `CoreDeviceUtilities` 里，模块名仍是 `CoreDevice`。枚举是 resilient 的，导出了 `enum case for …` 符号，客户端按符号取 case，不依赖声明顺序。`HIDKeyboardUsageCode` 是 struct，有 `init(rawValue: UInt16)`。
- `HIDDigitizer`、`HIDKeyboard`、`HIDButton` 的协议描述符标志位都是 `0x00030043`：resilient、非类约束，因此 `any HIDDigitizer` 是不透明存在类型。
- 只有 arm64e 切片不影响 arm64 进程加载：探针是 arm64，sim-use 也是 arm64 并加载只有 arm64e 的 CoreSimulator。
- CoreDevice 的 `LC_BUILD_VERSION` 为 `minos 14.0`、`sdk 27.2`。

### 打包方式的验证

- `xcrun tapi stubify --filetype=tbd-v4 <CoreDevice 二进制>` 生成 `CoreDevice.tbd`（约 1 MB，install name 为绝对路径，记录了对 `CoreDeviceUtilities` 的重导出）；把 `targets` 从 `[ arm64e-macos ]` 改为 `[ arm64-macos, arm64e-macos ]` 后，arm64 客户端可链接。
- 原型 `/tmp/claude/coredevice-xcframework-prototype/Package`：`CoreDevice.xcframework/macos-arm64/CoreDevice.framework/{CoreDevice.tbd, Info.plist, Modules/CoreDevice.swiftmodule/arm64-apple-macos.swiftinterface}` 作为 `.binaryTarget(path:)`，可执行 target `import CoreDevice`。`swift build` 不加任何 `unsafeFlags` 即编译通过，产物以绝对路径链接 `/Library/Developer/PrivateFrameworks/CoreDevice.framework/Versions/A/CoreDevice`。SwiftPM 会把桩框架复制到构建目录，但里面没有可加载的二进制，运行时 dyld 按绝对路径加载真实框架（**推测**，原型只编译未运行；第一步落地时实测）。

### `devicectl` 能提供的部分

- `devicectl` 帮助说明 `--json-output` 的 JSON 有版本、跨版本稳定；`-` 表示写到 stdout。
- `devicectl list devices` 给出 CoreDevice 标识（如 `638B051D-4C1F-55B3-BF7B-4BC67D32627B`）、UDID、名字、连接状态与能力清单。
- `devicectl device info displays --device <id>` 给出每块屏幕的 `bounds`（像素，iPhone 11 为 828×1792）、`nativeSize`、`pointScale`（2）、`currentOrientation`、`primary`。
- `devicectl device pasteboard copy --device <id>` 从 stdin 读文本写入设备剪贴板，默认同时写 `public.utf8-plain-text`、`public.plain-text`、`public.text`。
- Xcode 27.2 的包装脚本 `Xcode.app/Contents/Developer/usr/bin/devicectl` 写死 `EXPECTED_VERSION="651.32"`，本机 CoreDevice 已是 27.3 beta 装的 689.2，版本不符时脚本每次都会先跑 `xcodebuild -runFirstLaunch`。直接调用框架内的 `Resources/bin/devicectl` 可避开，并保证与链接的 CoreDevice 同一版本。

## 提议方案

建一个新仓库 `/Volumes/Repositories/Private/Personal/Library/macOS/swift-device-input`，GitHub 私有仓库 `Mx-Iris/swift-device-input`。一个 Swift Package，三个产物：

1. **`CoreDevice` 桩 XCFramework**（`Frameworks/CoreDevice.xcframework`，`.binaryTarget(path:)`，不作为 product 对外）：手写的最小 `.swiftinterface` 加 `tapi` 生成的 `.tbd`。仓库提交生成好的结果，`Scripts/GenerateCoreDeviceStub.sh` 负责从本机 CoreDevice 重新生成 `.tbd`，并逐个核对手写接口用到的符号仍然存在。
2. **库 `DeviceInput`**：对外只有一个入口 actor `InputSession`，加几个值类型（`ScreenLocation`、`ScreenGeometry`、`HardwareButton`、`KeyboardKey`、`KeyModifierFlags`、`DeviceInputError`）。所有 CoreDevice 调用收在一个内部类型 `CoreDeviceInputTransport` 里，经内部协议 `InputTransport` 注入，测试换成记录事件的假实现。设备解析、屏幕尺寸、剪贴板走 `devicectl` 的 JSON 输出（`DevicectlClient`），不碰私有 API。
3. **命令行 `device-input`**（可执行 target `DeviceInputCommand`）：用 swift-argument-parser，子命令与库的方法一一对应，`--device` 的写法与 sim-use 一致，坐标默认按截图像素解释，可选 `--json` 输出。

行为约定：

- **每个动作返回时事件已经送达**：动作最后调用 `sendBarrier()`，再等一个可配置的稳定时间（默认 100 ms，第三步实测后定），所以短命的命令行进程也不会丢输入。
- **坐标**：库内部统一换成左上角起的 0–1 归一化值（与 CoreDevice / `dtuhidd` 一致），调用方可以用归一化值、像素（截图坐标）或 point 给出位置。第一版只按设备原生竖屏方向换算。
- **文字输入分两种**：`typeText(_:)` 按美式键盘布局发按键，会经过设备当前的输入法；`paste(_:)` 先用 `devicectl` 写剪贴板再发 Command-V，文字原样上屏但会覆盖设备剪贴板。文档写明两者的取舍。
- **设备选择**：`--device` / `init(device:)` 接受 CoreDevice 标识、UDID、ECID、序列号或名字，与 `devicectl --device` 同一套匹配；不给时，若恰好只连着一台可用真机就用它。

### 非目标

- 截图、界面树、元素查找：继续用 sim-use。
- 模拟器：模拟器同样经 CoreDevice 暴露这套能力，但第一版不做、不测。
- 安装、启动、结束 App，崩溃检测。
- 横屏下的坐标换算：先只支持原生竖屏，横屏的触摸坐标语义另行验证后再加。
- iPad 指针（`HIDPointer` / `UniversalHIDPointer`）、Digital Crown 与转盘（`HIDScroll`）、iPhone Duo 折叠铰链（`HIDVendorDefined`）。
- Apple Watch、Apple TV、Vision Pro。
- 经 Wi‑Fi 连接的设备：CoreDevice 本身支持，但第一版不承诺、不测。
- 对外公开发布、公证、Homebrew。

## 改动地图

全部为新增文件；仓库此前不存在。

| 文件 / 类型 | 动作 | 改什么 | 为什么 | 步骤 |
|---|---|---|---|---|
| `Package.swift` | 新增 | 包 `swift-device-input`，`platforms: [.macOS(.v15)]`；product `.library("DeviceInput")`、`.executable("device-input")`；target `CoreDevice`（binary）、`DeviceInput`、`DeviceInputCommand`、`TestingSupport`、`DeviceInputTests`；依赖 swift-argument-parser、FrameworkToolbox | 包骨架 | 1 |
| `.gitignore` | 新增 | 忽略 `.build/`、`.swiftpm/`、`*.xcuserstate` 等 | 仓库卫生 | 1 |
| `Frameworks/CoreDevice.xcframework/Info.plist` | 新增 | 单个 `macos-arm64` 切片 | 让 SwiftPM 识别桩框架 | 1 |
| `Frameworks/CoreDevice.xcframework/macos-arm64/CoreDevice.framework/CoreDevice.tbd` | 新增 | `tapi stubify` 生成，targets 补上 `arm64-macos` | 链接时提供符号与绝对 install name | 1 |
| `Frameworks/CoreDevice.xcframework/macos-arm64/CoreDevice.framework/Info.plist` | 新增 | 最小框架 Info.plist | XCFramework 结构要求 | 1 |
| `Frameworks/CoreDevice.xcframework/macos-arm64/CoreDevice.framework/Modules/CoreDevice.swiftmodule/arm64-apple-macos.swiftinterface` | 新增 | 手写接口：`DeviceManager`、`RemoteDevice`、`CapabilityStaticMember`、`DeviceCapability`、`DeviceCapabilityProtocol`、三种能力标记与协议、参数类型 | 让 Swift 能 `import CoreDevice` | 1，3，4 |
| `Frameworks/CoreDeviceRequiredSymbols.txt` | 新增 | 本包引用的 CoreDevice 修饰名清单（44 个） | 核对脚本的输入 | 1 |
| `Scripts/GenerateCoreDeviceStub.sh` | 新增 | 重新生成 `.tbd` 并核对接口用到的每个符号在本机 CoreDevice 中存在；输出当前 CoreDevice 版本 | Xcode 升级后一条命令重核 | 1 |
| `Sources/DeviceInput/InputSession.swift` · `InputSession` | 新增 | 入口 actor：`init(device:configuration:)`、触摸 / 按键 / 键盘 / 粘贴方法、`Configuration` | 对外唯一入口 | 3，4，5，6 |
| `Sources/DeviceInput/ScreenLocation.swift` · `ScreenLocation` | 新增 | `.normalized` / `.pixels` / `.points` 三种静态工厂，内部 enum 存储 | 调用方用哪种坐标都行 | 3 |
| `Sources/DeviceInput/ScreenGeometry.swift` · `ScreenGeometry` | 新增 | 像素宽高、`pointScale`、方向；把 `ScreenLocation` 换成归一化值并做越界检查 | 坐标换算集中一处 | 2，3 |
| `Sources/DeviceInput/DeviceDescription.swift` · `DeviceDescription` | 新增 | 名字、UDID、CoreDevice 标识、系统版本、型号 | 告诉调用方连上的是哪台 | 2 |
| `Sources/DeviceInput/HardwareButton.swift` · `HardwareButton` | 新增 | struct 加静态成员 `.home`、`.lock`、`.siri`、`.playPause`、`.volumeUp`、`.volumeDown`，以及 `init(consumerUsage:)` | 按键会增加，用 struct 留演进余地 | 4 |
| `Sources/DeviceInput/KeyboardKey.swift` · `KeyboardKey`、`KeyModifierFlags` | 新增 | 具名键（照 `XCUIKeyboardKey` 命名）、`init?(character:)`、`init(usage:)`；修饰键 OptionSet（照 `XCUIElement.KeyModifierFlags`） | `typeKey` 与组合键 | 4 |
| `Sources/DeviceInput/Keyboard/TextKeystrokes.swift` · `TextKeystrokes`、`KeystrokePlanner` | 新增 | 美式键盘布局下字符到“用法码 + 是否按 Shift”的映射 | `typeText` 的核心，可单测 | 4 |
| `Sources/DeviceInput/DeviceInputError.swift` · `DeviceInputError` | 新增 | struct 加嵌套 `Code`，实现 `~=` | 错误种类会增加 | 2–6 |
| `Sources/DeviceInput/Devicectl/DevicectlClient.swift` · `DevicectlClient` | 新增 | 直接运行框架内的 `devicectl`，`--json-output -`；`listDevices()`、`displays(of:)`、`copyToPasteboard(_:of:)` | 设备解析、屏幕尺寸、剪贴板 | 2，5 |
| `Sources/DeviceInput/Devicectl/DevicectlModels.swift` | 新增 | 只解码用到的 JSON 字段 | 与 devicectl 输出解耦 | 2 |
| `Sources/DeviceInput/Devicectl/DeviceResolver.swift` · `DeviceResolver` | 新增 | 按 CoreDevice 标识 / UDID / ECID / 序列号 / 名字匹配，处理“没有”“多台”“未连接” | 选设备的规则集中一处 | 2 |
| `Sources/DeviceInput/Transport/InputTransport.swift` · `InputTransport`、`TouchContact`、`TouchPhase` | 新增 | 内部协议：触摸、键盘、按键、barrier | 隔离私有 API，测试注入假实现 | 3 |
| `Sources/DeviceInput/Transport/CoreDeviceInputTransport.swift` · `CoreDeviceInputTransport` | 新增 | 唯一 `import CoreDevice` 的文件：按 CoreDevice 标识取 `RemoteDevice`，懒加载三种能力实现，转发事件 | 私有 API 只出现在一处 | 3，4 |
| `Sources/DeviceInput/Gestures/GesturePlanner.swift` · `GesturePlanner` | 新增 | 把点击、长按、滑动、捏合、旋转展开成带时间的触点序列 | 纯计算，可单测 | 3，6 |
| `Sources/DeviceInputCommand/DeviceInputCommandLine.swift`、`Options.swift`、`CommandOutput.swift` | 新增 | `@main` 根命令；公共选项（`--device`、`--json`）与坐标参数；输出信封与统一的出错处理 | 命令行入口 | 7 |
| `Sources/DeviceInputCommand/Commands/{TouchCommands,KeyboardCommands,ButtonCommand,DevicesCommand}.swift` | 新增 | `devices`、`tap`、`long-press`、`swipe`、`pinch`、`rotate`、`button`、`type`、`key`、`paste`；坐标 `<x> <y>` 加 `--space pixels\|points\|normalized`（默认 pixels） | 子命令 | 7 |
| `Tests/TestingSupport/RecordingInputTransport.swift` | 新增 | 记录收到的事件与时间的假传输 | 不连设备测会话逻辑 | 3 |
| `Tests/TestingSupport/Fixtures/*.swift`、`Clocks/ImmediateClock.swift` | 新增 | 按 devicectl 689.2 真实输出整理、换掉识别信息的 JSON 样本与带默认值的样本构造器；立即返回的时钟 | 解析测试的真实样本；时间可控 | 1，2 |
| `Tests/DeviceInputTests/*.swift` | 新增 | Swift Testing：坐标换算、设备匹配、手势展开、按键映射、命令行参数解析 | 回归测试 | 2–7 |
| `Tests/DeviceInputTests/OnDeviceTests.swift` | 新增 | 环境变量 `DEVICE_INPUT_TEST_DEVICE` 存在才运行的真机测试 | 真机冒烟，默认不跑 | 3–5 |
| `Install device-input.command` | 新增 | 双击：release 构建并把 `device-input` 链接进 `~/.local/bin` | 按用户习惯提供安装入口 | 8 |
| `README.md` | 新增 | 英文：用途、前提（Xcode 27、开发者模式、有线连接）、安装、命令行示例、私有 API 风险 | 对外说明 | 8 |
| `Documentations/README.md` | 新增 | 文档索引 | 文档规范 | 0（随提案） |
| `Documentations/Evolutions/README.md` | 新增 | 提案状态表，`项目类型: library` | 提案规范 | 0（随提案） |
| `Documentations/Evolutions/0001-physical-device-input.md` 与 `.html` | 新增 | 本提案与网页版 | — | 0（随提案） |
| `Documentations/Guides/CommandLineUsage.md` | 新增（待收尾判断） | 坐标空间、`type` 与 `paste` 的取舍、送达等待、设备前提 | 签名里看不出来的契约 | 8 |
| `Documentations/Internal/CoreDeviceBinding.md` | 新增（待收尾判断） | 桩 XCFramework 的原理、重新生成与核对流程、为什么不用 `unsafeFlags` | 下一任维护者会踩的决策 | 8 |

## 架构图

包结构（全部新增）：

```text
swift-device-input
+ Frameworks/CoreDevice.xcframework            stub: CoreDevice.tbd + hand-written .swiftinterface
+ Sources/DeviceInput                          library product "DeviceInput"
+   InputSession (actor, public)
+     ├─ DeviceResolver ──► DevicectlClient ──► devicectl (inside CoreDevice.framework)
+     ├─ ScreenGeometry ◄── DevicectlClient.displays(of:)
+     ├─ GesturePlanner                         tap / long press / swipe / pinch / rotate → timed contacts
+     ├─ TextKeystrokes                         characters → keyboard usages (+ Shift)
+     └─ InputTransport (internal protocol)
+          └─ CoreDeviceInputTransport ──► CoreDevice (private, linked by absolute path)
+               ├─ DigitizerHIDCapability → IndigoHIDDigitizer   → device: com.apple.coredevice.hid.indigo
+               ├─ KeyboardHIDCapability  → UniversalHIDKeyboard → device: com.apple.coredevice.hid.universalhid
+               └─ ButtonHIDCapability    → IndigoHIDButton      → device: com.apple.coredevice.hid.indigo
+ Sources/DeviceInputCommand                   executable product "device-input" ──► DeviceInput
+ Tests/TestingSupport                         RecordingInputTransport, devicectl fixtures
+ Tests/DeviceInputTests                       unit tests; on-device tests gated by DEVICE_INPUT_TEST_DEVICE
```

一次点击的调用链：

```text
device-input tap 509 818 --device "JH's Test iPhone"
└─ InputSession.init(device: "JH's Test iPhone")
   ├─ DevicectlClient.listDevices()                 → DeviceResolver → coreDeviceIdentifier 638B051D-…
   ├─ DevicectlClient.displays(of: identifier)      → ScreenGeometry(828 × 1792 px, scale 2, portrait)
   └─ CoreDeviceInputTransport(identifier)
        ├─ DeviceManager.shared.awaitFullInitialization()
        └─ DeviceManager.shared.devices[identifier]  → RemoteDevice
└─ InputSession.tap(at: .pixels(x: 509, y: 818))
   ├─ ScreenGeometry.normalized(.pixels(509, 818))  → (0.615, 0.456)
   ├─ GesturePlanner.tap                            → [start @0 ms, end @80 ms]
   ├─ transport.touch(.start) → RemoteDevice.implementation(for: .digitizer) → HIDDigitizer.send(eventType: .start)
   ├─ transport.touch(.end)   → HIDDigitizer.send(eventType: .end)
   └─ transport.barrier()     → HIDDigitizer.sendBarrier(); wait settleDuration
```

## 详细设计

### 公开 API

三个调用点，从简到繁：

```swift
// Simplest: one tap, coordinates read off a screenshot.
let session = try await InputSession(device: "JH's Test iPhone")
try await session.tap(at: .pixels(x: 509, y: 818))

// Common: navigate and enter text.
try await session.press(.home)
try await session.swipe(from: .normalized(x: 0.85, y: 0.5), to: .normalized(x: 0.15, y: 0.5))
try await session.tap(at: .normalized(x: 0.5, y: 0.83))
try await session.paste("こんにちは")
try await session.typeKey(.return)

// Most involved: gestures and shortcuts.
try await session.press(at: .points(x: 200, y: 400), forDuration: .seconds(1))
try await session.pinch(around: .normalized(x: 0.5, y: 0.5), scale: 0.5, duration: .milliseconds(400))
try await session.typeKey(KeyboardKey(character: "a")!, modifierFlags: .command)
```

先例：方法名照 XCUITest（`XCUIElement.tap()`、`press(forDuration:)`、`typeText(_:)`、`typeKey(_:modifierFlags:)`、`XCUIDevice.press(_:)`、`XCUIDevice.Button.home`），归一化坐标照 `XCUICoordinate` 的 normalized offset。

```swift
public actor InputSession {
  public struct Configuration: Sendable {
    /// Wait after the barrier so the device consumes every event before the call returns.
    public var settleDuration: Duration = .milliseconds(100)
    /// Interval between interpolated touch positions while a contact moves.
    public var frameInterval: Duration = .milliseconds(16)
    public init() {}
  }

  public nonisolated let device: DeviceDescription
  public nonisolated let screen: ScreenGeometry

  /// - Parameter identifier: A CoreDevice identifier, UDID, ECID, serial number or device name,
  ///   matched like `devicectl --device`. `nil` picks the only connected physical device.
  public init(device identifier: String? = nil, configuration: Configuration = Configuration()) async throws

  // Touch
  public func tap(at location: ScreenLocation) async throws
  public func press(at location: ScreenLocation, forDuration duration: Duration) async throws
  public func swipe(from start: ScreenLocation, to end: ScreenLocation, duration: Duration = .milliseconds(300)) async throws
  public func pinch(around center: ScreenLocation, scale: Double, duration: Duration = .milliseconds(400)) async throws
  public func rotate(around center: ScreenLocation, by radians: Double, duration: Duration = .milliseconds(400)) async throws

  // Hardware buttons
  public func press(_ button: HardwareButton, forDuration duration: Duration = .milliseconds(100)) async throws

  // Keyboard
  public func typeText(_ text: String) async throws
  public func typeKey(_ key: KeyboardKey, modifierFlags: KeyModifierFlags = []) async throws
  public func paste(_ text: String) async throws
}

public struct ScreenLocation: Hashable, Sendable {
  public static func normalized(x: Double, y: Double) -> ScreenLocation
  public static func pixels(x: Double, y: Double) -> ScreenLocation
  public static func points(x: Double, y: Double) -> ScreenLocation
}

public struct ScreenGeometry: Hashable, Sendable {
  public var pixelWidth: Int
  public var pixelHeight: Int
  public var pointScale: Double
  public var rotationFromNativeOrientation: Int
}

public struct HardwareButton: Hashable, Sendable {
  public static let home: HardwareButton
  public static let lock: HardwareButton
  public static let siri: HardwareButton
  public static let playPause: HardwareButton
  public static let volumeUp: HardwareButton
  public static let volumeDown: HardwareButton
  /// A HID Consumer-page (0x0C) usage not covered by the named buttons.
  public init(consumerUsage: Int)
}

public struct KeyboardKey: Hashable, Sendable {
  public static let `return`: KeyboardKey
  public static let escape: KeyboardKey
  public static let delete: KeyboardKey
  public static let tab: KeyboardKey
  public static let space: KeyboardKey
  public static let upArrow: KeyboardKey
  public static let downArrow: KeyboardKey
  public static let leftArrow: KeyboardKey
  public static let rightArrow: KeyboardKey
  /// A key that produces `character` on a US keyboard without modifiers; `nil` otherwise.
  public init?(character: Character)
  /// A USB HID Keyboard/Keypad page (0x07) usage.
  public init(usage: UInt16)
}

public struct KeyModifierFlags: OptionSet, Hashable, Sendable {
  public let rawValue: Int
  public init(rawValue: Int)
  public static let shift: KeyModifierFlags
  public static let control: KeyModifierFlags
  public static let option: KeyModifierFlags
  public static let command: KeyModifierFlags
}

public struct DeviceInputError: Error, Sendable, CustomStringConvertible {
  public struct Code: Hashable, Sendable {
    public static let deviceNotFound: Code
    public static let multipleDevicesMatched: Code
    public static let deviceNotConnected: Code
    /// Developer Mode off, developer disk image not mounted, or the device lacks the HID capability.
    public static let inputUnavailable: Code
    public static let locationOutOfBounds: Code
    public static let unsupportedCharacter: Code
    public static let devicectlFailed: Code
    public static let coreDeviceFailed: Code
  }
  public let code: Code
  public let description: String
  public static func ~= (code: Code, error: any Error) -> Bool
}
```

设计取舍：

- `InputSession` 用 actor：事件必须按顺序送达，同一会话的并发调用要串行；它持有的 CoreDevice 能力实现不是 `Sendable`，留在 actor 内部。
- `init` 一次性解析设备和屏幕尺寸，失败就抛错，之后的方法不再重复查询。屏幕尺寸在会话期间不变（第一版不处理旋转）。
- 不提供 `with…` 作用域：每个动作自己完成送达等待，会话结束不需要收尾动作，CoreDevice 连接随对象释放。
- `typeText(_:)` 遇到美式布局打不出来的字符直接抛 `.unsupportedCharacter`，错误信息提示改用 `paste(_:)`；不在两者之间自动切换，因为 `paste` 会覆盖设备剪贴板，这个副作用必须由调用方显式选择。
- `HardwareButton`、`KeyboardKey`、`DeviceInputError.Code` 都用 struct 加静态成员，以后加成员不破坏源码兼容。

### 内部结构

```swift
protocol InputTransport: Sendable {
  func touch(_ contacts: TouchContacts, phase: TouchPhase) async throws
  func key(usage: UInt16, isDown: Bool) async throws
  func button(consumerUsage: Int, isDown: Bool) async throws
  func barrier() async
}

struct TouchContacts: Hashable, Sendable {
  var primary: NormalizedPoint
  var secondary: NormalizedPoint?
}

enum TouchPhase: Sendable { case start, move, end }
```

- `CoreDeviceInputTransport` 是唯一 `import CoreDevice` 的文件。它在初始化时 `await DeviceManager.shared.awaitFullInitialization()`，按 CoreDevice 标识从 `devices` 取 `RemoteDevice`，三种能力实现在第一次用到时 `implementation(for:)` 取得并缓存。`TouchPhase` 映射到 `DigitizerEventType`，`target` 固定 `.mainScreen`，`edge` 固定 `.none`。
- `GesturePlanner` 输出 `[(offset: Duration, contacts: TouchContacts, phase: TouchPhase)]`：点击是 start 加 80 ms 后的 end；长按是 start 加 `duration` 后的 end；滑动按 `frameInterval` 线性插值；捏合与旋转是两个触点绕中心的对称运动。`InputSession` 按偏移量依次 sleep 和发送，最后调用 `barrier()` 并等 `settleDuration`。
- `TextKeystrokes` 是美式布局的静态表：a–z、A–Z（加 Shift）、0–9、常用标点及其 Shift 形式、空格、换行（Return）、制表符。
- `DevicectlClient` 用 Foundation 的 `Process` 运行 `/Library/Developer/PrivateFrameworks/CoreDevice.framework/Versions/A/Resources/bin/devicectl`，参数带 `--json-output -` 与 `--quiet`，从 stdout 读 JSON。只解码用到的字段，其余忽略，以容忍 devicectl 输出增加字段。
- 日志用 FrameworkToolbox 的 `@Loggable` 与 `#log`：会话建立、能力实现类型、每个动作的摘要、devicectl 调用与耗时。

### 手写接口的维护

`arm64-apple-macos.swiftinterface` 每个声明上方注释它对应的导出符号（与探针一致）。`Scripts/GenerateCoreDeviceStub.sh`：

1. 读本机 CoreDevice 的 `CFBundleVersion` 并打印；
2. `xcrun tapi stubify` 重新生成 `.tbd`，把 `targets` 补上 `arm64-macos`；
3. 对接口里注释列出的每个符号，用 `nm -gU` 在 CoreDevice 与 CoreDeviceUtilities 中查找，缺失的列出来并以非零状态退出。

Xcode 升级后跑一次即可知道这层是否需要改。

### 命令行

```text
device-input devices [--json]
device-input tap <x> <y> [--space pixels|points|normalized] [--device <id>] [--json]
device-input long-press <x> <y> [--duration <seconds>] …
device-input swipe <from-x> <from-y> <to-x> <to-y> [--duration <seconds>] …
device-input pinch <x> <y> --scale <factor> [--duration <seconds>] …
device-input rotate <x> <y> --radians <angle> [--duration <seconds>] …
device-input button home|lock|siri|play-pause|volume-up|volume-down [--duration <seconds>] …
device-input type <text> | --stdin …
device-input key <key> [--modifiers command,shift,option,control] …
device-input paste <text> | --stdin …
```

- 坐标默认按像素解释，与 `sim-use ios-device screenshot` 得到的 PNG 同一坐标系。
- 成功时打印一行人读摘要；`--json` 时输出 `{"ok": true, "data": {...}}` 或 `{"ok": false, "error": {"code": ..., "message": ...}}`，与 sim-use 的信封形状一致。退出码：成功 0，参数错误 64，其余失败 1。
- `devices` 列出真机及其输入可用性（是否连接、开发者磁盘镜像是否挂载、是否声明了三种 HID 能力）。

## 替代方案考量

- **给 sim-use 上游提需求或提 PR**：把真机 HID 加进 sim-use 最省事，但进度取决于上游；用户决定先自建，等稳定后再考虑提给上游。
- **自己实现 RemoteXPC，直连设备上的 `com.apple.coredevice.hid.indigo`**：可用 `remotectl relay` 做转发，或借 pymobiledevice3 的 RemoteXPC 客户端。要自己维护协议、隧道与认证，还依赖 `remotectl` 这个带私有权限的系统工具；CoreDevice 已经把这些都做好了，并且同时支持有线和 Wi‑Fi。否决。
- **`dlopen` 加 `dlsym` 按修饰名调用，不写接口**：泛型、async、返回存在类型的 `implementation(for:)` 无法这样安全地调用。否决。
- **探针那样用 `-I` / `-F` 编译参数**：SwiftPM 不允许按版本依赖的包使用 `unsafeFlags`，库就没法被别的包正常依赖。桩 XCFramework 已验证可行。否决。
- **只附带精简的 `.tbd`（只列用到的符号）**：体积小，但每加一个 API 都要手改；`tapi stubify` 的完整输出一条命令可重生成，约 1 MB 可以接受。暂选完整输出。
- **XCUITest 方案（往设备装一个 runner 应用，如 WebDriverAgent、agent-device）**：要签名、装应用、维持 runner 进程；有人报告视频播放场景会卡住。否决。
- **在 Mac 上用无障碍 API 操作 Device Hub 或 iPhone 镜像的窗口**：要求窗口开着、依赖窗口布局，脆弱。否决。
- **剪贴板与屏幕尺寸也走 CoreDevice 私有 API**（`PasteboardCapability`、`DisplayInfoCapability`）：`devicectl` 有稳定的 JSON 接口，私有 API 只留给没有公开替代的 HID。否决。

## 影响

### 源码兼容性（source compatibility）

纯新增：新仓库，没有既有调用点。

### ABI 兼容性（条件项）

不适用 —— 本库以 SPM 源码分发，使用方每次重新编译。

另需说明：本库对 CoreDevice 的依赖是 ABI 级的。CoreDevice 开启了 library evolution，手写接口只要名字和签名与导出符号一致即可，布局由运行时元数据决定；Xcode 升级后若某个符号被删改，进程会在启动时因找不到符号而失败（不会静默出错），由 `Scripts/GenerateCoreDeviceStub.sh` 提前发现。

### 下游影响

暂无下游。之后可能的使用方：agent 的设备操作流程（与 sim-use 配合）、个人工具。

### 文档与示例

README（英文）给出前提、安装和命令行示例；使用指南与实现说明在收尾时按判据决定是否写（见改动地图最后两行）。

## API 演进与废弃策略

- 第一版打 `0.1.0` tag。0.x 期间允许破坏性修改，改名时保留旧名并标 `@available(*, deprecated, renamed:)` 一个小版本。
- CoreDevice 私有 API 的变化不属于本库的 API 演进：只要能找到等价调用就在内部吸收，公开 API 不变。

## 落地步骤

1. **建仓库与包骨架**（已完成） —— 改动地图：`Package.swift`、`.gitignore`、`Frameworks/…`、`Scripts/GenerateCoreDeviceStub.sh`，以及空的 `DeviceInput`、`DeviceInputCommand`、`TestingSupport`、`DeviceInputTests`
   - 行为：`swift build` 在没有任何 `unsafeFlags` 的情况下成功
   - 行为：`DeviceInput` 能 `import CoreDevice` 并引用 `DeviceManager.shared`
   - 行为：构建出的 `device-input` 以绝对路径链接真实 CoreDevice，运行 `device-input --help` 正常退出
   - 行为：`GenerateCoreDeviceStub.sh` 在本机 CoreDevice 689.2 上核对通过，删掉一个符号时以非零状态退出
2. **设备解析与屏幕尺寸**（已完成） —— `DevicectlClient`、`DevicectlModels`、`DeviceResolver`、`DeviceDescription`、`ScreenGeometry`、`DeviceInputError`、fixtures
   - 行为：resolvesDeviceByCoreDeviceIdentifierUDIDECIDSerialNumberOrName
   - 行为：picksTheOnlyConnectedPhysicalDeviceWhenNoIdentifierIsGiven
   - 行为：reportsMultipleDevicesMatchedWhenANameIsShared
   - 行为：reportsDeviceNotConnectedForAPairedButDisconnectedDevice
   - 行为：decodesPrimaryDisplayPixelSizeAndPointScale
3. **会话与触摸**（已完成，真机冒烟通过） —— `InputSession`（init、`tap`、`press(at:forDuration:)`、`swipe`）、`ScreenLocation`、`InputTransport`、`CoreDeviceInputTransport`（digitizer）、`GesturePlanner`、`RecordingInputTransport`、接口补全
   - 行为：convertsPixelsAndPointsToNormalizedCoordinates
   - 行为：rejectsLocationsOutsideTheScreen
   - 行为：tapSendsStartThenEndAtTheSamePointThenBarrier
   - 行为：swipeInterpolatesPositionsAtTheFrameInterval
   - 行为：longPressHoldsForTheRequestedDuration
   - 行为：真机冒烟（需用户另行批准运行）：点击打开 App、滑动翻页；并用最短的 `settleDuration` 实测找出不丢事件的下限
4. **硬件按键与键盘**（已完成，真机冒烟通过） —— `HardwareButton`、`KeyboardKey`、`KeyModifierFlags`、`TextKeystrokes`、`press(_:forDuration:)`、`typeText`、`typeKey`，transport 的键盘与按键部分
   - 行为：homeButtonSendsConsumerUsage0x40DownThenUp
   - 行为：typeTextWrapsUppercaseLettersAndShiftedSymbolsInShift
   - 行为：typeTextThrowsUnsupportedCharacterForNonUSLayoutCharacters
   - 行为：typeKeyPressesModifiersBeforeTheKeyAndReleasesThemAfter
   - 行为：真机冒烟：Home 回桌面、搜索框输入英文
5. **粘贴**（已完成，真机冒烟通过） —— `DevicectlClient.copyToPasteboard`、`InputSession.paste`
   - 行为：pasteWritesThePasteboardThenSendsCommandV
   - 行为：pasteSurfacesDevicectlFailuresAsDevicectlFailed
   - 行为：真机冒烟：搜索框粘贴中日文原样上屏
6. **双指手势**（已完成，真机冒烟通过） —— `pinch`、`rotate`，`GesturePlanner` 双触点
   - 行为：pinchMovesTwoContactsSymmetricallyAroundTheCenter
   - 行为：rotateKeepsBothContactsAtTheSameRadius
   - 行为：真机冒烟：照片或地图里缩放
7. **命令行**（已完成） —— `DeviceInputCommand` 及全部子命令、`CoordinateOptions`
   - 行为：parsesCoordinatesInPixelsByDefault
   - 行为：rejectsUnknownButtonNamesWithExitCode64
   - 行为：jsonFlagWrapsResultsInTheOkEnvelope
   - 行为：devicesListsInputAvailabilityPerDevice
8. **文档与安装**（已完成，安装文件待用户双击验证） —— `README.md`、`Install device-input.command`、使用指南与实现说明（按判据）、`Documentations/README.md` 更新
   - 行为：双击安装后 `device-input --help` 在新终端可用
   - 行为：README 的每条示例命令都能照抄运行

**收尾时必须判断两件事**（判断结果写进决策日志，不允许沉默跳过）：

- **要不要配套专题文章** —— 预计两篇都要：命令行的坐标空间、`type` / `paste` 取舍、送达等待是签名里看不出的契约（使用指南）；桩 XCFramework 与重新核对流程是维护者会踩的决策（实现说明）。
- **有没有引入新术语** —— 预计有：远程 HID、桩 XCFramework、CoreDevice 标识；登记进 `Documentations/Glossary.md`。

## 决策日志

| 日期 | 变更 | 说明 |
|------|------|------|
| 2026-11-20 | Created as Draft | 探针在 iOS 27.2.1 真机上验证了经 CoreDevice 远程 HID 的点击、滑动、Home 键与键盘输入都可由普通进程调用；用户决定不等 sim-use 上游，单独建库 |
| 2026-11-20 | 范围定为只做真机输入 | 截图与读界面继续用 sim-use，模拟器、App 管理、横屏换算不在第一版 |
| 2026-11-20 | 形态定为库加命令行 | 库供其他工具嵌入，命令行供 agent 直接调用 |
| 2026-11-20 | 包名定为 `swift-device-input` | 起初暂定 `swift-device-hid`；全局编码规则不允许首字母缩写，改用完整单词 |
| 2026-11-20 | 用桩 XCFramework 引用 CoreDevice | 原型验证 `swift build` 无需 `unsafeFlags` 即可编译链接，库可以被按版本依赖 |
| 2026-11-20 | Accepted | 用户批准，开始实现；实现分支 `feature/physical-device-input` |
| 2026-11-20 | 第 1 步完成；传输层提前到第 1 步 | 骨架需要一个真实引用 CoreDevice 的文件来验证编译、链接与运行时加载，所以 `InputTransport`、`CoreDeviceInputTransport`、`DeviceInputError` 随第 1 步落地；命令行入口文件名改为 `DeviceInputCommandLine.swift`，避免类型与模块同名 |
| 2026-11-20 | 所需符号单独成表 | 核对脚本读 `Frameworks/CoreDeviceRequiredSymbols.txt`（44 个修饰名，取自构建产物的 `nm -u`），比在接口注释里逐条标注更易维护；脚本按用户规则写好未运行，等用户审阅 |
| 2026-11-20 | 能力查找不用泛型 | 手写接口里的 `DeviceCapability` 未声明 `SendableMetatype`，泛型参数的一致性会被视为可能带隔离而告警；三处各以具体能力类型调用即可 |
| 2026-11-20 | 第 2 步完成；屏幕方向改为旋转角度 | `ScreenGeometry` 不另设 `ScreenOrientation` 类型，改为 `rotationFromNativeOrientation`（度数，取自 devicectl 的 `rot0`…`rot270`）：第一版只按原生方向换算坐标，角度与界面方向的对应关系尚未在真机上核实，不宜先定名。`DevicectlClient` 的替换点是一个闭包 `runJSONCommand`，测试传入样本 JSON；解码只读非废弃的 `properties` 字典 |
| 2026-11-20 | 第 3 步完成 | 手势中途发送失败时补发一次 `end` 再抛错，避免手指“粘”在屏幕上；时长为零的长按与滑动是编程错误（`precondition`，配退出测试）。真机测试只做了不发输入的部分（建会话 0.7 s、列设备），点击冒烟与 `settleDuration` 下限实测要用户另行批准 |
| 2026-11-20 | 第 4 步完成；`KeyModifierFlags` 去掉 `capsLock` | Caps Lock 是切换键而不是按住生效的修饰键，按组合键的方式按下再抬起只会切换大小写锁定，语义与另外四个修饰键不同。按键时序：每键按住 30 ms、键间隔 30 ms（与探针一致）；中途失败时抬起所有已按下的键 |
| 2026-11-20 | 第 5 步完成 | `paste(_:)` 先等 `devicectl device pasteboard copy` 返回再发 Command-V；devicectl 失败或报告非 success 时不发任何按键 |
| 2026-11-20 | 第 6 步完成 | 捏合时两指在过中心的水平线上，外侧半径最多为屏宽的 0.3；旋转半径最多 0.2，并按屏幕宽高比换算纵向偏移，让手指在像素空间走圆周；离边缘太近（半径不足 0.02）时直接报 `locationOutOfBounds`，不发任何触摸 |
| 2026-11-20 | 第 7 步完成 | 子命令文件按类别分为 `TouchCommands`、`KeyboardCommands`、`ButtonCommand`、`DevicesCommand`；`--modifiers` 取逗号分隔的列表；`DeviceDescription` 加 `Codable` 以输出 `devices --json`；Caps Lock 不提供（见第 4 步）。实测 `device-input devices` 能列出本机全部真机并标出可输入的那台 |
| 2026-11-20 | 第 8 步完成；文档判断 | 写了使用指南（坐标空间、`type` / `paste` 取舍、送达保证、设备前提都是签名里看不出的契约）与实现说明（桩 XCFramework 等维护者会踩的决策）；新术语远程 HID、CoreDevice 标识、归一化坐标、barrier、稳定时间、桩 XCFramework 登记进 `Documentations/Glossary.md`。`Install device-input.command` 与 `Scripts/GenerateCoreDeviceStub.sh` 按用户规则写好未运行，等用户审阅后自己运行 |
| 2026-11-20 | 实现完成，待用户看过后收尾 | 8 步全部提交；会发输入的真机冒烟与 `settleDuration` 下限实测待用户批准 |
| 2026-11-20 | 真机冒烟发现并修复：把“隧道已连接”误当成“插着线” | CoreDevice 的 `connected` 只表示此刻有隧道，隧道按需建立、空闲关闭，插着线的设备空闲时报 `disconnected` + `wired`。原实现在选设备时要求 `connected`，导致不带 `--device` 的命令在设备空闲时失败。改为：选设备不看隧道（不带标识时取“已连接或 `wired`”的唯一一台），传输层先调 `RemoteDevice.connect()`，会话建立时不再预查能力清单；`DeviceDescription` 新增 `isAttachedByCable`，`devices` 新增 `cable, idle`。先写了三个复现用例并确认失败，修复后通过 |
| 2026-11-20 | 符号清单改为取自构建产物 | 原清单取自探针，与库实际引用差 6 个；改为 `nm -u` 构建出的 `device-input` 得到的 44 个，verify 通过。命令行新增隐藏选项 `--settle-duration`，用于实测稳定时间下限 |
| 2026-11-20 | 真机冒烟通过（用户批准） | 在 iOS 27.2.1 的 iPhone 11 上逐步截图确认：点击、Home、左右滑动、打字、粘贴中文与 emoji、Command-A 加删除、地图双指放大与旋转都生效。两个新发现写进使用指南：粘贴会先弹出“想从 dtpasteboardd 粘贴”的系统确认框，需点允许；输入法组字时组合键只确认组字。`--settle-duration 0` 下 5 个进程共 25 个按键无一丢失，barrier 已足以保证送达，默认值仍保留 100 ms（每条命令约 0.95 s 花在建会话上） |
| 2026-11-20 | `isAttachedByCable` 改名为 `wasLastConnectedByCable`（用户批准） | 收尾验证时同一台插着线的 iPhone 报 `transportType: localNetwork`：这个字段是上一条隧道走的方式，不是插线状态。改名并在文档里写明只是线索；`devices` 标签改为 `not connected (last via cable / network)`；真机测试去掉依赖它的断言 |
| 2026-11-20 | 偶发的隧道建立失败记为已知问题（用户决定） | 收尾验证时 9 次建会话有 2 次在 devicectl 里失败（tunnel connection failed / disconnected immediately after connecting），原始 devicectl 复现不出；不加重试，写进使用指南的已知限制与实现说明的后续工作 |
| 2026-11-20 | Implemented，编号 0001 | 实现合进 `main`。文档判断：使用指南（`Guides/CommandLineUsage.md`）、实现说明（`Internal/CoreDeviceBinding.md`）、术语表（`Glossary.md`）已随实现提交并登记在头部；本轮没有新增术语。后续项：横屏坐标换算、查清偶发的隧道建立失败、模拟器与 Wi‑Fi 设备、iPad 指针 |
