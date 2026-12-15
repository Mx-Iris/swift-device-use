# 0007 - 发完输入顺手截图：`--screenshot <path>`

- **状态**: Implemented
- **作者**: JH
- **创建日期**: 2026-12-15
- **最后更新**: 2026-12-15
- **所属愿景**: 无
- **关联提案**: [0004 device-input 补齐截图、转方向、更多手势与 App 控制](0004-self-contained-device-control.md)（`screenshot` 子命令）；同批起草的 [横屏坐标换算](0006-landscape-coordinates.md)（横屏提示复用它）、[打开 URL 与卸载 App](0008-open-url-and-uninstall.md)、[截图找字](0009-screen-text-recognition.md)
- **实现分支 / PR**: `feature/screenshot-after-input`
- **配套文档**: [使用指南](../Guides/CommandLineUsage.md)“发完输入顺手截图：`--screenshot`”一节与“一次连接执行多步：`run`”一节
- **网页版**: 同目录同名的 `.html`

## 摘要

除 `screenshot` 以外，每个能作为脚本步骤的命令（触摸、按键、键盘、粘贴、App 控制、方向）都加 `--screenshot <path>`：动作送达后等 `--screenshot-delay` 秒（默认 0.5），在同一条连接上截一张全分辨率 PNG。agent 的“操作 → 截图”从两条命令、两轮工具调用变成一条，省掉一次约 1 秒的建会话。

## 动机

- **agent 的每一步都是两条命令。** skill 规定的循环是“截图 → 算坐标 → 操作 → 再截图”（`SKILL.md` 第 2 节），操作和再截图各是一条命令、各建一次会话。2026-12-15 在 iPhone 11 上实测 `device-use screenshot` 单独一条要 1.83 秒（截图本身约 0.84 秒，见 0004 前期调研），其余是建会话；操作命令同样约 1 秒。
- **两条命令对 agent 是两轮工具调用。** 每轮都要模型重新读上下文再发下一条，比命令本身的耗时更贵。skill 还让 agent 在两条之间自己 `sleep 1` 等动画。
- **常驻进程能根治，但工作量是这个的几倍**（0003 决策日志：“要管启停、闲置退出、断线重连与多设备，工作量约两三倍”）。顺手截图只碰命令行，先拿到大部分收益。

## 前期调研

- **现状代码**
  - `Sources/DeviceUseCommand/InputStep.swift`：`performInput(_:to:)` 建会话、调 `perform(on:)`、打印一行结果。所有单条输入命令都经它；`run` 经 `Sources/DeviceUseCommand/Script/ScriptRunner.swift` 在同一个会话上逐步调 `perform(on:)`。
  - `Sources/DeviceUseCommand/Commands/ScreenshotCommand.swift`：`validate()` 检查目标文件夹存在（不存在是退出码 64），`perform(on:)` 调 `InputSession.screenshot()` 再原子写入。
  - `Sources/DeviceUseCommand/CommandOutput.swift`：`ActionResult { action, device, detail }`，`--json` 时包进 `{"ok": true, "data": …}`；失败信封 `CommandEnvelope.Failure` 已有为 `run` 准备的可选键 `line`、`completedSteps`，`nil` 时不输出。
  - `Sources/DeviceUseCommand/Script/InputScript.swift`：脚本行里禁止 `--device`、`--json`、`--settle-duration` 与 `--stdin`，其余选项照子命令解析。
- **实测**（2026-12-15，iPhone 11，经用户同意只截图不发输入）：`time device-use screenshot … --device <udid>` → 1.833 秒（user 0.78 s）。
- **动画时长的依据**：每个动作返回时输入已经送达（barrier 加 100 ms 稳定时间），但 App 的反应未必完成（使用指南“调用方必须遵守的契约”）。UIKit 的导航推入与键盘弹出动画都在 0.5 秒以内【推测，按 UIKit 默认动画时长】；网络加载另算，由调用方加大等待。

## 提议方案

