# 0009 - 截图找字：按文字定位、点击与等待，并据此处理粘贴确认框、恢复剪贴板

- **状态**: Implemented
- **作者**: JH
- **创建日期**: 2026-12-15
- **最后更新**: 2026-12-15
- **所属愿景**: 无
- **关联提案**: [0004 device-input 补齐截图、转方向、更多手势与 App 控制](0004-self-contained-device-control.md)（读界面走不通的探针结论）；依赖同批起草的 [横屏坐标换算](0006-landscape-coordinates.md)（`ScreenOrientation`）；另见 [动作后顺手截图](0007-screenshot-after-input.md)、[打开 URL 与卸载 App](0008-open-url-and-uninstall.md)
- **实现分支 / PR**: `feature/screen-text-recognition`
- **配套文档**: [使用指南](../Guides/CommandLineUsage.md)“截图找字”一节与粘贴、`run` 两节、[实现说明](../Internal/CoreDeviceBinding.md)、[术语表](../Glossary.md)“截图找字（text recognition）”
- **网页版**: 同目录同名的 `.html`

## 摘要

device-use 用 macOS 的 Vision 框架识别截图上的文字：`find-text` 列出屏幕上的文字和位置，`tap`、`double-tap`、`long-press` 可以写 `--text "设置"` 直接点文字，`wait-for-text` 等某段文字出现或消失（脚本里同样可用）。`paste` 加两个可选项：`--allow-prompt` 认出“允许粘贴”确认框并点掉，`--restore-pasteboard` 粘贴前存下设备剪贴板、粘贴后原样写回。库加上对应的识别与等待 API。

## 动机

- **点哪里只能看图估。** device-use 读不了界面层级（0004 的探针证实 Xcode 读界面的通道不对第三方进程开放），agent 只能从截图估坐标。skill 记着一次在缩小图上估坐标、把对话框按钮点偏了约 100 像素的事故；新机型截图更大（iPhone 16 Pro 1206 × 2622），模型看到的往往是缩小后的图，估出的坐标按比例偏。
- **脚本不能等界面。** `run` 只能用固定的 `wait` 猜加载要多久（0003 的非目标：脚本不读屏幕），猜短了后面全错，猜长了白等；skill 因此让 agent 在不确定处把脚本拆开、中间截图。
- **粘贴有两处手工活。** 每次 `paste` 后都要截图看有没有“允许粘贴”确认框、有就自己算坐标点掉（`SKILL.md` 第 4 节）；粘贴还会覆盖设备主人的剪贴板，skill 只能叮嘱“不必要别粘贴”。

## 前期调研

- **现状代码**
  - `Sources/DeviceUse/InputSession.swift`：`screenshot()` 经 devicectl 截全分辨率 PNG；`paste(_:)` 先 `devicectl.copyToPasteboard` 再发 Command-V。
  - `Sources/DeviceUseCommand/Options.swift`：`LocationArguments` 的 `x`、`y` 是必填位置参数，`tap`、`double-tap`、`long-press`、`pinch`、`rotate` 共用。
  - `Sources/DeviceUse/DeviceUseError.swift`：错误码是 struct 加静态成员，注明会新增、不要穷举。
  - `Package.swift`：`platforms: [.macOS(.v15)]`，Vision 的 Swift API `RecognizeTextRequest` 自 macOS 15 可用。
- **Vision 文字识别**：`RecognizeTextRequest`（Swift 原生接口），`recognitionLevel` 有 `.accurate` 与 `.fast`，`recognitionLanguages` 是有序的 `[Locale.Language]`，结果是带 `boundingBox`（归一化、原点在左下）与 `topCandidates(_:)` 的 `RecognizedTextObservation`；`boundingBox.toImageCoordinates(_:origin:)` 换成像素。
- **小实验：Vision 能不能认准 iOS 界面上的中英文，要多久** —— 做法：经用户同意在 iPhone 11（iOS 27.2.1，828 × 1792）上截一张主屏幕（不发输入），用最小的 Swift 程序按不同设置识别；结论：
  - 只设英文（默认）时中文全部认不出，31 处文字只得到 13 处、大多是乱码；
  - 语言顺序要中文在前：`zh-Hans, zh-Hant, ja-JP, ko-KR, en-US` 认出 31 处，App 名称全对，“FaceTime通话”“App Store”这类中英混排也对；`en-US, zh-Hans` 反而只有 13 处；`automaticallyDetectsLanguage` 认出 31 处，但把“FaceTime通话”认成“FaceTime i E”；
  - `.fast` 只认出 2 处，不可用；
  - 原图上“播客”被认成“描各”（置信度 0.3）；放大 2 倍后认对、“设置”的置信度从 0.5 升到 1.0，但多出“1124”“00”等几处杂字；
  - 中心点坐标与图上文字的位置一致（“设置”(126, 1117)、“App Store”(509, 1115)）；
  - 耗时：每次 0.31–0.52 秒；**进程第一次识别用了 59 秒**（之后新起的进程都不到 0.6 秒），推测是系统第一次加载识别模型。
  - 证据：`./ocr screen-1.png accurate zh-Hans,zh-Hant,ja-JP,ko-KR,en-US` → `31 observations in 0.416786875 seconds`；第一次 `./ocr screen-1.png accurate` → `14 observations in 59.27773920799999 seconds`。实验在 `/tmp/spikes/vision-ocr/`，与项目代码无关，没有开分支。
