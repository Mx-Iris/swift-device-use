# 0010 - 自动判断界面方向：坐标命令默认按屏幕当前方向换算

- **状态**: Implemented
- **作者**: JH
- **创建日期**: 2026-12-15
- **最后更新**: 2026-12-15
- **所属愿景**: 无
- **关联提案**: [横屏截图上读的坐标由 device-use 自己换算](0006-landscape-coordinates.md)（本提案把它的显式参数改为默认自动，“自动判断方向”是它的后续项）；[截图找字](0009-screen-text-recognition.md)（`tap --text`、`find-text`、`paste --allow-prompt` 的横屏处理随之改变）
- **实现分支 / PR**: `feature/automatic-orientation`
- **配套文档**: [使用指南](../Guides/CommandLineUsage.md)“截图”一节的横屏部分与 `run` 一节、[实现说明](../Internal/CoreDeviceBinding.md)
- **网页版**: 同目录同名的 `.html`

## 摘要

坐标命令和找字命令不写 `--orientation` 时，device-use 读设备显示器当前的界面方向，自动把截图上读的坐标换算成原生竖屏；写了具体方向的照旧以写的为准。agent 横屏时不用再记着带方向参数，`paste --allow-prompt` 在横屏下也能点掉确认框。脚本里每个坐标步骤前都重新读方向，脚本中途转屏也不会算错。

## 动机

- **显式参数仍要 agent 记着写。** 横屏提案落地后，横屏截图上的坐标要带 `--orientation landscape-left` 之类；忘了写就按竖屏换算、点错位置。现在靠 `screenshot` 的横屏提示与“截图横着而方向是竖屏就报错”两道防线，仍要多一轮来回。
- **当初不自动判断的理由已被推翻。** 横屏提案写的是“设备平放时设备方向是 face up、App 不随设备转时设备方向与界面不一致，自动判断会算错”。真机检查（横屏提案 C1）证实：设备方向字段确实会错，但**显示器的 `currentOrientation` 跟着界面转**——Safari 横屏左是 `rot270`、横屏右是 `rot90`，不转屏的主屏幕在设备横放时仍是 `rot0`。而会话启动时已经读了它（`ScreenGeometry.rotationFromNativeOrientation`），只是没用上。
- **横屏下有两处只能报错。** `paste --allow-prompt` 遇到横屏截图上的确认框时报 `locationOutOfBounds`、不点（库拿不到界面方向）；`tap --text`、`find-text` 横屏时必须带方向。知道方向后这些都能直接做。

## 前期调研

- **现状代码**
  - `Sources/DeviceUse/ScreenGeometry.swift`：`init?(_ display:)` 把 devicectl 的 `currentOrientation`（`rot0` 之类）解析成 `rotationFromNativeOrientation`（0、90、180、270），会话启动时经 `DevicectlClient.primaryDisplayGeometry(ofDevice:)` 读一次，存进 `InputSession.screen`；没有任何地方用它。
  - `Sources/DeviceUseCommand/Options.swift`：`ScreenOrientationOption`（`--orientation`，默认 `portrait`）被 `CoordinateFrameOptions`（八个坐标命令）、`TargetArguments`（`tap`、`double-tap`、`long-press` 的 `--text`）和 `find-text` 共用。
  - `Sources/DeviceUseCommand/ScreenshotDestination.swift`：`Screenshot.checkOrientation(_:allowingPortraitForLandscape:)` 在截图横竖与 `--orientation` 不一致时报 `locationOutOfBounds`；`ScreenshotRecord.landscapeHint` 是 `screenshot` 的横屏提示。
  - `Sources/DeviceUse/InputSession.swift`：`checkPastePrompt` 在截图横着时报 `locationOutOfBounds`、不点“允许”。
  - `Sources/DeviceUseCommand/Script/ScriptRunner.swift`：整份脚本共用一个会话，`InputSession.screen` 是会话启动时的值。
