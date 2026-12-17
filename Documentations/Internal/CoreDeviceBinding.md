# DeviceUse：实现说明

> 配套提案见[经 CoreDevice 远程 HID 控制真机输入的库与命令行](../Evolutions/0001-physical-device-input.md)；`device-use run` 见[一次连接连续执行多步输入](../Evolutions/0003-run-script.md)；截图、方向、App 控制与新手势见[补齐截图、转方向、更多手势与 App 控制](../Evolutions/0004-self-contained-device-control.md)；横屏坐标见[横屏截图上读的坐标由 device-use 自己换算](../Evolutions/0006-landscape-coordinates.md)；文字识别、粘贴确认框与恢复剪贴板见[截图找字](../Evolutions/0009-screen-text-recognition.md)；命令行按界面方向自动换算坐标见[自动判断界面方向](../Evolutions/0010-automatic-orientation.md)；等画面静止、截一块与脚本逐步截图见[真机走查反馈](../Evolutions/0011-stable-screen-regions-and-step-screenshots.md)；各条命令共用连接的常驻进程见[常驻进程](../Evolutions/draft-shared-connection-daemon.md)。
> 本文记录实际落地的实现、与提案的差异，以及当前覆盖范围与已知降级。面向维护者。

## 背景与目标

把 Xcode 27 Device Hub 操控真机用的 CoreDevice 远程 HID 能力包成库和命令行。私有 API 只用于发输入；设备解析、屏幕尺寸、剪贴板（含存档与恢复）、截图、方向、App 的安装启动与结束走 `devicectl` 的公开 JSON；截图上的文字用 Vision 在 Mac 上识别。

## 关键设计决策

**用桩 XCFramework 引用 CoreDevice，而不是编译参数。**
CoreDevice 是 Swift 写的私有框架，开启了 library evolution，但不带 `.swiftmodule`。探针阶段用 `swiftc -I <手写接口> -F /Library/Developer/PrivateFrameworks` 能编，但放进包里就得写 `unsafeFlags`，而 SwiftPM 不允许按版本依赖的包含有 `unsafeFlags`，库就没法被别人正常依赖。改为 `Frameworks/CoreDevice.xcframework`：一个只有 `macos-arm64` 切片的 XCFramework，里面的 `CoreDevice.framework` 只放 `.tbd` 符号桩和手写的 `Modules/CoreDevice.swiftmodule/arm64-apple-macos.swiftinterface`，以 `.binaryTarget(path:)` 接入。`.tbd` 里的 install name 是绝对路径，所以产物运行时加载的是 Xcode 装的真框架；SwiftPM 会把桩框架复制进构建目录，但它没有可加载的二进制，不影响运行。

**`.tbd` 的 targets 要补上 `arm64-macos`。**
`tapi stubify` 只记录 CoreDevice 唯一的 `arm64e` 切片，arm64 客户端按它链接会被链接器拒绝。生成后把 `[ arm64e-macos ]` 改成 `[ arm64-macos, arm64e-macos ]`。arm64 进程加载只有 arm64e 的 Apple 框架在运行时没问题（sim-use 也这样加载 CoreSimulator）。

**手写接口只声明用到的东西，且只要名字和签名对上。**
library evolution 下，客户端通过 dispatch thunk 调方法、通过 metadata accessor 拿类型、通过导出的 `enum case for …` 符号构造枚举值，不依赖布局与声明顺序。所以协议里只写用到的要求，枚举 case 顺序随意。需要核对的是协议是否类约束：三个 HID 协议描述符的标志位都是 `0x00030043`（resilient、非类约束），`any HIDDigitizer` 因而是不透明存在类型；若写错成类约束，存在类型的内存布局不同，运行时会崩。

**参数类型在 CoreDeviceUtilities 里，模块名却是 CoreDevice。**
`DigitizerPoint`、`DigitizerEventType`、`HIDButtonState`、`HIDKeyboardUsageCode` 等的符号在 CoreDevice 重导出的 `CoreDeviceUtilities` 二进制里，修饰名里的模块仍是 `CoreDevice`，所以照样声明在同一份接口里；链接器顺着 `.tbd` 记录的重导出找到它们。

**能力查找用具体类型调用，不写成泛型。**
`RemoteDevice.implementation(for:)` 是非隔离的 async 方法。写成以能力类型为泛型参数的辅助函数时，Swift 6.2 会警告泛型参数的一致性“可能带隔离”；手写接口里的 `DeviceCapability` 没有声明 `SendableMetatype`，加约束也消不掉。三处各以 `DigitizerHIDCapability`、`KeyboardHIDCapability`、`ButtonHIDCapability` 具体调用即可。

**`CoreDeviceInputTransport` 是唯一 `import CoreDevice` 的文件，用 `@preconcurrency internal import`。**
CoreDevice 的类型对 Swift 6 而言不是 `Sendable`；`@preconcurrency` 压掉这些诊断，`internal import` 不让 CoreDevice 进入公开 API。能力实现按需取得并缓存在 actor 里。

**`devicectl` 直接调框架里的那份，结果写文件。**
`xcrun devicectl` 是 Xcode 的 zsh 包装脚本，写死了期望的 CoreDevice 版本（Xcode 27.2 是 651.32），与已装版本不符（装过 27.3 beta 后是 689.2）时每次都先跑 `xcodebuild -runFirstLaunch`。直接运行 `CoreDevice.framework/Versions/A/Resources/bin/devicectl` 可避开，且与链接的框架同一版本。JSON 用 `--json-output <临时文件>` 而不是管道：设备列表超过管道缓冲区，devicectl 会卡在写满的管道上。解码只读 `properties` 字典，devicectl 689.2 已把 `hardwareProperties`、`deviceProperties`、`connectionProperties` 标为废弃。

**“已连接”指隧道，不指数据线；会话自己连接设备。**
CoreDevice 报告的 `connected` 只表示它此刻有一条到设备的隧道。隧道在 devicectl 或 CoreDevice 客户端需要时建立，空闲一段时间后关闭；插着线的 iPhone 空闲时报 `disconnected`（`devicectl list devices` 的文本输出显示为 “available (paired)”）。`transportType` 是上一条隧道走的方式，不是插线状态：同一台插着线的 iPhone 实测既出现过 `wired`，也出现过 `localNetwork`。所以 `DeviceResolver` 不要求 `connected`：给了标识就按标识匹配；没给时在“已连接或上次经数据线连接”的真机里挑唯一一台，这只是线索，挑不中时提示调用方指明设备。字段因此命名为 `wasLastConnectedByCable`（最初叫 `isAttachedByCable`，夸大了含义）。`CoreDeviceInputTransport` 拿到 `RemoteDevice` 后先调 `connect()` 建立隧道。会话建立时也不再检查能力清单，因为 CoreDevice 只在隧道建立时才列出远程 HID 能力；真的不可用时，第一个动作报 `inputUnavailable`。这个问题是真机冒烟时发现的：不带 `--device` 的命令在设备空闲时报“没有已连接的真机”。