- **“允许粘贴”确认框**：标题是““<App>”想从“dtpasteboardd”粘贴”，按钮“允许粘贴”与“不允许粘贴”（使用指南“粘贴可能先弹出系统的粘贴确认框”；英文界面是 “Allow Paste” / “Don't Allow Paste”，见 skill 第 4 节）。`dtpasteboardd` 是 devicectl 写剪贴板经过的服务名，不随语言变化，可以用来认出这个框。繁中、日、韩的按钮文字【推测】为“允許貼上”“ペーストを許可”“붙여넣기 허용”，没有在真机上看到过。
- **剪贴板的保存与恢复**
  - 私有接口（用户要求先查）：CoreDevice 689.2 的 `PasteboardProtocol` 有 `snapshot(ofPasteboardNamed:dataPolicy:)` 与 `write(_:toPasteboardNamed:)`；快照类型 `CoreDeviceUtilities.PasteboardSnapshot` 含全部 `items`，每项有按顺序的 `types` 与每种类型的数据，另有 `changeCount` 等元数据（`/Volumes/RE/CoreDevice/689.2/CoreDeviceUtilities/SwiftInterfaces/CoreDeviceUtilities.swiftinterface` 第 13903–14090 行）。它的修饰名模块是 `CoreDeviceUtilities`（`nm` 见 `_$s19CoreDeviceUtilities18PasteboardSnapshotVN`），与现有桩里声明在 `CoreDevice` 下的 HID 类型不同，直接调用要再加一个桩模块。
  - **`devicectl` 已经公开了同一能力**：`devicectl device pasteboard transfer from` 把设备剪贴板的全部项目与类型写到 Mac 上的一个剪贴板，`transfer to` 反向写回；两者都有 `--host-pasteboard <name>`（默认 `general`）与 `--data-policy all-resolved`（立即取全部数据），帮助原文 “All items and their associated types are transferred”。写到一个专用名字的 Mac 剪贴板，就不碰 Mac 自己的剪贴板。所以不需要私有接口。
  - `devicectl device pasteboard paste` 一次只能读一种类型的一项，`copy` 的多个 `--file` 只能共用一个 `--type`，用它们恢复会丢掉图片与多项内容——这是最初判断“恢复不全”的原因。
  - 没有办法知道 App 什么时候读了剪贴板：`changeCount` 只在写入时变，读不会变。弹出确认框时 App 要等用户点“允许”才读，此时先恢复会让 App 粘进旧内容。
  - 【推测】CoreDevice 有 `restrictedTransmissionTypes`、`confidentialTransmissionTypes` 与默认值 `pasteboardSyncConfidentialItems`，标为机密的内容（如密码管理器复制的密码）可能不被传输；恢复后的内容来源变成 `dtpasteboardd`，设备主人之后在别的 App 里粘贴可能也会看到确认框。都在 C2 核实。

## 提议方案

### 识别

- 截一张全分辨率截图，用 Vision 按行识别，`recognitionLevel` 用 `.accurate`。默认语言顺序 `zh-Hans, zh-Hant, ja-JP, ko-KR, en-US`；命令行可用 `--language`（可重复）换掉整个列表，库里是参数。
- 截图短边小于 1000 像素时（iPhone 11 这类 @2x 机型），先放大 2 倍再识别，坐标再换回原图像素。这是按实验定的经验值，@3x 机型上的效果在验收时看。
- 每行结果有文字、置信度和在截图上的像素矩形，按从上到下、从左到右排序。

### 匹配

- 比较前两边都去掉空白、不分大小写与全半角。
- 整行等于要找的文字的行优先；一行都没有时，取包含它的行。“照片”会命中整行“照片”，而不会同时命中“处理完成后，照片将”。
- 命中零行报 `textNotFound`；要点击或等待时命中多行报 `multipleTextsMatched`，说明里逐个列出文字与坐标，调用方改用坐标或更长的文字。

### 命令行

- **`find-text [<text>]`**：不写文字时列出屏幕上的所有行，写了就只列命中的行（命中零行退出码 1、`textNotFound`）。每行一条：文字、截图上的像素中心、尺寸、置信度。可带 `--screenshot <path>` 同时保存所读的那张图，带 `--orientation` 时输出里同时给出换算后的竖屏坐标。
- **`tap --text <text>`、`double-tap --text`、`long-press --text`**：截图、识别、唯一命中后在那一行的中心操作；`<x> <y>` 与 `--text` 二选一，都写或都不写是用法错误。截图是横屏而没写 `--orientation` 时报 `locationOutOfBounds`、什么都不点，说明里提示补上（换算规则见横屏提案）。
- **`wait-for-text <text> [--timeout <seconds>] [--gone]`**：反复“截图 → 识别”，直到文字出现（或加 `--gone` 时消失），默认最多 10 秒；超时报 `textNotFound`（`--gone` 时说明文字仍在）。至少完整地试一次，所以第一次识别的冷启动不会让它立刻超时。成功时输出用了多久，出现时还给出位置。
- **脚本**：以上都是 `InputStep`，`run` 里可以写 `wait-for-text "搜索结果" --timeout 5`、`tap --text "允许"`，脚本因此能等界面而不是猜时间。
- **`paste --allow-prompt`**：Command-V 后等 0.5 秒截图识别；有一行含 `dtpasteboardd` 就认为确认框在，按已知的按钮文字（整行匹配，所以不会点到“不允许粘贴”）点允许；框在却找不到按钮时报 `textNotFound`，说明里写明文字已经发出、请自己点。输出里说明有没有遇到并点掉确认框。
- **`paste --restore-pasteboard`**：写入之前用 `transfer from --data-policy all-resolved` 把设备剪贴板存到 Mac 上一个专用名字的剪贴板；粘贴后照 `--allow-prompt` 的办法检查确认框——没有框，或框已被点掉，就等 0.3 秒后 `transfer to` 写回，再释放那个 Mac 剪贴板；框还在（没写 `--allow-prompt`）就不恢复，输出说明剪贴板里留着粘贴的文字。两个选项可以同时用。

### 库

- `Screenshot.recognizedText(languages:)` 识别一张截图；`RecognizedText` 给出文字、置信度、像素矩形，以及按截图方向换算后的点击位置。
- `Collection<RecognizedText>.matching(_:)` 实现上面的匹配规则。
- `InputSession.locateText(_:languages:)` 截图并找出唯一命中；`InputSession.waitForText(_:timeout:languages:)` 与 `waitForTextToDisappear(_:timeout:languages:)` 等待。
- `InputSession.paste(_:options:)`，`PasteOptions` 含 `.allowingPrompt`、`.restoringPasteboard`，返回 `PasteOutcome`；原来的 `paste(_:)` 调用不变。
- 新错误码 `textNotFound`、`multipleTextsMatched`、`textRecognitionFailed`。
- 识别器在会话里可注入，测试不依赖 Vision 的输出。