- **小实验：显示器方向字段多久跟上界面，截图多久跟上** —— 做法：iPhone 11（iOS 27.2.1）前台开 Safari，用 `devicectl device orientation set` 依次切到 `landscapeLeft`、`portrait`、`landscapeRight`、`portrait`，每次切换后连续读 `devicectl device info displays` 六次，另一轮每次切换后连续截图；结论：
  - 字段在切换命令返回后的第一次读取（约 0.6 秒）就已是目标值，此后稳定：`landscapeLeft` → `rot270`，`landscapeRight` → `rot90`，`portrait` → `rot0`。
  - 截图比字段慢：一次切回竖屏后立刻截的图仍是 1792 × 828（横），同时字段已是 `rot0`；另一轮在约 1 秒时截的图都已跟上。转屏后约 1 秒内，截图与字段可能对不上。
  - 每读一次 `device info displays` 约 0.3 秒。
  - 证据：`devicectl device orientation set … landscapeLeft` 后读取 → `landscapeLeft 0.59 rot270`；切回 `portrait` 后立刻截图 → `rot0` 与 `pixelWidth: 1792 pixelHeight: 828`。实验在 `/tmp/spikes/orientation-timing/`，与项目代码无关，没有开分支。
- **换算方向的对应**：`rot0` → `portrait`，`rot90` → `landscape-right`，`rot270` → `landscape-left`（与横屏提案 C1 一致）；`rot180` → `portrait-upside-down`【推测，按几何推得，没有 iPad 验证】。

## 提议方案

### 命令行

- `--orientation` 多一个取值 `auto`，并成为默认值。`auto` 表示“按设备显示器当前的界面方向”；写 `portrait`、`landscape-left` 等具体方向时照旧以写的为准（例如坐标来自旧截图、界面已经转回去了）。`face-up`、`face-down` 仍是用法错误。
- **单条命令**：用会话启动时读到的方向，不增加耗时。
- **`run` 脚本**：每个用 `auto` 的坐标步骤执行前都重新读一次方向（约 0.3 秒）；写了具体方向的步骤、不带坐标的步骤不读。
- **自己截图的命令**（`tap --text`、`double-tap --text`、`long-press --text`、`find-text`）：截图后读一次方向，与截图的横竖对照；对不上（正在转屏）就等 1 秒重新截图、重读一次，仍对不上报 `locationOutOfBounds`，说明“界面正在转向，稍后重试”。对得上就按读到的方向换算。
- **`paste --allow-prompt`**：确认框在、要点“允许”时，按同样的办法读一次方向再换算点击位置，横屏与 iPad 倒置都能点对；没有确认框时不读。
- **输出**：位置描述在非竖屏时照旧带方向（`Tapped pixel (896.0, 66.0) in landscape-left`），方向来自自动判断时也一样。`screenshot` 截到横屏图时的提示改为说明坐标会自动换算、只有界面已转向别处时才需要写 `--orientation`；`--json` 的 `landscape` 不变，另加 `orientation`（当时的界面方向）。

### 库

- `ScreenOrientation` 加从显示器旋转角度构造的可失败构造器（0、90、180、270 之外为 `nil`）。
- `InputSession` 加 `screenOrientation`（`get async throws`，每次读设备，约 0.3 秒），以及会话启动时的值 `screenOrientationAtStart`（不耗时）。
- `ScreenLocation` 保持显式方向、默认 `.portrait`，不改语义：库的调用方要自动判断时，自己读 `screenOrientation` 再传进去。
- `paste(_:options:)` 的横屏确认框改为读方向后点击。

### 非目标

- **库的 `ScreenLocation` 默认改为自动**：它是纯值，构造时没有会话，改默认会让同一段代码的含义取决于调用时的界面；保持显式。
- **用 CoreDevice 私有接口读方向**（可能比 devicectl 快）：项目分工是私有 API 只用于发输入；0.3 秒可以接受。
- **识别 iPad 的 `rot180`**：照几何对应，不另外核实（没有 iPad）。
- **截图时同时记下方向，事后换算旧截图上的坐标**：命令行不保存截图历史；坐标来自旧截图时由调用方写具体方向。