**每个能力取到后都先等 0.5 秒再发，第一个也不例外。**
这条规矩分两次定下。第一次（2026-11-26）只针对第一个之后取到的能力：设备会丢掉一个能力刚取到就发出的第一组事件，除非它是这条连接上第一个取到的能力；调用照样成功返回，没有任何报错。2026-11-26 在 iOS 27.2.1 的 iPhone 11 上用 `device-use run` 发现：“Home → 滑动”“Esc → 滑动”里的滑动没送达，只预取触摸能力时之后的第一次 Home 也没送达；隔开 0.5 秒就都送达。复现命令（从桌面第一页开始，修复前截图仍在第一页，修复后在第二页）：

```sh
printf 'button home\nwait 1\nswipe 700 900 100 900\n' | device-use run --device <udid>
```

当时 `CapabilityLookupSettling` 记下这是连接上第几次取能力，第一次不等、之后每次等 0.5 秒；没有选择建会话时一次取齐（取键盘能力要约 0.5 秒，每条命令都要多付；只预取触摸能力又让后取到的按键丢事件）。

第二次（2026-12-17）把第一个能力也算进来。FormMaster 的真机验收（iPhone 11，iOS 27.2.1，0.10.0）一天里两次遇到：几百条命令之后，触摸全部无效但照样报成功，按键与截图正常，拔插数据线无效，只有重启手机能恢复。经 pymobiledevice3 导出手机日志查明：

- 每取一次能力，CoreDevice 就向设备上的 `com.apple.coredevice.hid.indigo`（或 `hid.universalhid`）建一个新 socket，设备上的 `dtuhidd` 为它开一个会话：按固定顺序建五个虚拟 HID 服务（`mainScreenButtons`、`avpCustom`、`mainKeyboard`、`mainTouchscreen`、`touchscreenGesture`），发来的事件先排队，等 `backboardd` 接管（日志 “Device opened, dispatched N pending events”）才送出；会话结束（“Resetting gesture state then canceling”）时没送出的就丢掉。
- 每个会话还会向 `backboardd` 开一条 `type:Administrative` 的 IOHIDEventSystem 连接（“Activated admin HIDEventSystemClient matching HIDUniversalControlVirtualServiceKey”），会话结束时不关：`dtuhidd` 那次启动以来 113 次新增、0 次移除。这是 `dtuhidd` 的问题，不是本库能修的。
- `backboardd` 每加一个服务都要通知所有这些连接，每个会话收到的通知数按每次会话 4 条线性增长，`mainTouchscreen` 被接管的延迟随之变长：`dtuhidd` 刚启动时 36 ms，第 109 次会话 152 ms，约每多一条连接 1 ms。单条 `tap` 的会话在设备上只持续约 145 ms（取能力、点按、barrier、100 ms 稳定时间），延迟一超过它，触控屏还没被接管会话就结束了（日志里 18 次会话的 `mainTouchscreen` 从没打开过），`backboardd` 只看到收尾时的抬起（“didn't see a previous touch down … skipping event”）。按键服务排第一、键盘排第三，所以触摸先失效。
- 结束 `dtuhidd`（`devicectl device process signal --pid <pid> --signal SIGTERM`）后，设备在下一次连接时重新拉起它，泄漏清零：经用户同意实测，结束后第一次点按就打开了 Safari。

所以现在 `CapabilityLookupSettling.settleDuration` 是每个能力取到后都等的 0.5 秒，`CoreDeviceInputTransport` 取到能力就等，不再计数。它让延迟在约 450 次会话之内不影响送达和手势节奏；超过之后事件仍排队、接管后一次送出，手势会走样，再往后又会丢。代价是每条发输入的单条命令多 0.5 秒（约 1.0 秒变约 1.5 秒），`run` 与复用的会话每种输入只付一次。真正的解法是让命令共用一条连接，另写常驻进程的提案。

**每个动作都以 barrier 加等待结束。**
模拟器里的 `dtuhidd` 在宿主连接断开时会丢掉尚未消费的事件（sim-use 记录过，见其仓库 `docs/ai/001-daemon-and-hid-lifecycle/001-dtuhidd-short-lived-clients.md`）。真机侧推测相同，所以每个动作最后发 barrier 并等 `settleDuration`，命令行进程才能发完就退。

**每个输入子命令同时是一个脚本步骤。**
九个输入子命令都遵循 `InputStep`（`Sources/DeviceUseCommand/InputStep.swift`）：动作写在 `perform(on: InputSession)` 里，`run()` 只调 `performInput(self)` 建会话、执行、输出。`device-use run` 的每一行解析成同一批子命令的实例，再在同一个会话上调 `perform(on:)`，所以单条命令和脚本行发出的输入一模一样，参数、默认值和校验也只有一份。

**脚本行用另一个根命令解析。**
`ScriptStepParser` 是一个只挂着九个输入命令加 `WaitStep` 的 `ParsableCommand`，从不运行，只用它的 `parseAsRoot(_:)` 解析拆好的词：`devices`、`run`、`help` 不在其中，自然解析不出来；而 `--help` / `-h` 不抛错，会解析成 ArgumentParser 内部的帮助命令，`InputScript` 把“既不是 `InputStep` 也不是 `WaitStep`”的结果当作帮助请求报错。拆词由自写的 `ScriptTokenizer` 按 POSIX 规则做、不做展开，不交给 `/bin/sh`，以免 `$`、`*` 被改掉。

**步骤名列表不用 key path。**
`InputScript.stepNames` 写成 `subcommands.compactMap { stepType in stepType.configuration.commandName }`。用 key path `\.configuration.commandName` 时，Swift 6.4.2 在 SILGen 里崩溃（根类型是元类型存在类型 `any ParsableCommand.Type`），代码里留了注释。

**`run` 的输出经 `OutputStreams`。**
`run` 每完成一步就打印一行进度；`print` 在标准输出是管道时整块缓冲，agent 会在最后才一起看到。`OutputStreams.process` 用 `FileHandle` 直接写，不经缓冲；测试换成记录行的实现。`RunCommand.execute(scriptText:startSession:clock:streams:)` 收下会话工厂、时钟和输出流，整个 `run` 因此能在记录会话上测，不连设备。

**`devicectl` 自己的输出选项插在 `--` 之前。**
`device process launch` 把第一个 `--` 之后的词都交给 App。原先 `runInstalledDevicectl` 把 `--quiet --json-output <file>` 一律追加在末尾，带启动参数的 `launch` 会把它们当成 App 的参数、`devicectl` 也拿不到 JSON 输出位置。现在由 `DevicectlClient.arguments(_:writingJSONTo:)` 插在第一个 `--` 之前，有单元测试锁住。