- **哪些命令有**：`tap`、`double-tap`、`long-press`、`swipe`、`drag`、`pinch`、`rotate`、`touch`、`button`、`type`、`key`、`paste`、`install`、`launch`、`terminate`、`orientation`。`screenshot` 自己没有；`devices`、`run` 不是步骤，也没有。
- **两个选项**：`--screenshot <path>` 指定 PNG 的位置，规则与 `screenshot <path>` 相同（文件夹必须已存在，已有文件被覆盖，在连接设备之前检查）；`--screenshot-delay <seconds>` 是动作返回后、截图之前的等待，默认 0.5，可以为 0，负数是用法错误。只写 `--screenshot-delay` 不写 `--screenshot` 也是用法错误。
- **顺序**：动作照常执行并送达 → 等待 → 截图 → 写文件 → 打印一行结果。
- **输出**：人读输出在原来那句后接一句，例如 `Tapped pixel (509.0, 818.0) on JH's Test iPhone. Saved the screenshot (828 × 1792 pixels) to /tmp/screen.png.`；`--json` 的 `data` 多一个 `screenshot: {path, pixelWidth, pixelHeight}`，没要截图时不出现这个键。截到横屏图时带上[横屏坐标换算](0006-landscape-coordinates.md)的提示（该提案先落地时）。
- **动作成功、截图失败**：退出码 1，说明里先说动作已经送达，例如 `Error: Tapped pixel (509.0, 818.0), but the screenshot failed: <原因>`，提醒调用方不要重做动作；`--json` 的错误对象多一个 `inputDelivered: true`。动作本身失败时不截图，输出与现在相同。
- **脚本**：`run` 的每一行也能写这两个选项，截图记在那一步的结果里（人读输出那一行、JSON 的 `steps[]` 元素）。整份脚本照旧先检查后连接，文件夹不存在在第几行就报第几行。
- **库不变**：库的调用方在同一个会话上接着调 `screenshot()` 就行，本来就没有建会话的开销。

### 非目标

- **截图不连远程 HID**（让单独的 `screenshot` 从约 1.8 秒降到约 1 秒）：会改变 `InputSession.init` 报 `deviceNotConnected` 的时机，0004 已把它留给常驻进程提案。
- **常驻进程**：另写提案。
- **等界面“静止”再截**（连拍比较）：每次多一两秒，效果没把握；需要等文字出现时用[截图找字](0009-screen-text-recognition.md)的 `wait-for-text`。
- **一个动作截多张图**：需要时把动作拆开，或写成 `run` 脚本里的 `screenshot` 步骤。

## 改动地图