## 改动地图

| 文件 / 类型 | 动作 | 改什么 | 为什么 | 步骤 |
|---|---|---|---|---|
| `Sources/DeviceUse/ScreenOrientation.swift` · `ScreenOrientation` | 修改 | 新增 `init?(rotationFromNativeOrientation:)` | 从显示器的角度得到方向 | 1 |
| `Sources/DeviceUse/ScreenGeometry.swift` · `ScreenGeometry` | 修改 | 新增 `screenOrientation`（由 `rotationFromNativeOrientation` 得到）；文档注释写明它跟着界面转 | 单条命令复用会话启动时的值 | 1 |
| `Sources/DeviceUse/InputSession.swift` · `InputSession` | 修改 | 新增 `screenOrientation`（读设备）与 `screenOrientationAtStart` | 库的公开入口 | 1 |
| `Tests/DeviceUseTests/ScreenLocationTests.swift`、`InputSessionScreenTests.swift` | 修改 | 角度与方向的对应、每次读取都问 devicectl | 回归保护 | 1 |
| `Sources/DeviceUseCommand/Options.swift` · `ScreenOrientationOption`、`CoordinateFrameOptions`、`TargetArguments` | 修改 | `--orientation` 加 `auto` 并设为默认；坐标在 `perform(on:)` 里按会话解析方向 | 命令行默认自动 | 2 |
| `Sources/DeviceUseCommand/Commands/TouchCommands.swift` | 修改 | 八个坐标命令改用解析后的方向 | 同上 | 2 |
| `Tests/DeviceUseCommandTests/CommandLineParsingTests.swift`、`InputStepTests.swift` | 修改 | 默认 `auto`、显式方向优先、横屏会话下的换算 | 回归保护 | 2 |
| `Sources/DeviceUseCommand/Script/ScriptRunner.swift` · `ScriptRunner` | 修改 | 用 `auto` 的坐标步骤前读一次方向，交给这一步 | 脚本中途转屏不算错 | 3 |
| `Tests/DeviceUseCommandTests/ScriptRunnerTests.swift` 或 `RunCommandTests.swift` | 修改 | 方向在两步之间变化、显式方向的行不读 | 回归保护 | 3 |
| `Sources/DeviceUseCommand/ScreenshotDestination.swift` · `ScreenshotRecord`；`Sources/DeviceUse/InputSession.swift` · `readTextOnScreenInInterfaceOrientation(languages:)`、`OrientedTextOnScreen` | 修改 / 新增 | 截图、读方向、对照横竖，对不上等 1 秒重做一次（库里，命令行与粘贴共用）；横屏提示改写；JSON 加 `orientation` | 自己截图的命令与粘贴确认框都要用，粘贴在库里用不到命令行模块 | 4 |
| `Sources/DeviceUseCommand/Commands/TextCommands.swift`、`ScreenshotCommand.swift` | 修改 | `find-text`、`--text` 改用自动方向 | 同上 | 4 |
| `Sources/DeviceUse/InputSession.swift` · `checkPastePrompt` | 修改 | 横屏确认框读方向后点“允许” | 去掉横屏下只能报错的限制 | 4 |
| `Tests/DeviceUseCommandTests/TextCommandTests.swift`、`Tests/DeviceUseTests/InputSessionPasteTests.swift` | 修改 | 横屏自动换算、转屏中重试、横屏确认框被点掉 | 回归保护 | 4 |
| `Documentations/Guides/CommandLineUsage.md` | 修改 | 横屏一节改为默认自动、何时写具体方向；脚本的读取开销；粘贴横屏 | 文档与代码同一次落地 | 5 |
| `Documentations/Internal/CoreDeviceBinding.md` | 修改 | 方向来自显示器字段、与截图的时差、后续工作去掉自动判断 | 维护者要知道依据 | 5 |
| `README.md` | 修改 | 坐标说明 | 同上 | 5 |
| `AgentPlugins/device-use/skills/device-use-cli/SKILL.md`、`references/troubleshooting.md` | 修改 | Landscape 一节改写：默认自动，坐标来自旧截图时才写方向；preflight 最低版本 | agent 用法改变 | 5 |
| `AgentPlugins/device-use/.claude-plugin/plugin.json`、`.codex-plugin/plugin.json` | 修改 | 两份 `version` 同时升 | skill 改了 | 5 |
| `Sources/DeviceUseCommand/DeviceUseCommandLine.swift` | 修改 | `version` 升一个次版本（落地时以 `main` 上的版本为准） | 默认行为改变，skill 要求新版本 | 5 |