**`install` 的 bundle ID 读自 `.app` 的 `Info.plist`，不读 `devicectl` 的结果。**
`devicectl device install app` 的结果字段没有核实过；`ApplicationBundle.bundleIdentifier(ofApplicationAt:)` 在连接之前读 `CFBundleIdentifier`，顺带判断路径是不是 App 包，库与命令行共用。`launch` 失败时才查一次 `info apps --bundle-id`，用来区分“没装”（`applicationNotFound`）和别的失败，成功路径不多调一次 `devicectl`。

**`terminate` 按安装位置找进程。**
`devicectl` 只能按 pid 结束进程，而进程列表只有可执行文件的 URL。`terminateApplication` 先用 `info apps --include-all-apps --bundle-id` 取 App 的 `url`，再在 `info processes` 里留下 `executable` 在这个包内的进程，逐个发 SIGTERM。比较前两边都去掉 `file:///private/` 里的 `/private`、补上结尾的 `/`，所以 `My%20App.app/` 不会误中 `My%20App.application/`；两边的百分号编码一致（2026-11-26 在 iPhone 11 上对照过 `info apps` 与 `info processes` 的真实输出）。App 扩展的进程也在包内，一并结束。

**读界面不经 XCTest：`remoted` 只为 Xcode 开这条通道。**
Xcode 27 的设备交互经 XCUIAutomation 的远程自动化读界面、设方向（`XCUIEnableRemoteAutomationNoTests` → `XCUIRemoteDeviceManager` → `enableAutomationMode:` → `snapshotForDeviceInteractionOrError:`，再经 CoreDevice 的 `createServiceSocket` 连设备上的 `com.apple.dt.testmanagerd.remote.automation`）。2026-11-26 的探针在独立进程里照做：XCTest 加载与启用都成功，但建 socket 时 CoreDevice 把请求转给 CoreDeviceService，`remoted` 记录 “Client lacks privilege to interact with service with name com.apple.dt.testmanagerd.remote.automation”，返回 POSIX 83。Xcode 带着 Apple 私有的测试权限（`com.apple.private.dt.xctest.interaction-client` 等），第三方签名的程序声明不了这类权限，本库也不去绕开。细节与调用签名记在配套提案的“探针结果”；探针源码不进仓库。

**方向走 `devicectl device orientation`。**
同一次探针里，CoreDeviceService 列出真机的开发者磁盘映像提供 `com.apple.coredevice.feature.remote.devicecontrol.orientation`。逆向时以为它只在模拟器插件里，实测 `orientation set` 在 iPhone 11 上 0.29 秒生效，`get` 读回设置的值（读到的是设置的方向，不是传感器的方向）。所以 `DeviceOrientation` 的原始值直接用 `devicectl` 的方向名。

**换算坐标用的界面方向取显示器的 `currentOrientation`，不取设备方向。**
`devicectl device info displays` 的主显示器有 `currentOrientation`（`rot0`、`rot90`、`rot180`、`rot270`），会话建立时 `ScreenGeometry.init?(_:)` 已经把它解析成 `rotationFromNativeOrientation`。它跟着界面转：横屏坐标的真机核实里，Safari 在 `landscape-left` 时为 `rot270`、`landscape-right` 时为 `rot90`，设回竖屏为 `rot0`；主屏幕上设 `landscape-left` 仍是 `rot0`、截图也是竖的。同一份输出里的设备方向字段（`currentDeviceOrientation`、`currentDeviceNonFlatOrientation`）跟着设备转，App 不转时与界面不一致，平放时是 `faceUp`，不能用。`ScreenOrientation.init?(rotationFromNativeOrientation:)` 做对应：0 → `portrait`、90 → `landscapeRight`、270 → `landscapeLeft`（真机核实），180 → `portraitUpsideDown`（按几何推得，没有 iPad 核实），其他角度为 `nil`。`InputSession.screenOrientationAtStart` 用会话建立时的值（不认识的角度退回 `.portrait`），`screenOrientation` 每次重读（约 0.3 秒，不认识的角度抛 `devicectlFailed`）。`ScreenLocation` 仍是显式方向、默认 `.portrait`：它是纯值，构造时没有会话，自动判断只在命令行做。

**字段比截图先跟上转屏，所以自己截图的命令要对照横竖。**
提案前期的小实验（iPhone 11，iOS 27.2.1，前台 Safari）：`devicectl device orientation set` 返回后约 0.6 秒的第一次读取，`currentOrientation` 已是目标值且此后稳定；截图要慢一些，切回竖屏后立刻截的图仍是 1792 × 828，约 1 秒时截的都已跟上。因此 `InputSession.readTextOnScreenInInterfaceOrientation(languages:)`（`package` 级，`tap --text`、`find-text` 与粘贴确认框共用）先截图、再读方向，横竖对不上就在会话时钟上等 1 秒（`interfaceTurnRetryDelay`）重截、重读一次，仍对不上抛 `locationOutOfBounds`（“The interface is turning …”）；先对照再识别，重试不白做一次识别。坐标命令不截图；`run` 与常驻进程经 `@TaskLocal` 的 `InputStepContext.readsScreenOrientationFreshly` 让每个 `auto` 坐标步骤在执行前读 `screenOrientation`（常驻进程的会话跨命令保留，建立时读到的方向可能已经过时），命令自己执行时直接用 `screenOrientationAtStart`，`perform(on:)` 的签名不变。脚本里的 `screenshot` 步骤不读方向：它走 `perform(on:)`，结果（`StepResult`）没有方向字段；单条 `screenshot` 走 `report(on:)`：自己执行时 `--json` 的 `orientation` 用 `screenOrientationAtStart`，是命令开始时的方向；在常驻进程里只在 `--json` 时于截图后读一次，读失败就不给，不让已经存好的截图报失败。转屏后约 1 秒内两者都可能与截图横竖不一致。

**文字识别用 Vision 的 `RecognizeTextRequest`，`.accurate`，中文在前。**
`VisionTextRecognizer` 是识别的唯一实现，默认语言顺序 `zh-Hans, zh-Hant, ja-JP, ko-KR, en-US`（`TextRecognitionLanguages.standard`）。提案阶段拿真机截图做的小实验定下这几条：英文排在前面时中文几乎认不出；开自动语言检测会把中英混排认错；`.fast` 级别几乎认不出界面上的字。Vision 给的框是图片的比例，用原图尺寸换算回像素（`toImageCoordinates(_:origin: .upperLeft)`），所以放大与否不影响坐标。结果按阅读顺序排（`sortedInReadingOrder()`）：两行中心的垂直距离小于较矮那行高度的一半就算同一行、按 x 排，否则按 y 排。