| 文件 / 类型 | 动作 | 改什么 | 为什么 | 步骤 |
|---|---|---|---|---|
| `Sources/DeviceUseCommand/ScreenshotDestination.swift` · `ScreenshotDestination` | 新增 | 从 `ScreenshotCommand` 抽出“检查文件夹、截图、原子写入、描述尺寸” | `screenshot` 与 `--screenshot` 共用同一套规则 | 1 |
| `Sources/DeviceUseCommand/Commands/ScreenshotCommand.swift` · `ScreenshotCommand` | 修改 | 改用 `ScreenshotDestination` | 同上 | 1 |
| `Sources/DeviceUseCommand/Options.swift` · `ScreenshotAfterInputOptions` | 新增 | `--screenshot`、`--screenshot-delay` 与校验 | 十六个命令共用 | 1 |
| `Sources/DeviceUseCommand/InputStep.swift` · `InputStep`、`performInput(_:to:)` | 修改 | 协议加 `screenshotAfterInput`（默认 `nil`）；`performInput` 动作后按需等待、截图、合并输出 | 单条命令的入口 | 1 |
| `Sources/DeviceUseCommand/CommandOutput.swift` · `ActionResult`、`CommandEnvelope.Failure`、`CommandOutput` | 修改 | `ActionResult.screenshot`、`Failure.inputDelivered`（`nil` 不输出）；渲染“动作成功、截图失败” | 输出契约 | 1、2 |
| `Sources/DeviceUseCommand/Commands/*.swift`（除 `ScreenshotCommand`、`DevicesCommand`、`RunCommand`） | 修改 | 十六个命令各加 `@OptionGroup var screenshotOptions` 与返回它的 `screenshotAfterInput` | 选项出现在每个命令的 `--help` 里 | 1 |
| `Sources/DeviceUseCommand/Script/ScriptRunner.swift` · `ScriptRunner`、`StepResult` | 修改 | 步骤后按需截图；`StepResult.screenshot` | 脚本里同样可用 | 2 |
| `Tests/DeviceUseCommandTests/InputStepTests.swift` · `TimedScreenshotDevicectl`；`Tests/DeviceUseCommandTests/TemporaryFolder.swift` | 新增 | 记录截图时刻、可注入失败的替身；测试共用的临时文件夹 | 测试等待与“截图失败”分支；现有 `RecordingDevicectl` 已能返回指定尺寸，没有改 | 1 |
| `Tests/DeviceUseCommandTests/InputStepTests.swift`、`RunCommandTests.swift`、`CommandLineParsingTests.swift`、`InputScriptParsingTests.swift` | 修改 | 输出、失败、脚本、解析用例；超过一天的秒数与文件夹路径的用法错误 | 回归保护 | 1、2 |
| `Sources/DeviceUseCommand/Options.swift` · `secondsDuration(_:optionName:allowingZero:)`、`SessionOptions`、`TouchKeyframeArgument`；`ScreenshotDestination.swift` · `init(validating:)` | 修改 | 秒数上限一天；截图路径本身是文件夹时报用法错误 | 自审发现：极大的秒数会让 `Duration.seconds(_:)` 崩溃，`--screenshot` 时要到输入送达之后才崩；文件夹路径要到写文件时才失败 | 自审 |
| `Documentations/Guides/CommandLineUsage.md` | 修改 | 新增“发完输入顺手截图”一节；`run` 一节注明脚本行可用 | 文档与代码同批 | 3 |
| `README.md` | 修改 | 命令概览加两个选项 | 同上 | 3 |
| `AgentPlugins/device-use/skills/device-use-cli/SKILL.md` | 修改 | 第 2 节的循环改为“操作带 `--screenshot`”，去掉 `sleep 1`；preflight 最低版本 | agent 用法改变 | 3 |
| `AgentPlugins/device-use/.claude-plugin/plugin.json`、`.codex-plugin/plugin.json` | 修改 | 两份 `version` 同时升 | skill 改了 | 3 |
| `Sources/DeviceUseCommand/DeviceUseCommandLine.swift` | 修改 | `version` 升一个次版本（落地时以 `main` 上的版本为准） | skill 要用新选项 | 3 |

## 架构图

```text
DeviceUseCommand
  protocol InputStep
    options: SessionOptions
+   screenshotAfterInput: ScreenshotAfterInputOptions?      (default nil)
    perform(on:) -> String

  performInput(_:to:clock:startSession:)
    InputSession(device:)
    step.perform(on: session)
+   if let screenshotAfterInput:
+     clock.sleep(for: delay)
+     ScreenshotDestination.capture(from: session) -> ScreenshotRecord
    print ActionResult (+ screenshot)

  ScriptRunner.run(_:)
    for step: perform(on:)
+             then the same capture when the line has --screenshot

  ScreenshotCommand
-   own folder check and write
+   ScreenshotDestination
```

## 界面原型图

无：命令行工具，没有界面布局。

## 详细设计