### 非目标

- **读界面层级与无障碍信息**：0004 已证实走不通，这里只认截图上的字。
- **按图标、颜色找东西**：没有文字的按钮仍要看图估坐标。
- **识别结果缓存与常驻进程**：每条命令重新截图识别；常驻进程另写提案。
- **按序号挑选多处命中（`--index`）**：多处命中时改用坐标或更长的文字更明确；需要时再加。
- **自动处理别的系统弹窗**（定位权限、通知权限）：只处理 device-use 自己的粘贴引起的那一个。

## 改动地图

| 文件 / 类型 | 动作 | 改什么 | 为什么 | 步骤 |
|---|---|---|---|---|
| `Sources/DeviceUse/TextRecognition/RecognizedText.swift` · `RecognizedText` | 新增 | 文字、置信度、像素矩形、`location(orientation:)` | 识别结果 | 1 |
| `Sources/DeviceUse/TextRecognition/TextRecognizer.swift` · `TextRecognizing`、`VisionTextRecognizer` | 新增 | 包内协议与 Vision 实现：语言、`.accurate`、短边小于 1000 像素放大 2 倍、坐标换回原图、排序 | 识别的唯一实现；测试可替换 | 1 |
| `Sources/DeviceUse/TextRecognition/TextMatching.swift` · `Collection.matching(_:)` | 新增 | 去空白、不分大小写与全半角；整行优先，再包含 | 匹配规则 | 1 |
| `Sources/DeviceUse/Screenshot.swift` · `Screenshot` | 修改 | 新增 `recognizedText(languages:)` | 库的入口 | 1 |
| `Sources/DeviceUse/DeviceUseError.swift` · `DeviceUseError.Code` | 修改 | 新增 `textNotFound`、`multipleTextsMatched`、`textRecognitionFailed` | 新的失败种类 | 1 |
| `Tests/DeviceUseTests/TextRecognitionTests.swift` | 新增 | 用 CoreText 现画的中英文图片验证识别与坐标；匹配规则 | 回归保护（不提交真机截图） | 1 |
| `Sources/DeviceUse/InputSession.swift` · `InputSession` | 修改 | 注入识别器；`locateText`、`waitForText`、`waitForTextToDisappear` | 会话级找字与等待 | 2 |
| `Tests/TestingSupport/Fakes/RecordingTextRecognizer.swift` | 新增 | 按调用次序返回预设的识别结果 | 测试替身 | 2 |
| `Tests/TestingSupport/Fixtures/InputSessionFixtures.swift` | 修改 | `InputSession.recording(...)` 可传识别器替身 | 同上 | 2 |
| `Tests/DeviceUseTests/InputSessionTextTests.swift` | 新增 | 唯一命中、未找到、多处命中、等待出现与消失、超时 | 回归保护 | 2 |
| `Sources/DeviceUseCommand/Commands/TextCommands.swift` · `FindTextCommand`、`WaitForTextCommand` | 新增 | 两个子命令 | 命令行入口 | 3、5 |
| `Sources/DeviceUseCommand/Options.swift` · `TextRecognitionOptions`、`TargetArguments` | 新增 | `--language`；`<x> <y>` 与 `--text` 二选一 | 三个点击命令共用 | 3、4 |
| `Sources/DeviceUseCommand/Commands/TouchCommands.swift` · `TapCommand`、`DoubleTapCommand`、`LongPressCommand` | 修改 | 改用 `TargetArguments` | 支持 `--text` | 4 |
| `Sources/DeviceUseCommand/DeviceUseCommandLine.swift`、`Script/InputScript.swift` · `ScriptStepParser` | 修改 | 注册 `find-text`、`wait-for-text` | 命令行与脚本可用 | 3、5 |
| `Tests/DeviceUseCommandTests/TextCommandTests.swift`、`CommandLineParsingTests.swift`、`InputScriptParsingTests.swift` | 新增 / 修改 | 输出、二选一校验、横屏未写方向、脚本步骤 | 回归保护 | 3–5 |
| `Sources/DeviceUse/InputSession.swift` · `PasteOptions`、`PasteOutcome`、`paste(_:options:)` | 新增 / 修改 | 确认框检测与点击；保存与恢复剪贴板 | 粘贴的两个可选项 | 6、7 |
| `Sources/DeviceUse/Devicectl/DevicectlClient.swift` · `DevicectlClient` | 修改 | 新增 `transferPasteboardToHost(named:ofDevice:)`、`transferPasteboardFromHost(named:ofDevice:)` | 包装 `pasteboard transfer` | 7 |
| `Sources/DeviceUse/Pasteboard/SavedPasteboard.swift` · `SavedPasteboard` | 新增 | 专用 Mac 剪贴板的名字与释放（`NSPasteboard.releaseGlobally()`） | 不碰 Mac 自己的剪贴板、用完即删 | 7 |
| `Sources/DeviceUseCommand/Commands/KeyboardCommands.swift` · `PasteCommand` | 修改 | `--allow-prompt`、`--restore-pasteboard` 与输出 | 命令行入口 | 6、7 |
| `Tests/DeviceUseTests/InputSessionPasteTests.swift` | 修改 | 有框点允许、框在却找不到按钮、恢复的先后顺序、框在时不恢复 | 回归保护 | 6、7 |
| `Documentations/Guides/CommandLineUsage.md` | 修改 | 新增“截图找字”一节；“粘贴可能先弹出系统的粘贴确认框”改写；`run` 一节举 `wait-for-text` 的例子 | 文档与代码同批 | 8 |
| `Documentations/Internal/CoreDeviceBinding.md` | 修改 | 记 Vision 的取舍（语言顺序、放大、冷启动）与剪贴板走 `transfer` 而非私有接口 | 维护者要知道为什么 | 8 |
| `Documentations/Glossary.md` | 修改 | 新增“截图找字（text recognition）”条目 | 新术语 | 8 |
| `README.md` | 修改 | 命令概览与示例 | 同上 | 8 |
| `AgentPlugins/device-use/skills/device-use-cli/SKILL.md`、`references/troubleshooting.md` | 修改 | 有文字的目标优先 `tap --text`；脚本用 `wait-for-text`；粘贴建议带两个选项；新错误码与冷启动 | agent 用法改变 | 8 |
| `AgentPlugins/device-use/.claude-plugin/plugin.json`、`.codex-plugin/plugin.json` | 修改 | 两份 `version` 同时升 | skill 改了 | 8 |
| `Sources/DeviceUseCommand/DeviceUseCommandLine.swift` | 修改 | `version` 升一个次版本（落地时以 `main` 上的版本为准） | skill 要用新命令 | 8 |