**截图短边小于 1000 像素时先放大 2 倍。**
@2x 的 iPhone 11（828 × 1792）上，Vision 会把“播客”这类短的中文标签认错或给很低的置信度，放大 2 倍后都对了。阈值 `upscalingThreshold = 1000` 按实验定，只在 @2x 机型上验证过；@3x 机型截图短边超过 1000，不放大，效果待测。

**识别模型会冷启动，而且不止一次。**
系统加载识别模型时一次识别要 27–30 秒（提案实验里最长约一分钟），之后约 0.5 秒。真机验收时发现，不只开机后的第一次，闲置一阵之后也会再冷启动一次（一次 `wait-for-text` 用了 27.6 秒）。库不预热、不缓存：每条命令重新截图识别。常驻进程里 Vision 留在同一个进程，冷启动是否因此少见没有测过。等待循环 `repeatUntilFound` 因此**先完整试一次再看时间**，每次之间隔 250 毫秒、最后一次在到点时开始，所以冷启动不会让 `wait-for-text` 还没读就超时；超时为 0 就只读一次。`waitForText` 遇到多处命中立即报错，再等也不会变成唯一；`waitForTextToDisappear` 把多处命中算作仍在。

**识别器可注入，测试不依赖 Vision 的输出。**
`TextRecognizing` 是包内协议，`InputSession` 的包内初始化器收下它，默认 `VisionTextRecognizer()`；测试用 `RecordingTextRecognizer` 按调用次序返回预设的行。Vision 本身只在 `TextRecognitionTests` 里用 CoreText 现画的中英文图片测，不提交真机截图。`InputSession.readTextOnScreen(languages:)` 是 `package` 级的“截图加识别结果”：`find-text` 与 `tap --text` 都要同时拿到截图（保存、判断横屏、换算）和识别结果，公开 API 因此不必扩大。

**粘贴确认框靠 `dtpasteboardd` 认，按钮按整行匹配。**
确认框的标题在各种语言里都含写入方的名字 `dtpasteboardd`，所以有一行含它就认为框在；允许按钮按已知的五种写法（英、简中、繁中、日、韩）整行匹配，因为每种语言的“不允许粘贴”都包含“允许粘贴”。要点“允许”时总照上文的对照与重试读一次界面方向，按它换算“允许”的位置再点：iPad 倒置时截图仍是竖的，只看截图横竖分不出竖屏与倒置。没有确认框（或不带 `--allow-prompt`）时不读方向，竖屏下没有确认框的粘贴不多花 0.3 秒。多行都是按钮文字、或转屏中 1 秒后仍对不上时报错且什么都不点。看到确认框之后的失败说明都以 “The text was written to the pasteboard and Command-V was sent” 开头，防止调用方重复粘贴。

**原来为空的剪贴板写回成一个空的文字项。**
设备剪贴板为空时，`transfer from` 只打印 “Device pasteboard is empty.”，结果的 `itemCount` 为 0，Mac 上的专用剪贴板不写；`transfer to` 遇到空的 Mac 剪贴板只打印 “Host pasteboard is empty.”、退出码 0、什么都不做。0.10.0 因此报 `restored the pasteboard`，设备上却留着粘贴的文字（2026-12-17 真机验收发现，用一个从没写过的命名设备剪贴板复现了 `itemCount: 0`）。`DevicectlClient.transferPasteboardToHost` 现在返回 `itemCount`（`devicectl` 不说时为 `nil`，按非空处理），为 0 时 `InputSession` 的三处写回（正常写回、写入或 Command-V 失败后的写回、取消时的尽力写回）都改走 `emptyPasteboard(ofDevice:)`，即 `pasteboard copy` 写入空的标准输入。devicectl 删不掉全部项目，这样留下一个 0 字节、三种文字类型的项目，粘贴出来什么都没有；`PasteOutcome.pasteboardWasEmpty` 与命令行的 `pasteboardWasEmpty`、`emptied the pasteboard again` 照实说明。写回的内容在 App 看来来自 `dtpasteboardd`：同一次验收里，恢复后在设置的搜索框手动粘贴照样弹确认框。

**数值选项后面的负数按值读。**
ArgumentParser 默认把以 `-` 开头的词当选项，`rotate --radians -0.5` 报 “Missing value for '--radians <radians>'”，逆时针只能写成 `--radians=-0.5`；`--screenshot-delay -1` 也因此报缺值，而不是“必须是零或正数”。命令行的 13 个数值选项都改为 `parsing: .unconditional`，紧跟的词一律当值读，再由各自的校验报错。

**恢复剪贴板走 `devicectl device pasteboard transfer`，不加私有接口。**
提案阶段先看了私有接口：私有的 `PasteboardSnapshot` 能做完整快照，但 `devicectl` 的 `pasteboard transfer from|to --data-policy all-resolved --host-pasteboard <name>` 已经公开了同一能力，写到一个专用名字的 Mac 剪贴板即可，不必为它再扩桩接口。`SavedPasteboard` 给出名字 `com.mxiris.device-use.saved-pasteboard.<UUID>`，从不碰 Mac 的通用剪贴板；用完调 `NSPasteboard.releaseGlobally()` 把它从 Mac 的剪贴板服务里删掉，写在 `defer` 里，正常返回、抛错与 Task 取消时都会释放；命令行进程被 Ctrl-C 直接杀掉时 `defer` 不执行，那个专用剪贴板会留在 Mac 的剪贴板服务里直到注销，设备剪贴板里留着粘贴的文字。粘贴的文字本身含 `dtpasteboardd` 时，它也会出现在屏幕上，这时还要看到“允许”按钮那一行才算有确认框。`DeviceUse` 因此直接 import AppKit。写回前等 0.3 秒，让 App 先读到粘贴的文字（没有信号能说明 App 何时读完）；确认框还在时不写回，因为 App 还没读剪贴板，这时写回会让它粘进旧内容；同样的原因，恢复时第一次读屏没看到框，就再等 0.5 秒读第二次，两次都没有才写回（只带 `.allowingPrompt` 时仍只读一次）。写入剪贴板或发 Command-V 失败时文字没有粘出去，先用存档写回再抛出原错误码，说明写明剪贴板是否已恢复。存档、读屏、写回三处失败各有说明，写明剪贴板此刻是什么。