## 架构图

```text
DeviceUse
  ScreenGeometry
    rotationFromNativeOrientation          (read at session start, unused before)
+   screenOrientation -> ScreenOrientation?
  ScreenOrientation
+   init?(rotationFromNativeOrientation:)  0 / 90 / 180 / 270
  InputSession
+   screenOrientationAtStart               from screen, no cost
+   screenOrientation (async)              devicectl device info displays, ~0.3 s
~   checkPastePrompt                       landscape prompt: read orientation, tap Allow

DeviceUseCommand
  ScreenOrientationOption --orientation
~   auto (default) | portrait | portrait-upside-down | landscape-left | landscape-right
  single command:   auto -> session.screenOrientationAtStart
  run script:       auto -> ScriptRunner reads session.screenOrientation before the step
  --text / find-text: screenshot -> read orientation -> shape agrees? (retry once after 1 s)
```

```text
device-use run <<EOF
  launch com.example.Game          # the app turns to landscape
  tap 896 66                        # auto
EOF
  ScriptRunner
    step 1: launch                  (no coordinates, no reading)
    step 2: tap, orientation auto
      -> session.screenOrientation  devicectl displays -> rot270 -> landscape-left
      -> ScreenLocation.pixels(x: 896, y: 66, orientation: .landscapeLeft)
      -> InputSession.tap(at:)      unchanged
```

## 界面原型图

无：命令行工具，没有界面布局。

## 详细设计

```swift
extension ScreenOrientation {
    /// The orientation of an interface turned `degrees` clockwise from the native one, as a display reports
    /// it: 0 portrait, 90 landscape-right, 180 portrait-upside-down, 270 landscape-left; `nil` otherwise.
    public init?(rotationFromNativeOrientation degrees: Int)
}

extension ScreenGeometry {
    /// How the interface was turned when the geometry was read; `nil` for an angle the display did not report
    /// as a quarter turn.
    public var screenOrientation: ScreenOrientation? { get }
}

extension InputSession {
    /// How the interface is turned now, read from the device's primary display (about 0.3 seconds).
    public var screenOrientation: ScreenOrientation { get async throws }
    /// How the interface was turned when the session started; reading it costs nothing.
    public nonisolated var screenOrientationAtStart: ScreenOrientation { get }
}
```

`screenOrientation` 读 `devicectl device info displays` 的主显示器；角度不是四个之一时抛 `devicectlFailed`。`screenOrientationAtStart` 在角度不认识时退回 `.portrait`。

命令行：

```swift
/// `--orientation`: how to read the coordinates, a screenshot's orientation or `auto`.
enum CoordinateOrientation: Equatable {
    case automatic
    case fixed(ScreenOrientation)
}

struct ScreenOrientationOption: ParsableArguments {
    var orientation: CoordinateOrientation = .automatic     // auto | portrait | landscape-left | …
    /// The orientation to read coordinates in on `session`: the fixed one, or the session's.
    func resolved(on session: InputSession, freshly: Bool) async throws -> ScreenOrientation
}
```

`freshly` 为 `true`（脚本里的步骤）时读 `screenOrientation`，否则用 `screenOrientationAtStart`。`InputStep` 增加一个由 `ScriptRunner` 设置的“要现读方向”的上下文，单条命令不设。