## 架构图

```text
DeviceUse
+ TextRecognition/
+   RecognizedText            string, confidence, frame (screenshot pixels), location(orientation:)
+   TextRecognizing (package) recognizeText(in: Screenshot, languages:) async throws -> [RecognizedText]
+   VisionTextRecognizer      RecognizeTextRequest, .accurate, upscale x2 when short side < 1000 px
+   Collection<RecognizedText>.matching(_:)
  Screenshot
+   recognizedText(languages:)            -> VisionTextRecognizer
  InputSession
+   textRecognizer: any TextRecognizing   (injected; Vision by default)
+   locateText(_:languages:)              screenshot() -> recognize -> matching -> exactly one
+   waitForText / waitForTextToDisappear  loop until found / gone or timeout
~   paste(_:options:) -> PasteOutcome
+     .restoringPasteboard: DevicectlClient.transferPasteboardToHost(named:)  before copy
+     .allowingPrompt / .restoringPasteboard: screenshot -> recognize -> tap Allow
+     .restoringPasteboard: DevicectlClient.transferPasteboardFromHost(named:) -> SavedPasteboard.release()
  DevicectlClient
+   transferPasteboardToHost(named:ofDevice:)     devicectl device pasteboard transfer from
+   transferPasteboardFromHost(named:ofDevice:)   devicectl device pasteboard transfer to

DeviceUseCommand
+ FindTextCommand        find-text [<text>]
+ WaitForTextCommand     wait-for-text <text> [--timeout] [--gone]
~ Tap / DoubleTap / LongPress   TargetArguments: <x> <y> | --text <text>
~ PasteCommand           --allow-prompt, --restore-pasteboard
  ScriptStepParser       + find-text, wait-for-text
```

```text
device-use paste "你好" --allow-prompt --restore-pasteboard
  transfer from --host-pasteboard <saved name> --data-policy all-resolved   (save the device pasteboard)
  devicectl pasteboard copy "你好"
  Command-V (remote HID) + barrier
  sleep 0.5 -> screenshot -> recognize
    a line contains "dtpasteboardd"?
      yes -> tap the line equal to a known Allow label -> sleep 0.3
      no  -> (nothing to allow)
  prompt gone or allowed?
      yes -> transfer to --host-pasteboard <saved name> --data-policy all-resolved; release the Mac pasteboard
      no  -> keep the pasted text; report pasteboardRestored = false
```

## 界面原型图

无：命令行工具，没有界面布局。

## 详细设计

```swift
/// One line of text recognized on a screenshot.
public struct RecognizedText: Hashable, Sendable {
    /// The text as recognized.
    public var string: String
    /// How sure the recognizer is, from 0 to 1.
    public var confidence: Double
    /// Where the line is on the screenshot, in its pixels, from the top-left corner.
    public var frame: CGRect

    /// The middle of the line as an input location, for a screenshot taken in `orientation`.
    public func location(orientation: ScreenOrientation = .portrait) -> ScreenLocation
}

extension Collection<RecognizedText> {
    /// The lines that read `text`: those equal to it if there are any, otherwise those containing it.
    /// Whitespace is ignored, and so are letter case and character width.
    public func matching(_ text: String) -> [RecognizedText]
}

/// The languages text recognition tries, in order. Chinese comes first: with English first, Vision
/// misses Chinese lines; with Chinese first it still reads Latin text.
public enum TextRecognitionLanguages {
    public static let standard: [Locale.Language]   // zh-Hans, zh-Hant, ja-JP, ko-KR, en-US
}

extension Screenshot {
    /// Recognizes the lines of text on the screenshot, top to bottom and left to right.
    public func recognizedText(languages: [Locale.Language] = TextRecognitionLanguages.standard) async throws -> [RecognizedText]
}

package protocol TextRecognizing: Sendable {
    func recognizeText(in screenshot: Screenshot, languages: [Locale.Language]) async throws -> [RecognizedText]
}

extension InputSession {
    /// Takes a screenshot and returns the one line that reads `text`.
    ///
    /// - Throws: ``DeviceUseError/Code/textNotFound`` when no line reads it,
    ///   ``DeviceUseError/Code/multipleTextsMatched`` when several do.
    public func locateText(_ text: String, languages: [Locale.Language] = TextRecognitionLanguages.standard) async throws -> RecognizedText

    /// Takes screenshots until one line reads `text`, at least once and until `timeout` has passed.
    public func waitForText(_ text: String, timeout: Duration = .seconds(10), languages: [Locale.Language] = TextRecognitionLanguages.standard) async throws -> RecognizedText

    /// Takes screenshots until no line reads `text`, at least once and until `timeout` has passed.
    public func waitForTextToDisappear(_ text: String, timeout: Duration = .seconds(10), languages: [Locale.Language] = TextRecognitionLanguages.standard) async throws
}

/// What `paste(_:options:)` does besides pasting.
public struct PasteOptions: OptionSet, Sendable {
    public let rawValue: Int
    public init(rawValue: Int)
    /// After pasting, recognize the system's “Allow Paste” prompt and tap Allow.
    public static let allowingPrompt: PasteOptions
    /// Save the device pasteboard before pasting and write it back afterwards, unless a paste prompt is
    /// still waiting.
    public static let restoringPasteboard: PasteOptions
}

/// What happened around a paste.
public struct PasteOutcome: Hashable, Sendable {
    /// The system asked whether the app may paste.
    public var promptAppeared: Bool
    /// The prompt appeared and device-use tapped Allow.
    public var promptAllowed: Bool
    /// The pasteboard holds what it held before the paste again.
    public var pasteboardRestored: Bool
}

extension InputSession {
    @discardableResult
    public func paste(_ text: String, options: PasteOptions = []) async throws -> PasteOutcome
}

extension DeviceUseError.Code {
    /// No recognized text on the screen reads the requested text, or it did not appear (or go away) in time.
    public static let textNotFound: Code
    /// Several lines on the screen read the requested text.
    public static let multipleTextsMatched: Code
    /// Vision could not recognize text on the screenshot.
    public static let textRecognitionFailed: Code
}
```