**判定画面静止用两道门槛，每张都和静止期的第一张比。**
`ScreenshotPixels` 把截图解码成 8 位 sRGB RGBA（真机截图是 16 位 PNG），`difference(from:within:channelTolerance:)` 数出任一通道差超过容差的像素与它们的外接矩形。`InputSession.waitForStableScreen(for:timeout:in:)` 用容差 2/255，变化像素超过整张截图的 0.03% 才算画面在变；门槛按整张截图算、与 `region` 大小无关，用整数比较（`changed × 10_000 > total × 3`），免得浮点把 24/80000 舍成超过。两个数都是 2026-12-16 在 iPhone 11 上量出来的：光标闪烁约 0.012%、时钟跳字约 0.013%，毛玻璃的帧间噪声最多 144/65535，不到 8 位的一个色阶。和静止期的第一张比而不是和上一张比，缓慢的渐变才会累积成变化。截图尺寸变了（界面转向）算整屏变化。两张截图之间至少隔 0.25 秒：真机上截一张本来就要 0.55 到 0.9 秒，这条只在截图更快时生效，也让测试里不花时间的截图替身能推进 `ImmediateClock`。所有时间都按截图开始拍的时刻取：静止期从第一张开始拍时算起，晚 `for` 以上开始拍的一张仍相同才算静止够了，超时也看截图开始拍的时刻。两次审查各纠正过一次：从第一张拍完才开始算，会让 `--timeout` 等于 `--for` 时静止的画面也超时；起点按开始拍、终点按拍完，核验到的静止又比 `--for` 少一张截图的时间。测试用 `ImmediateClock.advance(by:)` 让每张截图耗时 0.55 秒来覆盖这两种情况。

**裁剪只在包内。**
`Screenshot` 的文档承诺“它的像素就是坐标”，裁过的图不再满足，所以 `Screenshot.cropped(to:)` 是 `package` 级，只给命令行的 `screenshot --region` 用；它用 ImageIO 的 `CGImage.cropping(to:)`，保留 16 位与色彩空间，不缩放。命令行的 JSON 把区域放在结果顶层的 `region` 键：`screenshot` 命令的结果本来就没有截图记录，加一份会让人读输出多一句重复的话。

**逐步截图复用那一行自己的截图。**
`ScriptRunner` 在每步之后存 `line-<N>.png`：那一行自己存了整张截图（`--screenshot`，或经 `performAsScriptLine(on:)` 交回的 `screenshot`、`find-text --screenshot`、`wait-for-stable-screen --screenshot` 存的图）就复制那个文件，否则发输入的步骤（`screenshotAfterInput` 不为 `nil` 的那些）等 0.5 秒再截，只读屏幕的步骤立刻截。逐步截图失败包成 `ScreenshotAfterInputFailure`，沿用“这一步已经做了、不要重发”的说法；`inputWasSent` 只对发输入的步骤为真，只读屏幕的步骤不报 `inputDelivered`。失败截图在 `run(_:)` 捕获到步骤错误之后立刻截，失败了只记下原因、附进说明，不改原错误码；会话没建起来时根本走不到这里，所以连接失败不截图。

**命令交给常驻进程执行，整条命令行转过去。**
客户端在自己的进程里解析参数（用法错误照旧在本地报出，不拉起常驻进程），再把参数、当前目录与要读的标准输入经 Unix socket 发过去，一行一个 JSON；常驻进程按同一个根命令重新解析（相对路径按客户端的目录检查），在设备的会话上执行，把输出逐行、最后是退出码传回。只转发输入事件也能避开泄漏，但每条命令仍要约 0.5 秒查设备和屏幕，所以转整条命令。走常驻进程的是 `run` 与所有 `InputStep`；`devices`、`daemon`、帮助与版本留在本地。`DEVICE_USE_NO_DAEMON` 非空且不是 `0` 时全部留在本地。

**连接失效就换进程，不在进程里重建会话。**
CoreDevice 的 `RemoteDevice` 把每种能力的实现缓存到进程结束：`dtuhidd` 重启后，在同一进程里新建 `InputSession`，Mac 侧日志是 “Returning cached implementation (CoreDevice.IndigoHIDDigitizer)”，拿回的还是那条死连接，触摸照样被丢（2026-12-17 真机验收）。所以 `DeviceSessionPool` 发现失效只把那台设备标成失效，`DaemonRunResult` 告诉服务端答完（`finishedNeedingRestart`）或拒收（`declinedNeedingRestart`，客户端自己执行）之后退出，下一条命令拉起新进程。这与 sim-use 处理失效模拟器的办法相同。

**`dtuhidd` 退出要自己发现：发输入前核对它的进程号。**
`dtuhidd` 退出后，持有的连接照样接受事件、不报错（逆向：`HIDXPCService` 只有 `_connection` 和 `_featureIdentifier`，`Mercury.RemoteXPCPeerConnection` 的错误只经 `setEventHandler` 报出，CoreDevice 没有转给调用方）。所以会话建立时经 `devicectl device info processes` 记下 `dtuhidd` 的进程号（约 0.43 秒），之后发输入的请求距上次核对满 30 秒就再读一次，变了或读不出都按失效处理。只读屏幕的命令不核对。拔插数据线不算失效：隧道迁到网络上，连接照常可用。

**每个可执行文件一个常驻进程，文件放 `/tmp/device-use-<uid>/`。**
身份是版本、解析符号链接后的路径、修改时间三者的 SHA-256 前 16 位，重新编译后自然换新进程，旧的空闲 10 分钟后退出；请求里带着身份，对不上就拒收。目录不放 `$TMPDIR`：路径太长会超过 Unix socket 地址的 104 字节。目录权限 0700，是符号链接或属于别的用户就拒绝使用。

**拉起用 `posix_spawn`，加锁防并发拉起。**
连不上时在 `<摘要>.lock` 上非阻塞地反复试 `flock`，拿到后再连一次，仍连不上才清掉残留的 socket 与 pid 文件、拉起自己的 `daemon serve`，每 50 ms 试连一次，最多 5 秒。`POSIX_SPAWN_SETSID` 让它脱离终端；`POSIX_SPAWN_SETSIGDEF` 与 `SETSIGMASK` 把信号恢复成默认，否则从忽略 SIGTERM 的环境（agent 的 shell）拉起的进程连 `daemon stop` 之后的 SIGTERM 都收不到。

**空闲计时把打开着的连接也算作活动。**
只看正在执行的请求时，客户端恰在到期那一刻连上，请求会落进正在退出的进程，报 `resultUnknown`。空闲或换进程退出时，已打开的连接照常作答（新请求一律拒收、客户端自己执行），最多等 5 秒；`daemon stop` 与 SIGTERM 才取消正在执行的命令。时间源可注入，测试手动推进时间，不依赖真实的十分钟。换进程退出时等别的设备上正在执行的命令做完（最多 10 分钟），不在半途取消它们。