```swift
/// `--screenshot` and `--screenshot-delay`: a screenshot taken after the step's input was delivered.
struct ScreenshotAfterInputOptions: ParsableArguments {
    @Option(help: "Save a full-resolution screenshot here after the input was delivered. An existing file is replaced; the folder must exist.")
    var screenshot: String?

    @Option(name: .customLong("screenshot-delay"), help: "Seconds to wait between the input and the screenshot (default 0.5).")
    var screenshotDelay: Double?

    func validate() throws
    // --screenshot-delay without --screenshot -> ValidationError
    // delay must be finite and >= 0
    // the folder of --screenshot must exist (ScreenshotDestination.validate)

    /// `nil` when no screenshot was asked for.
    var request: ScreenshotRequest? { get }
}

struct ScreenshotRequest: Equatable {
    var destination: ScreenshotDestination
    var delay: Duration          // .milliseconds(500) by default
}

/// Where a screenshot is written, checked before the session starts.
struct ScreenshotDestination: Equatable {
    var path: String
    init(validating path: String) throws    // ValidationError when the folder is missing or the path names a folder
    func capture(from session: InputSession) async throws -> ScreenshotRecord
}

/// What a saved screenshot reports, in results and JSON.
struct ScreenshotRecord: Encodable, Equatable {
    var path: String
    var pixelWidth: Int
    var pixelHeight: Int
    var landscape: Bool          // reported by the result, not encoded inside the screenshot object
}

protocol InputStep: ParsableCommand {
    var options: SessionOptions { get }
    var screenshotAfterInput: ScreenshotAfterInputOptions? { get }   // extension default: nil
    var readsStandardInput: Bool { get }
    func perform(on session: InputSession) async throws -> String
}

struct ActionResult: Encodable, Equatable {
    var action: String
    var device: String
    var detail: String
    var landscape: Bool?                   // set by screenshot and by --screenshot; omitted when nil
    var screenshot: ScreenshotRecord?      // omitted from JSON when nil
}

struct StepResult: Encodable, Equatable {
    var line: Int
    var action: String
    var detail: String
    var screenshot: ScreenshotRecord?
}

extension CommandEnvelope.Failure {
    /// Set when the step's input reached the device and only the screenshot after it failed.
    var inputDelivered: Bool?
}
```

`ScreenshotRequest.capture(afterInputDescribedAs:from:clock:)` 先等待再截图，单条命令与脚本共用；任何失败（包括等待被取消）都包成 `ScreenshotAfterInputFailure { actionDetail, underlyingError }`。`CommandOutput.failureFields` 一处渲染：错误码取底层错误的码（通常是 `devicectlFailed`），说明写 `<动作>, but the screenshot failed: <原因>`，`inputDelivered` 为 `true`。脚本里截图失败时这一步不计入 `completedSteps`，人读输出照旧是 `Error: line N: … (M of K steps ran.)`。时钟由调用方注入，测试用 `ImmediateClock`。

## 影响

### 源码兼容性（source compatibility）

纯新增：库不变；命令行只加选项，不写这两个选项时输出与退出码一字不变。`--json` 成功结果只在要了截图时多一个键。

### 下游影响

- 本仓库：`DeviceUseCommand` 及其测试；`TestingSupport` 的 `RecordingDevicectl`。
- agent 插件：skill 的循环改写，要更新插件。
- 已知下游仓库：无。

## 落地步骤

1. **单条命令的 `--screenshot`**（已完成） —— 改动地图第 1–6、8、9 行
   - 依赖：无
   - 行为：
     - `screenshotOptionSavesAPNGAfterTheInput`
     - `screenshotIsTakenAfterTheDelay`
     - `screenshotDelayWithoutScreenshotIsAUsageError`
     - `missingScreenshotFolderIsAUsageErrorBeforeConnecting`
     - `jsonIncludesScreenshotOnlyWhenRequested`
     - `screenshotCommandStillWritesTheSameFile`
     - `everyStepCommandExceptScreenshotOffersTheOption`
   - 验收：真机、不发输入：`time device-use orientation --device <udid> --screenshot /tmp/after.png` → 退出码 0，`sips -g pixelWidth -g pixelHeight /tmp/after.png` 为 828 × 1792，总耗时小于分开执行 `device-use orientation` 与 `device-use screenshot` 两条之和
   - 证据：`device-use orientation --device <udid> --screenshot /tmp/after.png` → 退出码 0，`Saved the screenshot (828 × 1792 pixels)`，`sips` 核对 828 × 1792；合并命令 2.35–2.49 秒（默认 0.5 秒等待；`--screenshot-delay 0` 时 1.81–1.89 秒），分开跑 `orientation` 加 `screenshot` 2.5–2.6 秒；全部测试退出码 0。