`locateText` 在库里不检查横屏，方向由调用方在 `location(orientation:)` 时给出。命令行要先截图才知道是不是横屏，此时已经连上设备、不能再报用法错误（退出码 64），所以截图宽大于高而 `--orientation` 是 `portrait` 时报 `locationOutOfBounds`（退出码 1），说明写 `The screenshot is landscape (1792 × 828); pass --orientation landscape-left or landscape-right.`，什么都不点。

已知的“允许”按钮文字（整行匹配）：`Allow Paste`、`允许粘贴`，以及【推测】`允許貼上`、`ペーストを許可`、`붙여넣기 허용`。认出确认框的依据是任一行含 `dtpasteboardd`。

专用 Mac 剪贴板的名字：`com.mxiris.device-use.saved-pasteboard.<UUID>`，恢复后或任何一步失败时都 `releaseGlobally()`。

命令行输出举例：

```text
$ device-use find-text --device <udid>
"罗湖区"        pixel (154, 191)    121 × 33   confidence 0.30
"设置"          pixel (126, 1117)    52 × 28   confidence 1.00
…
Found 31 lines of text on JH's Test iPhone.

$ device-use tap --text 设置 --device <udid>
Tapped "设置" at pixel (126.0, 1117.0) on JH's Test iPhone.

$ device-use paste "你好" --allow-prompt --restore-pasteboard --device <udid>
Pasted 2 characters, allowed the paste prompt and restored the pasteboard on JH's Test iPhone.
```

## 影响

### 源码兼容性（source compatibility）

纯新增：`paste(_:)` 变成带默认参数的 `paste(_:options:)` 并返回 `@discardableResult` 的结果，原调用照常编译；`Code` 新增静态成员，文档早已说明不要穷举。命令行的 `tap`、`double-tap`、`long-press` 照旧接受 `<x> <y>`。

### 下游影响

- 本仓库：`DeviceUse` 新增 Vision 与 AppKit（`NSPasteboard`）依赖，`DeviceUseCommand` 及其测试；`TestingSupport` 新增识别器替身。
- agent 插件：skill 的循环、脚本与粘贴建议都改变，要更新插件。
- 已知下游仓库：无。

### 文档与示例（条件项）

release note 写一句：第一次文字识别可能要约一分钟（系统加载识别模型），之后每次约半秒。

## 落地步骤

1. **识别与匹配**（已完成） —— 改动地图第 1–6 行
   - 依赖：无
   - 行为：
     - `recognizesChineseAndEnglishOnARenderedImage`
     - `frameIsInScreenshotPixelsFromTheTopLeft`
     - `smallScreenshotsAreUpscaledAndFramesMappedBack`
     - `linesAreSortedTopToBottomLeftToRight`
     - `exactLineBeatsContainingLine`
     - `matchingIgnoresWhitespaceCaseAndWidth`
     - `locationAppliesTheScreenshotOrientation`
   - 验收：`queued-build swift test --filter TextRecognitionTests` → 退出码 0；再用实验截图 `/tmp/spikes/vision-ocr/screen-1.png` 跑一次库函数（临时测试代码，不提交），App 名称全部认出
   - 证据：`queued-build swift test --filter TextRecognitionTests` → 退出码 0（13 个测试，现画的中英文图片）；临时验收读实验截图（不提交）→ 31 行，16 个 App 名称逐字认出，“设置”(126, 1117)，0.57 秒。

2. **会话里的找字与等待**（已完成） —— 第 7–10 行
   - 依赖：步骤 1
   - 行为：
     - `locateTextReturnsTheOnlyMatch`
     - `locateTextThrowsTextNotFound`
     - `locateTextThrowsMultipleTextsMatchedListingEachLine`
     - `waitForTextRetriesUntilItAppears`
     - `waitForTextTriesAtLeastOnceEvenWithZeroTimeout`
     - `waitForTextToDisappearReturnsOnceGone`
   - 验收：`queued-build swift test --filter InputSessionTextTests` → 退出码 0（只有单元测试）
   - 证据：`queued-build swift test --filter InputSessionTextTests` → 退出码 0（13 个测试：唯一命中、未找到、多处命中逐行列出、等出现与消失、零超时也试一次、两种超时、负数超时的 exit test）；写实现前编译失败。

3. **`find-text`**（已完成） —— 第 11、12、14、15 行
   - 依赖：步骤 2
   - 行为：
     - `findTextListsEveryLine`
     - `findTextWithTextListsOnlyMatches`
     - `findTextWithoutMatchExitsWithTextNotFound`
     - `findTextSavesTheScreenshotItRead`
     - `languageOptionReplacesTheList`
   - 验收：真机、不发输入：`device-use find-text --device <udid>` → 退出码 0，主屏幕的 App 名称都在列表里；`device-use find-text 设置 --device <udid> --json` → 一条结果，中心在设置图标下方的文字上
   - 证据：真机、不发输入：`device-use find-text --device <udid> --screenshot /tmp/…/home.png` → 退出码 0，`Found 31 lines of text`，主屏幕 18 个名称都在；`find-text 设置 --json` → 一条，中心 (125.92, 1116.55) 落在“设置”二字上；`find-text 不存在的文字` → 退出码 1，`textNotFound`；首次运行 28.5 秒（冷启动），之后约 2 秒。