**执行前先回 `accepted`，用它区分“没执行”与“结果未知”。**
监听端关闭的瞬间，内核队列里还没被接受的连接会被重置：客户端已把请求写出，随后读到断开，可命令根本没执行。只凭“请求写出后断开”判断会误报 `resultUnknown`。所以常驻进程在通过身份与“正在退出”两道检查、真要执行时先写 `accepted`；客户端在它之前断开就退回本进程执行，之后断开才报 `resultUnknown`。`daemon stop` 取消正在执行的命令时，命令的失败输出同样是 `resultUnknown`（`CommandOutput` 把 `CancellationError` 报成它）；排队中被取消的请求回“拒收”，客户端自己执行。

**连接的描述符在关闭与读源结束之后才关，写有发送超时。**
对端断开时，读源的取消回调原先直接关掉描述符，而被取消的命令之后还会写失败输出和 `finished`：这个号若已被别的连接、截图文件或 `devicectl` 的输出文件复用，内容就写进了那里。现在描述符由 `SocketDescriptor` 持有，`close()` 与读源结束两件事都发生后才关，写与关闭互斥。写设了 10 秒的 `SO_SNDTIMEO`，失败一次后不再写（半行之后不能接着写），被 Ctrl-Z 挂起的客户端不会让一个协作线程永远阻塞。

**收尾中的旧进程另开一个只管状态与停止的 socket。**
换进程时主 socket 一开始就删掉，下一条命令才能马上拉起新进程；可旧进程还要等别的设备上的命令做完（最多 10 分钟），这期间 `daemon status`、`stop` 得找得到它。保留主 socket 不行：新命令会连上它、被拒收、全退回本进程执行。所以收尾期间在 `<摘要>.<进程号>.draining.sock` 上只应答 `status`（`stopping` 为真）与 `stop`，执行请求一律拒收；`DaemonManagement` 按文件名第一个点之前的部分认摘要，两种 socket 一起列。

**已取消的任务开始发输入之前就停。**
`InputSession` 发触摸、按键、硬件按钮之前先 `Task.checkCancellation()`；取能力后那 0.5 秒的等待结束时也查一次（`CapabilityLookupSettling.waitAfterLookup`），取消就不缓存这个能力、不发。否则一个已取消的任务会先落下第一个事件，到下一次等待才发现取消，收尾再抬起，等于真点了一下。在常驻进程里这会发生在排队中被取消、`run` 脚本两步之间、粘贴的几个子步骤之间。

**日志不记屏幕上的文字与粘贴的内容。**
识别与找字的日志只记行数、截图尺寸、耗时与位置，粘贴只记字符数与确认框、恢复的结果，不写识别出的文字和要粘贴的文字：屏幕与剪贴板上可能有用户的私人内容。

## 模块结构

```
Frameworks/
├── CoreDevice.xcframework/              # 桩：.tbd + 手写 .swiftinterface
└── CoreDeviceRequiredSymbols.txt        # 本包引用的 44 个 CoreDevice 修饰名，供脚本核对
Scripts/GenerateCoreDeviceStub.sh        # verify：核对符号；generate：重新生成 .tbd 后核对
Sources/DeviceUse/
├── InputSession.swift                   # 公开入口 actor：手势、按键、键盘、粘贴，送达与失败时的收尾
├── ScreenLocation.swift                 # 三种坐标、坐标所在的截图方向，换算成原生竖屏的 0–1 比例
├── ScreenOrientation.swift              # 能说明屏幕朝向的四个方向（不含平放）
├── ScreenGeometry.swift / DeviceDescription.swift / HardwareButton.swift / KeyboardKey.swift / DeviceUseError.swift
├── Screenshot.swift / DeviceOrientation.swift  # screenshot() 与 orientation 的公开值类型
├── ScreenshotPixels.swift               # 包内：解码成 8 位像素、比较两张截图、按区域裁剪
├── ApplicationBundle.swift              # 从 .app 的 Info.plist 读 bundle ID
├── Gestures/GesturePlanner.swift        # 手势 → 带时间的触点序列（纯计算），含双击、拖动、关键帧
├── Gestures/TouchKeyframe.swift         # touch(through:) 的关键帧
├── TextRecognition/                     # RecognizedText、TextRecognizing 与 Vision 实现（放大、排序）、matching(_:)
├── Pasteboard/SavedPasteboard.swift     # 恢复剪贴板用的专用 Mac 剪贴板：名字与释放
├── Keyboard/TextKeystrokes.swift        # 美式布局字符映射、按键序列（纯计算）
├── Devicectl/                           # devicectl 客户端、JSON 模型、设备匹配；截图、方向、App 命令
└── Transport/                           # InputTransport 协议、CoreDevice 实现、CapabilityLookupSettling（取到能力后的等待）
Sources/DeviceUseCommand/                # device-use 命令行
├── DeviceUseCommandLine.swift           # 根命令与子命令列表
├── InputStep.swift                      # 输入子命令的共同协议，performInput 建会话、执行一步、输出
├── CommandOutput.swift                  # --json 信封、ScriptResult、OutputStreams
├── Options.swift                        # --device / --json / --space / --orientation / --language 等共用选项，TargetArguments（<x> <y> 或 --text）
├── Commands/                            # 各子命令；TextCommands 是 find-text 与 wait-for-text；WaitForStableScreenCommand 等画面静止；RunCommand 读脚本、解析、建一个会话执行
├── Script/                              # ScriptTokenizer 拆词，InputScript 解析校验，ScriptRunner 按序执行
├── CommandRouting.swift / CommandEnvironment.swift   # 命令在哪执行；请求的当前目录、标准输入、失败记录（TaskLocal）
└── Daemon/                              # 常驻进程：DaemonFiles 身份与文件、DaemonProtocol 一行一个 JSON、DaemonSocket、DaemonServer、
                                         # DaemonRequestRunner 执行请求、DeviceSessionPool 每台设备一个会话与排队、DaemonClient 连接与拉起、DaemonManagement
Tests/TestingSupport/                    # ImmediateClock、RecordingInputTransport、RecordingDevicectl、RecordingTextRecognizer、devicectl 样本
```

## 核心算法与数据流

`InputSession` 把每个动作交给纯计算的规划器（`GesturePlanner`、`KeystrokePlanner`）得到带偏移时间的事件表，再按偏移依次 sleep 和发送，最后 barrier 加等待。时钟可注入，测试用 `ImmediateClock` 让 sleep 立即返回并记录时间。触摸坐标统一为原生竖屏方向的 0–1 比例，与 CoreDevice / `dtuhidd` 的约定一致。`ScreenLocation` 带着读坐标的截图方向（`ScreenOrientation`），`ScreenGeometry.normalizedPoint(for:)` 是换算的唯一位置：先按那个方向的截图尺寸（横屏时宽高互换）归一化并检查越界，再转成原生竖屏比例，`landscapeLeft` 为 (1 − v, u)、`landscapeRight` 为 (v, 1 − u)、`portraitUpsideDown` 为 (1 − u, 1 − v)。命令行的 `--orientation` 先解析成 `CoordinateOrientation`（`.automatic` 或 `.fixed(ScreenOrientation)`，默认 `auto`），在 `perform(on:)` 里才按会话定下 `ScreenOrientation`（`ScreenOrientationOption.resolved(on:freshly:)`）；`face-up` / `face-down` 在 `validate()` 里、连接设备之前报用法错误。旋转按屏幕宽高比换算纵向偏移，让两指在像素空间里走圆周。