自己截图的命令：截图 → 读 `screenOrientation` → 截图宽大于高与方向是否横屏一致 → 一致则换算；不一致等 1 秒（会话时钟）重做一次，仍不一致报 `locationOutOfBounds`：`The interface is turning (the screenshot is 828 × 1792 but the display reports landscape-left); try again.`

## 影响

### 源码兼容性（source compatibility）

- 库：纯新增（`ScreenOrientation.init?(rotationFromNativeOrientation:)`、`ScreenGeometry.screenOrientation`、`InputSession.screenOrientation` 与 `screenOrientationAtStart`），`ScreenLocation` 不变。
- 命令行：**默认行为改变**。界面横屏时，不写 `--orientation` 的坐标以前按竖屏解释（横屏提案前要调用方手算成竖屏坐标），现在按横屏截图解释。仍要传竖屏坐标的调用方写 `--orientation portrait`。竖屏界面下行为不变。横屏提案的 0.5.0 起的版本都还没有推送发布，受影响的主要是照 0.4.0 及以前的 skill 手算换算的旧脚本。

### 下游影响

- 本仓库：`DeviceUse`、`DeviceUseCommand` 及其测试。
- agent 插件：skill 的 Landscape 一节改写，preflight 要求新版本。
- 已知下游仓库：无。

## 落地步骤

1. **库：从显示器得到界面方向**（已完成） —— 改动地图第 1–4 行
   - 依赖：无
   - 行为：
     - `quarterTurnsMapToScreenOrientations`
     - `otherAnglesHaveNoScreenOrientation`
     - `screenOrientationAtStartComesFromTheSessionGeometry`
     - `screenOrientationReadsTheDisplayEachTime`
   - 验收：`queued-build swift test --filter "ScreenLocationTests|InputSessionScreenTests"` → 退出码 0（只有单元测试）
   - 证据：`queued-build swift test --filter "ScreenLocationTests|InputSessionScreenTests"` → 退出码 0（四个角度的对应、其他角度为 `nil`、启动时的值不调 devicectl、每次读取都问 devicectl、不认识的角度报 `devicectlFailed`）；写实现前编译失败。

2. **命令行：`--orientation auto` 为默认**（已完成） —— 第 5–7 行
   - 依赖：步骤 1
   - 行为：
     - `orientationDefaultsToAuto`
     - `autoUsesTheSessionOrientationAtStart`
     - `fixedOrientationOverridesAuto`
     - `faceUpIsStillAUsageError`
   - 验收：单元测试（记录用的会话报告 `rot270` 时，`tap 896 66` 换成 `(762, 896)`）；`device-use tap 1 2 --orientation auto --device nonexistent` → 退出码 1、`deviceNotFound`（说明解析通过）
   - 证据：会话报 `rot270` 时 `tap 896 66` 落在 (762, 896) 且不调 devicectl（`autoUsesTheSessionOrientationAtStart`）；`device-use tap 1 2 --orientation auto --device nonexistent` → 退出码 1、`deviceNotFound`；全部测试退出码 0。

3. **脚本里每个坐标步骤前重读方向**（已完成） —— 第 8–9 行
   - 依赖：步骤 2
   - 行为：
     - `scriptReadsTheOrientationBeforeEachAutoCoordinateStep`
     - `scriptStepWithAFixedOrientationReadsNothing`
     - `scriptFollowsARotationBetweenSteps`
   - 验收：单元测试（devicectl 替身在两步之间把角度从 0 改成 270，第二步按横屏换算）
   - 证据：`scriptFollowsARotationBetweenSteps`：替身在两步之间把角度从 0 改成 270，第二步落在 (762, 896)；写了具体方向的行、`key`、`wait` 不读；全部测试退出码 0。