4. **`tap`、`double-tap`、`long-press` 的 `--text`**（已完成） —— 第 12、13、15 行
   - 依赖：步骤 3
   - 行为：
     - `textAndCoordinatesTogetherIsAUsageError`
     - `neitherTextNorCoordinatesIsAUsageError`
     - `tapTextTouchesTheMiddleOfTheLine`
     - `landscapeScreenshotWithoutOrientationIsRejected`
     - `scriptLineCanTapText`
   - 验收：`device-use tap 1 2 --text x` → 退出码 64；单元测试覆盖点击位置（真机见 C1）
   - 证据：`device-use tap 1 2 --text x` → 退出码 64，`Give either <x> <y> or --text, not both.`；`TapTextCommandTests` 覆盖点击行中心、横屏换算、横屏未写方向与横竖不一致被拒、零处与多处命中都不发输入、脚本行；全部测试退出码 0。

5. **`wait-for-text`**（已完成） —— 第 11、14、15 行
   - 依赖：步骤 2
   - 行为：
     - `waitForTextReportsHowLongItTook`
     - `waitForTextTimesOutWithTextNotFound`
     - `goneWaitsForTheTextToDisappear`
     - `waitForTextIsAScriptStep`
   - 验收：真机、不发输入（主屏幕）：`device-use wait-for-text 设置 --timeout 5 --device <udid>` → 退出码 0；`device-use wait-for-text 不存在的文字 --timeout 3 --device <udid>` → 退出码 1、`textNotFound`，耗时不少于 3 秒
   - 证据：主屏幕上 `wait-for-text 设置 --timeout 5` → 退出码 0，`Found "设置" … after 1.56 seconds`（2.45 秒）；`wait-for-text 不存在的文字 --timeout 3` → 退出码 1，`textNotFound`，墙钟 4.01 秒；全部测试退出码 0。第一次跑时设备熄屏、截图全黑，按 Home 唤醒后补跑。

C1. **检查点：真机上按文字点击与等待**（已完成） —— 依赖：步骤 3–5。**要往真机发输入，实现时先征得用户同意。**
   - 验收：`device-use run --device <udid>` 跑 `launch com.apple.Preferences --terminate-existing` / `wait-for-text 通用 --timeout 5` / `tap --text 通用` / `wait-for-text 关于本机 --timeout 5` / `button home` 五行 → 退出码 0，第四步给出“关于本机”的位置
   - 证据：上面的五行脚本 → 退出码 0，`Tapped "通用" at pixel (190.0, 1297.0)`、`Found "关于本机" … after 1.85 seconds`，共 6.9 秒。原定的 `tap --text 设置`（主屏幕图标下的名字）点了没反应、设置没打开，见决策日志；另发现识别模型闲置后会再次冷启动（一次 `wait-for-text` 用了 27.6 秒）。

6. **`paste --allow-prompt`**（已完成） —— 第 16、19、20 行
   - 依赖：步骤 2
   - 行为：
     - `promptIsRecognizedByDtpasteboardd`
     - `allowTapsTheExactAllowLabelNotDontAllow`
     - `promptWithoutKnownLabelThrowsAfterPasting`
     - `noPromptMeansNothingIsTapped`
   - 验收：单元测试（识别器替身给出确认框的几行）；真机见 C2
   - 证据：`queued-build swift test` → 退出码 0：库层 12 个粘贴测试（含五种语言的按钮、只点整行“允许粘贴”、认不出按钮时说明文字已发出、无框不读屏）与命令层 5 个测试；写实现前缺 `paste(_:options:)` 编译失败。

7. **`paste --restore-pasteboard`**（已完成） —— 第 16–20 行
   - 依赖：步骤 6
   - 行为：
     - `pasteboardIsSavedBeforeTheTextIsWritten`
     - `pasteboardIsRestoredAfterAnAllowedPrompt`
     - `pasteboardIsNotRestoredWhilePromptWaits`
     - `savedMacPasteboardIsReleasedEvenWhenAStepFails`
   - 验收：单元测试（devicectl 替身记录调用顺序）；真机见 C2
   - 证据：`queued-build swift test` → 退出码 0：`InputSessionPasteboardRestoreTests` 核对存档在任何输入之前、写回在点允许之后、框还在时不写回、四种失败下都释放 Mac 剪贴板（去掉释放的变异检查让 4 个测试失败）；命令层 5 个测试。

C2. **检查点：真机上的粘贴确认框与剪贴板恢复**（已完成，图片与机密内容未测） —— 依赖：步骤 6、7。**要往真机发输入并改动设备剪贴板，实现时先征得用户同意。**
   - 验收：先用 `devicectl device pasteboard transfer to` 从一个准备好的 Mac 剪贴板给设备放一段文字加一张图片，`devicectl device pasteboard info` 记下项目与类型；在备忘录的新备忘录里 `paste "你好" --allow-prompt --restore-pasteboard` → 截图里出现“你好”，输出说明遇到并点掉了确认框；再 `pasteboard info` → 与先前的项目与类型相同。另试一次不写 `--allow-prompt` 只写 `--restore-pasteboard`，确认框在时输出说明没有恢复。核实机密类型与“恢复后来源变成 dtpasteboardd”两条推测。
   - 证据：iPhone 11、Safari 地址栏（全选后粘贴）：先用 `devicectl device pasteboard copy` 放入标记文字（一项、三种文本类型）；`paste "你好" --allow-prompt --restore-pasteboard --json` → 退出码 0，`promptAppeared`、`promptAllowed`、`pasteboardRestored` 都为 true，截图里地址栏是“你好”，之后 `pasteboard paste` 读回标记文字、`pasteboard info` 仍是同样三种类型（5.8 秒）。只写 `--restore-pasteboard` → 退出码 0，`left the paste prompt waiting without restoring the pasteboard`，`find-text 粘贴` 看到确认框，剪贴板里是粘贴的文字；最后 `tap --text 不允许粘贴` 关掉。没测：图片等非文字内容（准备它要动 Mac 自己的剪贴板）、机密类型、恢复后的来源是否变成 dtpasteboardd。