## 与提案的差异

- `InputTransport`、`CoreDeviceInputTransport`、`DeviceUseError` 提前到第 1 步落地：骨架需要一个真正引用 CoreDevice 的文件来验证编译、链接与运行时加载。
- `ScreenGeometry` 没有 `ScreenOrientation` 类型，改为 `rotationFromNativeOrientation`（度数）。横屏坐标提案后来另加了 `ScreenOrientation`，表示调用方读坐标的截图方向；自动判断界面方向的提案起，`ScreenGeometry.screenOrientation` 由 `rotationFromNativeOrientation` 得到，命令行用它作 `--orientation auto` 的方向（见上文“换算坐标用的界面方向取显示器的 `currentOrientation`”）。
- `KeyModifierFlags` 去掉了 `capsLock`：它是切换键，不是按住生效的修饰键。
- 核对脚本读独立的符号清单 `Frameworks/CoreDeviceRequiredSymbols.txt`，而不是接口里逐条注释。
- 命令行入口文件叫 `DeviceUseCommandLine.swift`，避免类型与模块同名；子命令按类别分文件。
- `DeviceDescription` 多了 `Codable`，用于 `devices --json`。
- 常驻进程：原方案在进程内重建失效的会话，真机验收发现 CoreDevice 在一个进程里只建一次能力实现，改为换进程；`daemon stop` 原写“3 秒后还在应答就发 SIGTERM”，改为按进程号等 5 秒后 SIGKILL；协议加了 `accepted`、收尾中的进程另开 `.draining.sock`。理由见常驻进程提案的决策日志。

## 验证

- 53 个单元测试（`swift test`），覆盖坐标、设备匹配、devicectl 解码（含按真实输出整理的样本）、各手势与按键的事件序列与时间、失败收尾、粘贴顺序、命令行解析与 JSON 输出，以及 `precondition` 的退出测试。
- 真机测试（`DEVICE_USE_TEST_DEVICE`）在 iOS 27.2.1 的 iPhone 11 上通过：建会话约 0.7 秒、列设备。
- 2026-11-20 用 `device-use` 在同一台 iPhone 上做了真机冒烟，逐步截图确认：点击打开时钟、Home 回桌面、左右滑动翻页、搜索框打字（拼音输入法下成为待选拼音，符合预期）、粘贴中文与 emoji（先弹出“想从 dtpasteboardd 粘贴”的系统确认框，点允许后原样上屏）、Command-A 加删除清空输入框、地图里双指放大与旋转。
- 稳定时间：`--settle-duration 0` 下五个进程各打 `12345`，25 个数字全部上屏，说明 barrier 本身已保证送达；默认仍留 100 ms 余量，因为每条命令约 0.95 秒都花在建会话上，这 100 ms 无关紧要。
- `device-use devices` 实测列出本机全部真机并标出可输入的一台。
- `device-use run`（2026-11-26）：命令行测试增至 48 个，全部 92 个测试通过；用编出的二进制确认脚本有错、没有步骤、文件读不到都以退出码 64 结束且不连设备。真机（iPhone 11，有线）上只用触摸的五步脚本全部生效，耗时 3.0 秒，分成五条命令 5.6 秒。加上后取能力的等待之后，Home→滑动、Esc→滑动、滑动→Home→滑动、Home→等 30 秒→滑动逐项截图确认全部送达；单条命令仍约 1.0 秒。

- 截图、方向、App 控制与新手势（2026-11-26）：全部 136 个单元测试通过。真机只读测试在 iPhone 11 上通过：截图尺寸等于屏幕尺寸（828 × 1792），读方向返回六个名字之一。经用户同意，在真机上用 `devicectl` 设横屏再改回竖屏，读回的值与设置的一致。之后经用户同意，在地图 App 里逐步截图确认了 `launch`（返回 pid，`result.process.processIdentifier` 与假设一致）、`double-tap`、两指 `touch`、`drag`（0.2 秒按住，以免地图落下标记点）与 `terminate`（含“没在运行”与“没装”两种情况）。`install` 没有可装的 App，没有验证。
- 横屏坐标（2026-12-15）：全部 163 个单元测试通过，新增四个方向、三种单位的换算与越界，`--orientation` 的解析、拒收平放与脚本行，横屏截图的提示与 JSON 的 `landscape`，以及插件两份清单与文档里最低版本号的一致性。经用户同意，在 iOS 27.2.1 的 iPhone 11 上用 Safari 核实 `landscape-left`、`landscape-right`：截图 1792 × 828 并打印横屏提示，从截图读的坐标带 `--orientation` 点中地址栏。`portrait-upside-down` 没有可用的 iPad，未核实。

- 截图找字（2026-12-15）：`swift test` 全部通过，新增识别（现画的中英文图片、坐标、放大、排序、匹配）、会话里的找字与等待、`find-text`、`tap --text`、`wait-for-text`、粘贴确认框与恢复剪贴板的测试，以及 skill 错误表覆盖每个错误码的检查。经用户同意，在 iOS 27.2.1 的 iPhone 11 上：主屏幕 `find-text` 读出 31 行、18 个 App 名字都在，“设置”在 (126, 1117)；设置 App 里 `launch` → `wait-for-text 通用` → `tap --text 通用` → `wait-for-text 关于本机` → `button home` 的脚本 6.9 秒跑完。Safari 地址栏里 `paste "你好" --allow-prompt --restore-pasteboard` 遇到并点掉确认框，之后剪贴板读回原来的标记文字、类型不变；只写 `--restore-pasteboard` 时确认框还在、不恢复。
- 自动判断界面方向（2026-12-15）：`swift test` 全部通过，新增角度与方向的对应、两种读取方向的方式、`--orientation auto` 的解析与默认、脚本在两步之间转屏、自己截图的命令横竖对照与重试、横屏确认框被点掉、新横屏提示与 `screenshot --json` 的 `orientation`。经用户同意，在 iOS 27.2.1 的 iPhone 11 上用 Safari：`landscape-left` 下不写方向的 `tap 896 68` 点中地址栏；一份 16 步脚本里切到 `landscape-right` 后 `tap 896 68` 与 `tap --text apple.com.cn` 都点中，切回 `portrait` 后 `tap 411 1680` 点中，整份 19.7 秒。
- 等画面静止、截一块、逐步截图（2026-12-16）：`swift test` 全部通过，新增像素比较与裁剪、等待静止、三个命令行功能的测试。经用户同意，在 iOS 27.2.1 的 iPhone 11 上：release 版本在静止的主屏幕上拍三张后返回（当时每张截图 0.85–0.92 秒，共 2.73 秒；debug 版本逐像素比较更慢），光标闪烁时 1.96 秒；秒表走着时报 `screenNotStable`、范围框住跳动的数字，`--region` 避开后 1.87 秒；网页 4.84 秒；`screenshot --region` 与 `run --screenshot-each`、`--screenshot-on-failure` 的产物都核对过。