4. **自己截图的命令与粘贴确认框**（已完成） —— 第 10–13 行
   - 依赖：步骤 2
   - 行为：
     - `tapTextOnALandscapeScreenUsesTheReadOrientation`
     - `findTextOnALandscapeScreenListsPortraitCoordinates`
     - `shapeDisagreeingWithTheOrientationIsRetriedOnce`
     - `shapeStillDisagreeingFailsWithLocationOutOfBounds`
     - `landscapePastePromptIsAllowed`
     - `screenshotHintSaysCoordinatesAreConverted`
   - 验收：单元测试（识别器与 devicectl 替身给出横屏截图与角度）
   - 证据：`TextCommandTests`、`InputSessionPasteTests`、`ScreenshotCommandTests` 覆盖横屏下 `tap --text`、`find-text` 自动换算、横竖不一致等 1 秒重试一次再报错、横屏确认框读方向后被点掉、新横屏提示与 JSON 的 `orientation`；全部测试退出码 0。

C1. **检查点：真机上不写方向也点得准**（已完成） —— 依赖：步骤 2–4。**要往真机发输入，实现时先征得用户同意。**
   - 验收：Safari 在 `landscape-left`：`screenshot` 后不带 `--orientation` 点地址栏 → 进入编辑；`landscape-right` 同样；一份脚本里 `orientation landscape-left` / `tap <横屏坐标>` / `orientation portrait` / `tap <竖屏坐标>` 都点中；`tap --text` 在横屏下不带方向点中；最后 `orientation portrait`、`button home`。
   - 证据：iPhone 11、Safari：`landscape-left` 下不写方向 `tap 896 68` → `Tapped pixel (896.0, 68.0) in landscape-left`，地址栏进入编辑；一份 16 步脚本里切到 `landscape-right` 后 `tap 896 68` 与 `tap --text apple.com.cn` 都点中，切回 `portrait` 后 `tap 411 1680` 点中（三张截图都出现完整网址），共 19.7 秒；最后竖屏、回主屏幕。退出地址栏编辑要结束 Safari，Esc 不起作用。

5. **文档、skill 与版本**（已完成） —— 第 14–19 行
   - 依赖：C1
   - 行为：
     - 使用指南、实现说明、README、skill 写明默认自动与何时写具体方向
     - 两份 `plugin.json` 的 `version` 相同且都升了
     - skill 的 preflight 版本等于 `device-use --version`
   - 验收：`claude-isolated plugin validate AgentPlugins/device-use` 与 `claude-isolated plugin validate .claude-plugin/marketplace.json --strict` 都通过；skill 的命令对照 `--help` 核对过；全部测试退出码 0
   - 证据：`claude-isolated plugin validate` 两条 → 退出码 0；`device-use --version` → 0.9.0，两份 `plugin.json` 都是 0.9.0；`--orientation` 帮助写 `(default: auto)`；写了具体方向却与截图横竖不符时的报错统一为“leave --orientation out, or pass the orientation the interface is in”（断言先改、失败 4 处后转绿）；全部测试退出码 0。

## 实测结果

- 最终验证：`queued-build swift test` → 退出码 0；`claude-isolated plugin validate` 两条都通过。
- 真机（iPhone 11，iOS 27.2.1，Safari）：横屏左、横屏右、竖屏下不写方向都点中地址栏，脚本中途转屏也跟上，见 C1。

| 操作 | 耗时（秒） |
|---|---|
| 读一次显示器方向 | 约 0.3 |
| 方向字段在转屏命令返回后跟上 | 约 0.6 内 |
| 截图跟上转屏 | 最长约 1 |
| C1 的 16 步脚本（含 3 次结束、启动 Safari） | 19.7 |

- 没做的验证：iPad 上的 `rot180`。

## 后续项

- **iPad 上核实 `rot180` 与倒置**：手边有 iPad 时补做。

## 决策日志