8. **文档、skill 与版本**（已完成） —— 第 21–27 行
   - 依赖：C1、C2
   - 行为：
     - 使用指南、实现说明、术语表、README、skill 与 troubleshooting 覆盖新命令、新选项、新错误码与冷启动
     - 两份 `plugin.json` 的 `version` 相同且都升了
     - skill 的 preflight 版本等于 `device-use --version`
   - 验收：`claude-isolated plugin validate AgentPlugins/device-use` 与 `claude-isolated plugin validate .claude-plugin/marketplace.json --strict` 都通过；skill 的 description 少于 1024 个字符、不含尖括号；skill 里的命令对照 `--help` 核对过
   - 证据：`claude-isolated plugin validate` 两条 → 退出码 0；`device-use --version` → 0.8.0，两份 `plugin.json` 都是 0.8.0；skill 的 description 999 个字符；新增 `skillErrorTableListsEveryErrorCode`（从源码读错误码，改文档前缺三个新码而失败）；全部测试退出码 0。

## 实测结果

- 最终验证：`queued-build swift test` → 退出码 0；`claude-isolated plugin validate` 两条都通过。
- 真机（iPhone 11，iOS 27.2.1）：`find-text` 认出主屏幕 18 个名称；设置 App 里“启动 → 等‘通用’→ 点‘通用’→ 等‘关于本机’→ Home”五步脚本 6.9 秒跑完；Safari 地址栏里自动点掉“允许粘贴”并恢复剪贴板，见 C1、C2。

| 操作 | 耗时（秒） |
|---|---|
| 识别一张 828 × 1792 截图（热） | 0.4–0.6 |
| `find-text`（含建会话、截图） | 约 2 |
| 冷启动后的第一次识别 | 27–30 |
| `paste --allow-prompt --restore-pasteboard`（遇到确认框） | 5.8 |

- 与预期不符：主屏幕图标下的名字点了没反应；识别模型闲置后会再次冷启动；见决策日志。
- 没做的验证：图片等非文字内容的剪贴板恢复、机密类型、繁中日韩的按钮文字、@3x 机型上的放大阈值。

## 后续项

- **按文字偏移点击**（如 `tap --text 设置 --offset 0,-90`）：主屏幕图标下的名字不响应点按，要点它上方的图标；现在只能读出坐标后自己减。
- **按序号挑选多处命中**（`--index`）与**按图标找**：见非目标，有需求再加。
- **@3x 机型上是否也需要放大**：本次只在 @2x 的 iPhone 11 上做了实验；手边的 @3x 设备连上后再测，必要时调整阈值。

## 决策日志