- 触控失效与剪贴板为空（2026-12-17）：`swift test` 全部通过，新增每种输入都等、原来为空的剪贴板写回成空（正常写回与 Command-V 失败两条路，库与命令行两层，含 `pasteboardWasEmpty`）、13 个数值选项后接负数、`key` 输出修饰键、`type` 拒收时指向 `device-use paste` 的测试。真机上：经用户同意结束 `dtuhidd` 后点按恢复；`itemCount: 0` 与空内容写入先用从没写过的命名设备剪贴板核对。随后 FormMaster 会话用 0.10.1 的 release 版本复核：`dtuhidd` 已有约 60 次会话时，再连续单独执行 150 次 `tap`（每次一个新进程，共 203 秒，没有报错），之后点 Safari 图标一次就打开，单条 `tap` 约 1.34 秒；通用剪贴板为空（`pasteboard info` 为 `Items: 0`）时 `paste --allow-prompt --restore-pasteboard` 输出 `emptied the pasteboard again`，之后剪贴板是一个读出空字符串的文字项。

## 已知降级

- 横屏：命令行不写 `--orientation` 时按显示器报告的界面方向换算；坐标来自界面转向之前的旧截图时仍要调用方写那张图的方向，写错一侧会点到关于屏幕中心对称的位置，不报错。库的 `orientation:` 不自动判断、默认 `.portrait`。`portrait-upside-down` 的换算与 `rot180` 的对应没有在 iPad 上核实。`orientation` 子命令只改变设备报告的方向；跟着转的 App 转过去后，坐标才按新方向换算。
- 方向每读一次约 0.3 秒：`run` 里每个 `auto` 坐标步骤、`tap --text` 与 `find-text`（`auto` 时）、遇到确认框要点“允许”的 `paste --allow-prompt` 各多这么多；转屏后约 1 秒内截图可能还没跟上字段，自己截图的命令等 1 秒重试一次，仍对不上就报 `locationOutOfBounds`。坐标命令不对照截图：界面刚转完就用旧截图上的坐标，会按新方向换算。
- `install` 没有在真机上装过 App 核实；`launch` 的返回字段已在真机上核实。
- 粘贴可能被系统的粘贴确认框拦住；默认不处理，带 `.allowingPrompt` / `--allow-prompt` 才识别并点允许。Command-V 之后 0.5 秒读一次屏，更晚弹出的框会被当作没有；带 `.restoringPasteboard` 时没看到框会再隔 0.5 秒读第二次，晚于第二次读屏才弹出的框仍会漏判，这时剪贴板已写回，点“允许”会粘进原来的内容。
- 恢复剪贴板只用文字内容在真机上核实过：图片等多类型、多项目内容，机密类型（密码）是否完整传输，都没有核实。恢复后的内容来源是 `dtpasteboardd`，用户再粘贴时会再弹确认框；原来为空的剪贴板恢复后留着一个空的文字项。不带 `--allow-prompt` 而确认框还在时不恢复，设备剪贴板里留着粘贴的文字。
- 截图找字：识别模型冷启动（开机后第一次，以及闲置一阵后）时一次要 27–30 秒；主屏幕图标下的 App 名字不响应点按，`tap --text` 点了没反应；只在 @2x 的 iPhone 11 上实测过。
- 等画面静止：静止的画面要拍三张，release 版本约 1.7–2.7 秒，debug 版本逐像素比较慢得多；两道门槛只在 @2x 的 iPhone 11 上量过；只看“一段时间没变”，加载图标先停、内容后到时会早早返回。
- 设备上的 `dtuhidd` 每个会话泄漏一条到 `backboardd` 的管理连接，触控屏被接管的延迟随会话数线性增长。每种输入第一次用时等 0.5 秒，只能把触摸丢失推迟到约 450 次会话之后；那之前手势节奏就会开始走样。命令行经常驻进程共用会话，整个工作过程只开两三个会话；库的调用方每新建一个 `InputSession` 仍开一个。恢复要结束 `dtuhidd` 或重启设备，库不自动做（它也会结束 Xcode Device Hub 的会话）。
- 常驻进程最多每 30 秒核对一次 `dtuhidd` 的进程号：两次核对之间 `dtuhidd` 重启后发的触摸会被丢掉、不报错；自己结束过 `dtuhidd` 或重启过设备，下一条命令之前先 `device-use daemon stop`。CoreDevice 不报告连接失效，核对是唯一的办法。
- 建立会话偶尔在 devicectl 里失败（“tunnel connection failed” / “disconnected immediately after connecting”），收尾验证时 9 次里 2 次；用原始 devicectl 间隔调用、在会话进程退出后不同时刻调用都没能复现，原因未明。库不做自动重试，按 `devicectlFailed` 报给调用方。
- CoreDevice 某个符号被 Xcode 更新删掉时，进程启动即因 dyld 找不到符号而退出，不会静默出错；先跑 `Scripts/GenerateCoreDeviceStub.sh verify`。

## 后续工作

- 在 iPad 上核实 `rot180` 与 `portrait-upside-down` 的换算：手边有 iPad 时补做。
- 读界面：XCTest 远程自动化走不通（见上文），可行的路是设备上的 UI 测试 runner App（由 `xcodebuild test-without-building` 启动），或核实无障碍审计通道对非 Xcode 进程开放到什么程度；各写一份提案。
- 查清偶发的隧道建立失败：先造出能稳定复现的命令，再判断是否与本库主动调用 `RemoteDevice.connect()` 有关。
- Wi‑Fi 连接的设备、模拟器（同一套 CoreDevice 能力）、iPad 指针。
- 按文字偏移点击（如 `tap --text 设置 --offset 0,-90`），用来点主屏幕名字上方的图标；按序号挑选多处命中（`--index`）；@3x 机型上是否也要放大。

## 延伸阅读

- [配套提案](../Evolutions/0001-physical-device-input.md)
- [使用指南](../Guides/CommandLineUsage.md)
- [术语表](../Glossary.md)