2. **截图失败与脚本里的截图**（已完成） —— 第 5、7、9 行
   - 依赖：步骤 1
   - 行为：
     - `failedScreenshotSaysTheInputWasDelivered`
     - `failedScreenshotJSONHasInputDelivered`
     - `failedActionTakesNoScreenshot`
     - `scriptStepSavesItsScreenshot`
     - `scriptChecksScreenshotFoldersBeforeConnecting`
   - 验收：`printf 'orientation --screenshot /nonexistent/a.png\n' | device-use run --device <udid>` → 退出码 64，`line 1:` 开头，没有连接设备；真机、不发输入：`printf 'orientation --screenshot /tmp/a.png\norientation --screenshot /tmp/b.png --screenshot-delay 0\n' | device-use run --device <udid> --json` → 退出码 0，两步各带 `screenshot`
   - 证据：`printf 'orientation --screenshot /nonexistent/a.png\n' | device-use run --device <udid>` → 退出码 64，`Error: line 1: The folder for /nonexistent/a.png does not exist.`（0.04 秒，没有连接）；两行 `orientation --screenshot` 的脚本加 `--json` → 退出码 0，两步各带 828 × 1792 的 `screenshot`；全部测试退出码 0。

3. **文档、skill 与版本**（已完成） —— 第 11–15 行
   - 依赖：步骤 2
   - 行为：
     - 使用指南、README、skill 写明两个选项与失败语义
     - 两份 `plugin.json` 的 `version` 相同且都升了
     - skill 的 preflight 版本等于 `device-use --version`
   - 验收：`claude-isolated plugin validate AgentPlugins/device-use` 与 `claude-isolated plugin validate .claude-plugin/marketplace.json --strict` 都通过；skill 里的命令对照 `--help` 核对过
   - 证据：`claude-isolated plugin validate` 两条 → 退出码 0；`device-use --version` → 0.6.0，两份 `plugin.json` 都是 0.6.0；十六个步骤命令的 `--help` 都有 `--screenshot`，`screenshot`、`devices`、`run` 没有；全部测试退出码 0。

C1. **检查点：真机上带输入的一次完整循环**（已完成） —— 依赖：步骤 1–3。**要往真机发输入，实现时先征得用户同意。**
   - 验收：`device-use button home --device <udid> --screenshot /tmp/home.png` → 截图是主屏幕；`device-use tap <设置图标的坐标> --device <udid> --screenshot /tmp/settings.png` → 截图里已是设置 App 的首页（0.5 秒默认等待够用）；最后 `button home`
   - 证据：iPhone 11：`button home --screenshot /tmp/home.png` → 截图是主屏幕；`tap 129 1025 --screenshot /tmp/settings.png`（设置图标）→ 默认 0.5 秒后的截图已是设置首页（大标题“设置”、飞行模式、无线局域网、蓝牙都在）；最后 `button home`。

## 实测结果

- 最终验证：`queued-build swift test` → 退出码 0；`claude-isolated plugin validate` 两条都通过。
- 真机（iPhone 11，iOS 27.2.1）：点开设置后默认 0.5 秒截下的图已是设置首页，见 C1。

| 做法 | 耗时（秒） |
|---|---|
| `orientation --screenshot`，默认等 0.5 秒 | 2.35–2.49 |
| `orientation --screenshot --screenshot-delay 0` | 1.81–1.89 |
| 分开跑 `orientation` 与 `screenshot` | 2.5–2.6 |

- 与预期不符：带默认等待时只比分开跑快 0.1–0.2 秒；收益主要是少一轮工具调用，以及 agent 不再自己 `sleep 1`。

## 后续项

- **截图不连远程 HID**、**常驻进程**：见非目标，留给常驻进程提案。