| 日期 | 变更 | 说明 |
|------|------|------|
| 2026-12-15 | Created as Draft | 易用性评估时列出的改进之一：读不了界面层级，点哪里只能看图估，脚本也不能等界面 |
| 2026-12-15 | 可选工序：用了带验收、做小实验，没用独立方案对比 | 小实验回答 Vision 认 iOS 界面文字准不准、要多久 |
| 2026-12-15 | 默认语言中文在前，`.accurate`，短边小于 1000 像素放大 2 倍 | 小实验：英文在前认不出中文，自动检测会认错中英混排，`.fast` 几乎认不出；放大修正了“播客” |
| 2026-12-15 | `paste` 自动点“允许粘贴”做成可选项 `--allow-prompt`（用户决定） | 默认行为不变；需要时省掉 agent 一轮截图和算坐标 |
| 2026-12-15 | 恢复剪贴板走 `devicectl pasteboard transfer`，不加私有接口 | 用户要求先看私有接口能否解决；私有的 `PasteboardSnapshot` 能做完整快照，但 `devicectl` 的 `transfer` 已经公开同一能力，写到专用名字的 Mac 剪贴板即可，不必再加一个桩模块 |
| 2026-12-15 | 恢复剪贴板从“打开 URL 与卸载 App”提案移到这里 | 确认框还在时恢复会让 App 粘进旧内容，必须先靠找字确认没有框 |
| 2026-12-15 | 多处命中时报错，不按序号挑 | 让调用方用坐标或更长的文字明确指定，避免点到错的那一处 |
| 2026-12-15 | 用户批准，开始实现 | 状态改为 Accepted；可选工序（实现）：每步交给 subagent，照提案跑验收；真机验收已获授权发输入、改剪贴板，卸载哪个 App 到时再问 |
| 2026-12-15 | 同一行的判定：两行中心的垂直距离小于较矮那行高度的一半；匹配只折叠大小写与全半角、去空白，不去变音符 | 实现第 1 步时定的细节，提案没写到 |
| 2026-12-15 | 等待时两次读屏间隔 250 毫秒；`waitForText` 遇到多处命中立即报错，`waitForTextToDisappear` 把多处命中算作仍在；负数超时是编程错误 | 实现第 2 步时定的细节：多处命中再等也不会变成唯一；超时判定保证最后一次尝试在到点时开始 |
| 2026-12-15 | 库里加 `package` 级的 `InputSession.readTextOnScreen(languages:)`（截图加识别结果），`locateText` 等经它读屏 | `find-text` 与 `tap --text` 都要同时拿到截图（保存、判断横屏、换算）与识别结果；不扩大公开 API |
| 2026-12-15 | `--orientation` 拆成 `ScreenOrientationOption`，`CoordinateFrameOptions` 嵌套它；`find-text` 只带 `--orientation`，不带 `--space` 与 `--screenshot-delay` | `find-text` 只读屏、不发输入；它的 `--screenshot` 是“保存所读的那张图” |
| 2026-12-15 | `find-text` 的 `--orientation` 与截图横竖不一致时报 `locationOutOfBounds`；不写方向而截图是横屏时照截图像素列出并附横屏提示；给了文字而命中多行时全部列出、退出码 0 | 不一致时换算会悄悄算错；只有点击与等待需要唯一命中 |
| 2026-12-15 | 新命令随实现写进 skill 与 README 的命令清单，完整说明仍在第 8 步 | 项目规定命令变化与 skill 同一个提交；`AgentPluginTests` 检查清单完整 |
| 2026-12-15 | 点击命令的输出写识别到的那一行原文（如 `Tapped "设置" at pixel (126.0, 1117.0)`）；先查方向再匹配；`--language` 要配 `--text`，`--text` 不能配非像素的 `--space` | 只靠包含命中时看得出点的是哪一行；横竖不一致时不论文字在不在都先报出 |
| 2026-12-15 | `wait-for-text` 不带 `--orientation`，报截图像素；`--timeout` 可为 0（只读一次）；用会话时钟计时 | 它只报告不点击；时钟可注入，测试能精确断言用时 |
| 2026-12-15 | `RecognizedText.location(orientation:)` 取整到整数像素 | 真机输出出现 `pixel (125.92499983982142, …)`；点按用不上亚像素精度；回归测试 `locationIsRoundedToWholePixels` |
| 2026-12-15 | C1 改为在设置 App 里点“通用” | 真机上点主屏幕图标下的名字“设置”没有打开 App（点图标本身可以，见“动作后顺手截图”提案的 C1），这些名字不是可点的控件；不为此扩大范围，文档写明主屏幕上用 `launch` 或点图标，偏移点击列入后续项 |
| 2026-12-15 | `RecognizedText.description` 也用取整后的位置 | `wait-for-text` 与多处命中的报错经它输出，真机上仍打出长小数；回归断言加在 `locationIsRoundedToWholePixels` |
| 2026-12-15 | 识别模型闲置一阵后会再次冷启动（约 27 秒），不只开机后第一次 | 第 5 步与 C1 都遇到；文档要提醒，`wait-for-text` 的“至少试一次”正好兜住它 |
| 2026-12-15 | 确认框在横屏截图上、或多行都是按钮文字时报错且什么都不点；看到确认框之后的失败说明都以“The text was written to the pasteboard and Command-V was sent”开头 | 库拿不到界面方向，按竖屏换算会点错；防止调用方重复粘贴 |
| 2026-12-15 | `--json` 只在带 `--allow-prompt` 时多一个 `pasteOutcome` | 与 `landscape`、`texts` 的写法一致 |
| 2026-12-15 | 库直接 import AppKit 释放专用剪贴板，释放写在 `defer` 里；三种失败（存档、读屏、写回）各有说明，写明剪贴板此刻的状态 | 正常、抛错、取消都会释放；调用方知道剪贴板里是什么 |
| 2026-12-15 | 只写 `--restore-pasteboard` 时只认确认框、不点；框还在时结果写“left the paste prompt waiting without restoring the pasteboard” | 不替调用方点允许；脚本只打印这一句，所以写进主句 |
| 2026-12-15 | C2 只用文字内容核实恢复 | 给设备剪贴板放图片要先写 Mac 剪贴板（或写一个专用剪贴板的小程序），不碰用户的 Mac 剪贴板就做不了；多类型、多项内容的完整性留作推测，写进使用指南的已知限制 |
| 2026-12-15 | skill 建议每次 `paste` 都带 `--allow-prompt`，设备不是明确可随便用的测试机时再加 `--restore-pasteboard` | 前者省掉一轮截图和算坐标；后者多约 1 秒，只在要保住主人剪贴板时值得 |
| 2026-12-15 | 自审第 1 轮：存档后写剪贴板或发 Command-V 失败时先写回再报错；带恢复时没看到确认框就 0.5 秒后再读一次屏，两次都没有才写回；`RecognizedText.==` 的参数不缩写；库的找字与等待接口拦下空文字 | 前两条防止主人的剪贴板丢失、旧内容被晚弹出的确认框粘进去（回归测试 `failedCommandVRestoresThePasteboard`、`latePromptKeepsThePastedText` 等）；倒置 iPad 与空剪贴板两条记为不修 |
| 2026-12-15 | `--json` 的 `pasteOutcome` 在带 `--allow-prompt` 或 `--restore-pasteboard` 任一个时都输出，`pasteboardRestored` 只在带恢复时出现 | 第 7 步加恢复时扩大了第 6 步那条的范围；此前“只在带 `--allow-prompt` 时”一行已不成立 |
| 2026-12-15 | 自审第 2 轮：粘贴的文字本身含 `dtpasteboardd` 时，还要看到“允许”按钮那一行才算有确认框；实现说明写明 Ctrl-C 中断时专用剪贴板不会释放 | 否则这类文字上屏后会被当成确认框，带恢复时主人剪贴板丢失（回归测试 `pastedTextNamingTheServiceIsNotThePrompt`）；“V 键按下后抬起失败”一条记为不修 |
| 2026-12-15 | 自审三轮，第 3 轮 clean；之后对粘贴文字的检查改为与屏幕一侧同样去空白、不分大小写与全半角，使用指南补上这条例外与 `--language` 的静默忽略 | 第 3 轮的两条建议；回归测试 `pastedTextNamingTheServiceLooselyIsNotThePrompt`；这处修了但没复审 |
| 2026-12-15 | 实现完成，待用户看过后收尾 | 文档判断：使用指南、实现说明、术语表、README、skill 已随实现更新；新术语“截图找字”已进术语表 |
| 2026-12-15 | Implemented | 用户试用后决定收尾；编号 0009，与 0006–0008、0010 一起推送到 `main`。配套文档与术语表（“截图找字”）已随实现更新 |