| 日期 | 变更 | 说明 |
|------|------|------|
| 2026-12-15 | Created as Draft | 横屏提案的真机检查证实显示器的界面方向字段可靠，推翻了当初“自动判断会算错”的顾虑，用户决定为自动判断写提案 |
| 2026-12-15 | 可选工序：用了带验收、做小实验，没用独立方案对比 | 小实验回答方向字段与截图各自多久跟上转屏 |
| 2026-12-15 | 不写 `--orientation` 时默认自动，写具体方向时以写的为准（用户决定） | agent 不会再忘写方向；竖屏下行为不变 |
| 2026-12-15 | 脚本里每个用自动方向的坐标步骤前都重读一次（用户决定） | 脚本中途转屏（启动横屏 App、播放视频）也不算错；代价是每步约 0.3 秒，写了具体方向的行不读 |
| 2026-12-15 | 截图与方向字段对不上时等 1 秒重试一次再报错 | 小实验：转屏后约 1 秒内截图可能还没跟上字段 |
| 2026-12-15 | 库的 `ScreenLocation` 保持显式方向 | 它是纯值，没有会话，改默认会让含义取决于调用时的界面 |
| 2026-12-15 | 用户批准，开始实现 | 状态改为 Accepted；可选工序（实现）：每步交给 subagent，照提案跑验收；检查点 C1 的真机输入已获授权 |
| 2026-12-15 | “现读方向”用 `@TaskLocal` 的 `InputStepContext.readsScreenOrientationFreshly` 传给步骤，不改 `perform(on:)`；`--orientation` 内部存 `.automatic` 或具体名字，平放方向仍在 `validate()` 里拒绝 | 二十来个步骤与测试不用改签名；保留原有报错文字 |
| 2026-12-15 | 第 1、2 步交给同一个实现者 | 两步都小 |
| 2026-12-15 | 截图与方向的对照与重试放进库（`readTextOnScreenInInterfaceOrientation`），先对照横竖再识别文字；粘贴只在截图横着时才读方向 | 粘贴在库里用不到命令行模块；重试不白做一次识别；竖屏截图不多花 0.3 秒 |
| 2026-12-15 | 自己截图的命令在 `auto` 下一律现读方向；`find-text` 不再给横屏提示 | 截图本身是现截的，方向也应是现在的；不写方向时已自动换算 |
| 2026-12-15 | 根命令与 `orientation` 子命令的帮助、`checkOrientation` 的报错一并改为“不写方向或写界面当前的方向” | 原文还要求横屏时带 `--orientation`，与默认自动矛盾 |
| 2026-12-15 | 自审第 1 轮：脚本里的 `screenshot` 步骤不读方向；`paste --allow-prompt` 遇到确认框时总读一次方向（推翻此前“只在截图横着时读”）；方向解析规则只留一份；单条 `screenshot --json` 的 `orientation` 文档写明是命令开始时的方向 | 白读的 0.3 秒与不认识的角度会让脚本失败（回归测试 `scriptScreenshotStepReadsNoOrientation`）；iPad 倒置时点错“允许”（`upsideDownPastePromptIsAllowed`），已裁决清单相应改为已修 |
| 2026-12-15 | 自审第 2 轮：使用指南耗时一条与 skill 脚本一条改为与粘贴、找字的实际读取时机一致；转屏重试时确认框被手动点掉的情况记为不修 | 第 1 轮修粘贴时漏改的两处文字 |
| 2026-12-15 | 自审三轮；第 3 轮只报了缺测试与漏写文档，补上粘贴确认框“转屏中重截后点允许”的测试与实现说明的耗时一条 | 新测试 `promptReadWhileTurningIsTappedOnTheNewScreenshot` 在撤掉“重截后丢弃旧识别结果”那行时失败；这两处修了但没复审 |
| 2026-12-15 | 实现完成，待用户看过后收尾 | 文档判断：使用指南、实现说明、README、skill 已随实现更新；没有新术语 |
| 2026-12-15 | Implemented | 用户试用后决定收尾；编号 0010，与 0006–0009 一起推送到 `main`。配套文档已随实现更新，没有新术语 |