## 决策日志

| 日期 | 变更 | 说明 |
|------|------|------|
| 2026-12-15 | Created as Draft | 易用性评估时列出的改进之一：agent 的每一步都要“操作”和“截图”两条命令、两轮工具调用 |
| 2026-12-15 | 可选工序：用了带验收、做小实验，没用独立方案对比 | 小实验只针对截图找字提案；本提案没有需要实验的技术未知 |
| 2026-12-15 | 默认等 0.5 秒再截图，可用 `--screenshot-delay` 改 | 覆盖常见的导航与键盘动画；加载类等待由调用方加大或改用 `wait-for-text` |
| 2026-12-15 | 截图失败时明说输入已送达，JSON 加 `inputDelivered` | 防止调用方把已经生效的点击再发一次 |
| 2026-12-15 | 用户批准，开始实现 | 状态改为 Accepted；可选工序（实现）：每步交给 subagent，照提案跑验收；真机验收已获授权发输入、改剪贴板，卸载哪个 App 到时再问 |
| 2026-12-15 | 命令里的选项组叫 `screenshotOptions`，协议要求的 `screenshotAfterInput` 是返回它的计算属性；`performInput` 加可注入的时钟 | 协议要求可选类型且默认 `nil`，直接用非可选的 `@OptionGroup` 会被默认实现顶替、选项被悄悄忽略；覆盖测试经协议读取，漏写的命令会失败 |
| 2026-12-15 | `--screenshot` 截到横屏图时带上横屏提示与顶层 `landscape` | 横屏坐标换算提案已先落地，与 `screenshot` 命令的输出形状一致 |
| 2026-12-15 | 实测：带默认 0.5 秒等待的合并命令只比分开跑两条快 0.1–0.2 秒 | 收益主要在少一轮工具调用、省掉 agent 自己的 `sleep 1`；不等待时快约 0.7 秒 |
| 2026-12-15 | 脚本里截图失败的那一步不计入 `completedSteps`，但 JSON 带 `inputDelivered: true` | 与“遇到第一个失败的步骤就停”一致；调用方据 `inputDelivered` 知道这一步的输入已送达、不要重做 |
| 2026-12-15 | 脚本步骤的截图不带横屏提示与 `landscape` | 与脚本里的 `screenshot` 步骤一致；脚本不读输出做判断 |
| 2026-12-15 | 自审第 1 轮：所有命令行秒数上限一天（86400），截图路径是已有文件夹时报用法错误；修正 `InputStep` 文档链接与改动地图 | `--screenshot-delay 1e21` 会在输入送达后让进程崩溃；横向排查发现 `--duration`、`--hold`、`wait`、关键帧时长、`--settle-duration` 同类（崩在发输入之前，基线已有），一并修；回归测试 `screenshotDelayLongerThanADayIsAUsageError`、`durationsLongerThanADayAreUsageErrors`、`waitLongerThanADayIsASyntaxError`、`screenshotPathThatIsAFolderIsAUsageError` |
| 2026-12-15 | 自审第 2 轮：以斜杠结尾的截图路径报用法错误；修正步骤 3 的行号与详细设计的注释 | `--screenshot /tmp/不存在的名字/` 原本能通过检查、到输入送达后才失败；回归测试 `screenshotPathEndingInASlashIsAUsageError` |
| 2026-12-15 | 自审三轮，第 3 轮 clean；之后又补了空截图路径的用法错误，并把提案、指南里没跟上代码的几处改正 | 第 3 轮的两条建议：空路径会漏过检查（回归测试 `emptyScreenshotPathIsAUsageError`）、文档漂移；这两处修了但没复审 |
| 2026-12-15 | 实现完成，待用户看过后收尾 | 文档判断：使用指南、README、skill 已随实现更新；没有新术语，实现说明不用改 |
| 2026-12-15 | Implemented | 用户试用后决定收尾；编号 0007，与 0006、0008–0010 一起推送到 `main`。配套文档已随实现更新，没有新术语 |
