# 0003 - `device-input run`：一次连接连续执行多步输入

- **状态**: Implemented
- **作者**: JH
- **创建日期**: 2026-11-26
- **最后更新**: 2026-11-26
- **所属愿景**: 无
- **关联提案**: [0001 经 CoreDevice 远程 HID 控制真机输入的库与命令行](0001-physical-device-input.md)、[0002 随库发布的 agent 插件](0002-agent-plugin.md)
- **实现分支 / PR**: `feature/run-script`
- **配套文档**: [使用指南](../Guides/CommandLineUsage.md)“一次连接执行多步：`run`”一节、[实现说明](../Internal/CoreDeviceBinding.md)、[术语表](../Glossary.md)“input script”
- **网页版**: 同目录同名的 `.html`

## 摘要

给命令行加一个子命令 `device-input run [<script>]`：从文件或标准输入读一份脚本，一行一步，每行的写法就是现有子命令去掉 `device-input` 前缀（`tap 509 818`、`type "hello"`、`key return`……），另加一个只在脚本里有的 `wait <seconds>`。整份脚本先全部解析、校验，有错就以退出码 64 报出行号，不连设备、不发任何输入；校验通过后只建一次 `InputSession`，按顺序执行每一步，遇到第一个失败的步骤就停下，报告失败的行号与已完成的步数。`--device`、`--json` 只写在 `run` 上，对整份脚本生效。库 `DeviceInput` 的公开 API 不变；命令行内部把每个输入子命令的动作抽成“在给定会话上执行”的 `InputStep`，单条命令和脚本共用这一份实现。真机冒烟时发现库里一个从第一版就有的问题（会话里后取到的输入能力会丢掉第一组事件），在本提案里一并修掉。

## 动机

- **每条命令约 1 秒，几乎全花在建会话上**：`performInput`（`Sources/DeviceInputCommand/CommandOutput.swift:54`）每次都新建 `InputSession`（同文件第 60 行），依次列设备、读屏幕尺寸、打开 CoreDevice 连接。实现说明记录的实测是每条命令约 0.95 秒花在建会话上，而一次点击本身只要 80 ms 按住加 100 ms 稳定时间。一段“点输入框 → 打字 → 回车 → 等跳转 → 翻页”的五步操作，分五条命令要 5 秒多，其中约 4 秒是重复连接。
- **命令行没有复用会话的办法**：库里复用同一个 `InputSession` 就没有这笔开销（使用指南“深入”一节），但 agent 和 shell 脚本用的是命令行，要复用只能自己写 Swift 程序。skill 的 troubleshooting（`references/troubleshooting.md` “Every command takes about a second”）现在只能告诉 agent “长序列请用 Swift 库”，等于没有办法。
- **每条命令单独建会话还会放大偶发的连接失败**：0001 收尾验证时 9 次建会话有 2 次在 devicectl 里报隧道失败（使用指南“已知限制”）。五步操作分五条命令就要五次建会话，一次连接跑完五步只冒一次这个风险。
- **这次只做批处理**：后台常驻进程（像 sim-use 的 `daemon`）能让“截图 → 操作 → 再截图”循环里的每一条命令都变快，但要管进程的启停、闲置退出与断线重连，工作量约两三倍。用户决定先做批处理，常驻进程以后另写提案，并复用本提案的 `InputStep` 重构。

## 前期调研

- **现状代码怎么走的**
  - 入口 `DeviceInputCommandLine`（`Sources/DeviceInputCommand/DeviceInputCommandLine.swift`）列出 10 个子命令：`devices` 加 9 个输入命令（`tap`、`long-press`、`swipe`、`pinch`、`rotate`、`button`、`type`、`key`、`paste`）。`version` 为 `"0.1.0"`（第 17 行）。
  - 每个输入命令的 `run()` 都是同一个形状：从参数算出位置或时长，再调 `performInput(<action>, options:) { session in …; return "<detail>" }`（`Commands/TouchCommands.swift`、`Commands/KeyboardCommands.swift`、`Commands/ButtonCommand.swift`）。闭包体就是“在一个会话上执行这一步、返回描述”，可以原样搬进一个方法。
  - 每个输入命令都带 `@OptionGroup var options: SessionOptions`（`Options.swift`）：`--device`、`--json`、隐藏的 `--settle-duration`。
  - `type`、`paste` 的文本来自参数或 `--stdin`，`run()` 里调 `readStandardInput()` 读全部标准输入（`Options.swift` 末尾）。
  - `--json` 的信封 `CommandEnvelope`（`CommandOutput.swift`）：成功 `{"ok": true, "data": …}`，失败 `{"ok": false, "error": {"code", "message"}}`，键按字母排序；`Failure` 只有 `code`、`message` 两个字段。
- **会话可以复用**：`InputSession` 的文档注释写明“Calls on one session run one after another”（`Sources/DeviceInput/InputSession.swift:18`），每个方法以 barrier 加 `settleDuration`（默认 100 ms，第 24 行）结束；`--settle-duration 0` 下五个进程各打 `12345` 全部上屏（实现说明“验证”一节），说明送达靠 barrier 本身，连续调用不需要额外间隔。
- **同一套解析器可以解析脚本行**：swift-argument-parser 1.8 的 `parseAsRoot(_:)` 接受一个字符串数组，返回解析好的子命令实例，测试里已经这样用（`Tests/DeviceInputCommandTests/CommandLineParsingTests.swift:10`）。一个子命令类型可以同时挂在多个根命令下，所以可以另建一个只含输入命令加 `wait` 的根，专门解析脚本行；参数、默认值、`validate()` 与报错文字都与单条命令一致。`ValidationError` 从 `run()` 抛出时，ArgumentParser 以退出码 64 退出并打印用法。
- **测试替身已经够用**：`InputSession.recording(transport:clock:)`（`Tests/TestingSupport/Fixtures/InputSessionFixtures.swift`）给出一个记录事件、按 `ImmediateClock` 推进时间的会话，脚本执行可以完全不连设备地测。
- **前人怎么做的**：sim-use 0.16.0 没有批处理命令；它的 `daemon start` 为每个模拟器 UDID 起一个监听 Unix socket 的前台进程，到闲置超时、收到 SIGTERM/SIGINT 或 `_stop` 请求才退出（`sim-use daemon --help`）。这是本提案没有选的那条路，见“替代方案考量”。
- **没有验证的**：同一进程里一次连接能否在长时间闲置（比如脚本里 `wait 30`）后继续送达输入，没有实测过（**推测**可以：连接对象由 `CoreDeviceInputTransport` 持有，库的设计本来就是复用会话）。落地第 5 步在真机上验证。

## 提议方案

1. **新子命令 `device-input run [<script>]`**。`<script>` 是脚本文件路径；省略或写 `-` 时读标准输入。选项只有 `--device`、`--json`（以及隐藏的 `--settle-duration`），对整份脚本生效。
2. **脚本格式**：一行一步，写法与现有子命令相同，只是不写 `device-input` 前缀。
   - 可用的步骤：`tap`、`long-press`、`swipe`、`pinch`、`rotate`、`button`、`type`、`key`、`paste`，参数与选项（`--space`、`--duration`、`--scale`、`--radians`、`--modifiers`、`--`）与同名子命令完全一致。
   - 另有 `wait <seconds>`：暂停给定秒数，不发输入，用于等动画或页面加载。
   - 拆词照 POSIX shell，但不做任何展开：空格与制表符分词；单引号内原样；双引号内只有 `\"` 与 `\\` 是转义；引号外的反斜杠转义下一个字符；不在引号里、位于词首的 `#` 起到行尾都是注释。空行与纯注释行跳过。没有变量、通配符、命令替换、续行。
   - 步骤里不能写 `--device`、`--json`、`--settle-duration`（它们属于整份脚本，写在 `run` 上），也不能用 `--stdin`（标准输入可能正是脚本本身）；`devices`、`run`、`help` 不是步骤。
3. **先校验，再连接**：整份脚本解析、校验通过后才建会话。任何一行有错（拆词失败、未知步骤、参数错误、上一条里禁止的写法），或脚本没有任何步骤、文件读不到，都以退出码 64 报出“line N: …”，一个输入都不发。
4. **执行**：只建一次 `InputSession`；按顺序执行，每步照旧以 barrier 加稳定时间结束，所以下一步开始时上一步已经送达。遇到第一个失败的步骤就停下，后面的步骤不发，退出码 1。手指与按键的收尾沿用库已有的保证（失败时抬起已按下的手指和键）。
5. **输出**：
   - 不带 `--json`：每完成一步，往标准输出打印一行 `line N: <detail>`（`detail` 与同名子命令的描述相同），全部完成后打印 `Ran K steps on <device>.`。失败时往标准错误打印 `Error: line N: <message> (M of K steps ran.)`；建会话就失败的，照单条命令打印 `Error: <message>`。
   - 带 `--json`：结束时打印一个信封。成功：`{"data": {"device": …, "steps": [{"action", "detail", "line"}, …]}, "ok": true}`。失败：`{"error": {"code", "completedSteps", "line", "message"}, "ok": false}`；建会话就失败的没有 `line` 与 `completedSteps`，与单条命令的失败信封完全相同。
6. **命令行内部重构**：每个输入子命令遵循新协议 `InputStep`，把动作搬进 `perform(on: InputSession) async throws -> String`；`run()` 只剩一行，交给改写后的 `performInput(_:)`。单条命令的参数、输出、退出码一概不变。
7. **版本号**：命令行 `version` 从 `0.1.0` 提到 `0.2.0`，让 agent 用 `device-input --version` 判断有没有 `run`；skill 改动，插件两份 `plugin.json` 的 `version` 同步从 `0.1.0` 提到 `0.2.0`。

示例：

```sh
device-input run --device "Lab iPhone" <<'EOF'
# Search for a city in Maps
tap 414 120
type "San Francisco"
key return
wait 1.5
swipe 414 1500 414 600      # scroll the results
EOF
```

```text
line 2: Tapped pixel (414.0, 120.0)
line 3: Typed 13 characters
line 4: Pressed key return
line 5: Waited 1.5 seconds
line 6: Swiped from pixel (414.0, 1500.0) to pixel (414.0, 600.0)
Ran 5 steps on Lab iPhone.
```

### 非目标

- 后台常驻进程（`daemon`）：用户决定以后另写提案，复用本提案的 `InputStep`。
- 变量、循环、条件，以及“等某个元素出现再继续”：`device-input` 不读屏幕，没有判断条件的依据；要看结果就分成几段脚本，中间截图。
- 截图步骤：截图继续交给 `devicectl device capture screenshot` 或 sim-use。
- 失败后继续执行（`--keep-going`）：后面的步骤通常依赖前面步骤造成的界面状态，失败后继续多半点错地方。
- 整份脚本共用的 `--space`：每行照旧各写各的 `--space`。
- 一份脚本里操作多台设备。
- 库 `DeviceInput` 的新 API：库的调用方本来就能复用会话。
- Ctrl-C 中断时的收尾：单条命令被中断也一样不收尾，是原有行为，不在本提案里改。

## 改动地图

| # | 文件 / 类型 | 动作 | 改什么 | 为什么 | 步骤 |
|---|---|---|---|---|---|
| 1 | `Sources/DeviceInputCommand/InputStep.swift` · `InputStep` | 新增 | 协议：`options`、`readsStandardInput`、`perform(on:)`，加 `actionName` 默认实现 | 单条命令与脚本共用一份动作实现 | 1 |
| 2 | `Sources/DeviceInputCommand/CommandOutput.swift` · `performInput` | 修改 | 从“动作名 + 闭包”改为接受一个 `InputStep`；搬进 `InputStep.swift` | 去掉 9 份重复的闭包写法 | 1 |
| 3 | `Sources/DeviceInputCommand/Commands/TouchCommands.swift` · `TapCommand` … `RotateCommand` | 修改 | 遵循 `InputStep`，闭包体搬进 `perform(on:)` | 同上 | 1 |
| 4 | `Sources/DeviceInputCommand/Commands/KeyboardCommands.swift` · `TypeCommand`、`PasteCommand`、`KeyCommand` | 修改 | 同上；`type`、`paste` 的 `readsStandardInput` 返回 `stdin`，读标准输入挪进 `perform(on:)` | 同上 | 1 |
| 5 | `Sources/DeviceInputCommand/Commands/ButtonCommand.swift` · `ButtonCommand` | 修改 | 同上 | 同上 | 1 |
| 6 | `Sources/DeviceInputCommand/Script/ScriptTokenizer.swift` · `ScriptTokenizer` | 新增 | 按提议方案第 2 条把一行拆成词 | 脚本行要拆成 ArgumentParser 能吃的数组 | 2 |
| 7 | `Sources/DeviceInputCommand/Script/InputScript.swift` · `InputScript`、`ScriptSyntaxError`、`ScriptStepParser`、`WaitStep` | 新增 | 逐行拆词、用只含输入命令加 `wait` 的根解析、检查禁止的写法，得到 `[InputScript.Step]` | 先校验后连接 | 2 |
| 8 | `Sources/DeviceInputCommand/Script/ScriptRunner.swift` · `ScriptRunner`、`StepResult`、`ScriptFailure` | 新增 | 在一个会话上按序执行，`wait` 走注入的时钟，第一个失败即停，带上行号与已完成步骤 | 执行逻辑独立于命令，测试注入记录会话与立即时钟 | 3 |
| 9 | `Sources/DeviceInputCommand/Commands/RunCommand.swift` · `RunCommand` | 新增 | 读脚本、解析、建会话、执行、输出 | 新子命令 | 4 |
| 10 | `Sources/DeviceInputCommand/CommandOutput.swift` · `CommandEnvelope.Failure`、`ScriptResult`、`OutputStreams` | 修改 / 新增 | `Failure` 加可选的 `line`、`completedSteps`（为 `nil` 时不编码）；新增 `ScriptResult { device, steps }`；新增 `OutputStreams`（标准输出、标准错误两个闭包，进程版不经缓冲直接写），`performInput` 与 `run` 都经它输出 | `run` 的 JSON 输出；测试能截下输出；管道里也能逐步看到进度 | 4 |
| 11 | `Sources/DeviceInputCommand/DeviceInputCommandLine.swift` | 修改 | 子命令列表加 `RunCommand`；`version` 改 `0.2.0`；总帮助里加一句“每条命令单独连接约 1 秒，多步请用 `run`” | 注册新命令、标出新版本 | 4 |
| 12 | `Tests/DeviceInputCommandTests/InputStepTests.swift` | 新增 | 各命令的 `perform(on:)` 在记录会话上发出的事件 | 重构不改行为 | 1 |
| 13 | `Tests/DeviceInputCommandTests/ScriptTokenizerTests.swift` | 新增 | 拆词规则 | 第 2 步的行为清单 | 2 |
| 14 | `Tests/DeviceInputCommandTests/InputScriptParsingTests.swift` | 新增 | 解析与校验规则 | 同上 | 2 |
| 15 | `Tests/DeviceInputCommandTests/ScriptRunnerTests.swift` | 新增 | 执行顺序、`wait`、失败即停 | 第 3 步的行为清单 | 3 |
| 16 | `Tests/DeviceInputCommandTests/RunCommandTests.swift` | 新增 | `run` 的参数解析、读文件、先校验后连接、人类可读与 JSON 输出、连接失败；`CommandLineParsingTests.swift` 不动 | 第 4 步的行为清单 | 4 |
| 17 | `Documentations/Guides/CommandLineUsage.md` | 修改 | 新增“连续执行多步：`run`”一节；“深入”里的耗时说明指向 `run` | 使用指南 | 5 |
| 18 | `Documentations/Internal/CoreDeviceBinding.md` | 修改 | 模块结构加 `InputStep` 与 `Script/`；验证一节记录真机冒烟结果 | 实现说明 | 5 |
| 19 | `Documentations/Glossary.md` | 修改 | 登记“输入脚本（input script）” | 新术语 | 5 |
| 20 | `README.md` | 修改 | 命令列表加 `run`，补一个 heredoc 示例 | 对外文档 | 5 |
| 21 | `AgentPlugins/device-input/skills/device-input-cli/SKILL.md` | 修改 | 命令清单加 `run` 与脚本格式；工作循环里说明“已知的固定几步用 `run`，看结果前分段” | agent 用法 | 5 |
| 22 | `AgentPlugins/device-input/skills/device-input-cli/references/troubleshooting.md` | 修改 | “Every command takes about a second”改为指向 `run` | 同上 | 5 |
| 23 | `AgentPlugins/device-input/.claude-plugin/plugin.json`、`.codex-plugin/plugin.json` | 修改 | `version` 0.1.0 → 0.2.0 | 两个工具只在版本变化时更新插件 | 5 |
| 24 | `Documentations/Evolutions/README.md`、`Documentations/README.md` | 修改 | 登记本提案 | 文档索引 | 起草时 |
| 25 | `Sources/DeviceInput/Transport/CapabilityLookupSettling.swift` · `CapabilityLookupSettling` | 新增 | 记下会话里第几次取能力，第一次之后的每次返回 0.5 秒等待 | 设备会丢掉后取到的能力刚取到就发的事件 | 5 |
| 26 | `Sources/DeviceInput/Transport/CoreDeviceInputTransport.swift` · `CoreDeviceInputTransport` | 修改 | 取到能力后按 `CapabilityLookupSettling` 等待再返回 | 同上 | 5 |
| 27 | `Tests/DeviceInputTests/CapabilityLookupSettlingTests.swift` | 新增 | 第一次取能力不等、之后每次等 0.5 秒 | 回归测试；设备上的复现命令写在实现说明里 | 5 |

## 架构图

改了什么：

```text
DeviceInputCommand
├── DeviceInputCommandLine (@main)       ~ subcommands += RunCommand; version 0.2.0
│   ├── DevicesCommand
│   ├── TapCommand … PasteCommand        ~ conform to InputStep; closure body -> perform(on:)
│   └── RunCommand                       + read script -> parse -> one session -> run
├── InputStep (protocol)                 + options, readsStandardInput, perform(on: InputSession) -> String
├── performInput(action, options, body)  - closure form, replaced by the step form below
├── performInput(_ step: some InputStep) + one session, one step, same output as before
├── CommandOutput
│   ├── CommandEnvelope.Failure          ~ + line: Int?, completedSteps: Int?
│   └── ScriptResult                     + device, steps: [StepResult]
└── Script/                              +
    ├── ScriptTokenizer                  + shell-style words, quotes, # comments, no expansion
    ├── InputScript                      + lines -> [Step]; ScriptStepParser root = input commands + WaitStep
    └── ScriptRunner                     + steps in order on one session; first failure stops

DeviceInput (library)                    public API unchanged
└── Transport/
    ├── CapabilityLookupSettling         + every capability lookup but the first waits 0.5 s
    └── CoreDeviceInputTransport         ~ asks CapabilityLookupSettling after each lookup
```

`device-input run` 的流程：

```text
device-input run --device X [script | stdin]
RunCommand.run()
├── read script text (file, or stdin when omitted / "-")
├── InputScript(parsing:)                         any error -> exit 64, nothing sent
│   └── each non-empty line
│       ├── ScriptTokenizer.words(in:)
│       ├── ScriptStepParser.parseAsRoot(words)   -> TapCommand … PasteCommand | WaitStep
│       └── reject --device / --json / --settle-duration / --stdin
├── InputSession(device:configuration:)           ~1 s, once per run
└── ScriptRunner.run(script)
    └── for step in steps
        ├── .input(step) -> step.perform(on: session)   barrier + settle (unchanged)
        ├── .wait(d)     -> clock.sleep(for: d)
        └── stepFinished(line, action, detail)          human mode prints "line N: …"
        first throw -> ScriptFailure(line, error, completed) -> exit 1
```

耗时对比（五步操作，每步约 0.2 秒）：

```text
before: 5 × device-input <step>   ≈ 5 × (0.95 s connect + 0.2 s) ≈ 5.8 s, 5 connections
after:  device-input run          ≈ 0.95 s connect + 5 × 0.2 s  ≈ 2.0 s, 1 connection
```

## 详细设计

### `InputStep`

```swift
import ArgumentParser
import DeviceInput

/// One input action of the command line: a subcommand on its own, or one line of a `run` script.
protocol InputStep: ParsableCommand {
    /// The session options given with the step. Inside a script they stay at their defaults.
    var options: SessionOptions { get }
    /// Whether the step reads its text from standard input, which a script cannot offer.
    var readsStandardInput: Bool { get }
    /// Sends the step's input through `session` and describes what it did, such as
    /// "Tapped pixel (509.0, 818.0)".
    func perform(on session: InputSession) async throws -> String
}

extension InputStep {
    var readsStandardInput: Bool { false }

    /// The name results report, the same as the subcommand's name.
    static var actionName: String { configuration.commandName ?? String(describing: Self.self) }
}

/// Starts a session, performs one step and prints the outcome. Failures print to standard error (or as
/// JSON to standard output with `--json`) and exit with status 1.
func performInput(_ step: some InputStep) async throws
```

每个命令改成这样（以 `tap` 为例）：

```swift
struct TapCommand: AsyncParsableCommand, InputStep {
    static let configuration = CommandConfiguration(commandName: "tap", abstract: "Touch the screen briefly at a point.")

    @OptionGroup var location: LocationArguments
    @OptionGroup var options: SessionOptions

    func perform(on session: InputSession) async throws -> String {
        let location = location.location
        try await session.tap(at: location)
        return "Tapped \(location)"
    }

    func run() async throws {
        try await performInput(self)
    }
}
```

`run()` 每个命令显式写一行，不靠协议扩展提供默认实现：`ParsableCommand` 自带一个打印帮助的默认 `run()`，再加一个约束扩展的默认实现容易选错重载。`TypeCommand.perform(on:)` 里写 `let text = try text ?? readStandardInput()`，`readsStandardInput` 返回 `stdin`；脚本里 `--stdin` 在解析时就被拒绝，执行时一定走参数。

### 拆词

```swift
enum ScriptTokenizer {
    struct Failure: Error, Equatable {
        var message: String
    }

    /// Splits one script line into words like a POSIX shell that performs no expansion: blanks separate
    /// words, single quotes keep everything, double quotes let `\"` and `\\` escape, a backslash outside
    /// quotes keeps the next character, and an unquoted `#` at the start of a word comments out the rest
    /// of the line. Adjacent quoted and unquoted pieces form one word.
    static func words(in line: Substring) throws(Failure) -> [String]
}
```

- 行按 `\n` 切分，行尾的 `\r` 去掉（兼容 CRLF）。
- `""` 与 `''` 产生一个空词（`type ""` 与单条命令 `device-input type ""` 行为相同）。
- 未闭合的引号、行尾孤立的反斜杠报错：`unterminated double quote`、`unterminated single quote`、`backslash at the end of the line`。
- 双引号里的 `\n` 不是换行，与 shell 一致（单条命令 `device-input type "a\nb"` 也是原样传反斜杠和 n）；要换行用 `key return`。

### 解析与校验

```swift
/// A `run` script, parsed and checked before anything is sent.
struct InputScript {
    struct Step {
        enum Action {
            case input(any InputStep)
            case wait(Duration)
        }

        /// The line of the script the step came from, counting from 1.
        var lineNumber: Int
        var action: Action
    }

    var steps: [Step]

    /// Parses every line; throws for the first line that is not a valid step.
    init(parsing text: String) throws(ScriptSyntaxError)
}

struct ScriptSyntaxError: Error, Equatable, CustomStringConvertible {
    var lineNumber: Int
    var message: String

    var description: String { "line \(lineNumber): \(message)" }
}

/// The root that parses one script line: the input commands plus `wait`, and nothing else.
struct ScriptStepParser: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "step",
        subcommands: [
            TapCommand.self, LongPressCommand.self, SwipeCommand.self, PinchCommand.self, RotateCommand.self,
            ButtonCommand.self, TypeCommand.self, KeyCommand.self, PasteCommand.self, WaitStep.self,
        ])
}

/// `wait <seconds>`: pauses a script without sending input. Only scripts have it.
struct WaitStep: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "wait", abstract: "Pause the script.")

    @Argument(help: "How long to wait, in seconds.")
    var seconds: Double

    func validate() throws {
        _ = try secondsDuration(seconds, optionName: "wait")
    }
}
```

每一行的处理顺序与报错文字：

1. 拆词；失败 → `line N: <tokenizer message>`。
2. 词为空（空行、纯注释）→ 跳过。
3. 第一个词不是步骤名 → `line N: unknown step "devices"; steps are tap, long-press, swipe, pinch, rotate, button, type, key, paste, wait`。
4. `ScriptStepParser.parseAsRoot(words)`；其他错误 → `line N: ` 加 `ScriptStepParser.message(for: error)`。`--help`、`-h` 不抛错，而是解析成 ArgumentParser 自己的帮助命令（偶尔是 `CleanExit`），两种都报 `line N: help is not available inside a script; run device-input help <step>`。
5. 结果是 `WaitStep` → `.wait(.seconds(seconds))`；是 `InputStep` → 再检查（其余类型只可能是上一条的帮助命令）：
   - `options.device != nil`、`options.json`、`options.settleDuration != nil` → `line N: --device, --json and --settle-duration apply to the whole script; give them to device-input run`。
   - `readsStandardInput` → `line N: --stdin is not available inside a script; write the text on the line`。
6. 所有行处理完，`steps` 为空 → 由 `RunCommand` 报 `The script has no steps.`。

### 执行

```swift
/// What one finished step reports.
struct StepResult: Encodable, Equatable {
    var line: Int
    var action: String
    var detail: String
}

/// A step that failed, with the steps that ran before it.
struct ScriptFailure: Error {
    var lineNumber: Int
    var underlyingError: any Error
    var completedSteps: [StepResult]
}

/// Runs a script's steps in order on one session and stops at the first that fails.
struct ScriptRunner {
    var session: InputSession
    var clock: any Clock<Duration>
    /// Called after each step finishes, in order; the human-readable output prints from here.
    var stepFinished: (StepResult) -> Void = { _ in }

    func run(_ script: InputScript) async throws(ScriptFailure) -> [StepResult]
}
```

- `.input(step)` → `try await step.perform(on: session)`，`action` 取 `type(of: step).actionName`。
- `.wait(duration)` → `try await clock.sleep(for: duration)`，`action` 为 `"wait"`，`detail` 为 `"Waited \(duration)"`。
- 任一步抛错 → 包成 `ScriptFailure(lineNumber:underlyingError:completedSteps:)` 抛出，不再执行后面的步骤。手指、按键的收尾由 `InputSession` 内部保证。

### `RunCommand`

```swift
struct RunCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "run",
        abstract: "Run a script of input steps over one connection.",
        discussion: """
            Each line is one step, written like a device-input subcommand without the "device-input" \
            prefix: tap, long-press, swipe, pinch, rotate, button, type, key, paste, plus `wait <seconds>`. \
            Words split like a shell without expansions; `#` starts a comment. The whole script is checked \
            before anything is sent, and the run stops at the first step that fails. --device and --json \
            apply to the whole script.
            """)

    @Argument(help: "The script file. Omit it or pass - to read standard input.")
    var scriptPath: String?

    @OptionGroup var options: SessionOptions

    func run() async throws

    /// The script from the file, or from standard input when no path or `-` is given.
    func readScriptText() throws -> String

    /// Everything `run` does once it has the script text; tests pass a recording session, an immediate
    /// clock and recorded streams.
    func execute(
        scriptText: String,
        startSession: () async throws -> InputSession,
        clock: any Clock<Duration>,
        streams: OutputStreams
    ) async throws
}
```

`run()` 只是 `execute(scriptText: readScriptText(), startSession: { InputSession(device:configuration:) }, clock: ContinuousClock(), streams: .process)`。步骤：

1. 读脚本文本：`scriptPath` 为 `nil` 或 `"-"` → `readStandardInput()`；否则 `String(contentsOf: URL(filePath: scriptPath), encoding: .utf8)`，失败 → `ValidationError("Cannot read the script at <path>: <reason>")`。
2. `InputScript(parsing:)`，`ScriptSyntaxError` → `ValidationError(error.description)`；`steps` 为空 → `ValidationError("The script has no steps.")`。以上都以退出码 64 结束，此时还没建会话。
3. 建 `InputSession(device: options.device, configuration: options.configuration)`；失败照单条命令输出，退出码 1。
4. `ScriptRunner(session:clock: ContinuousClock(), stepFinished:)` 执行。不带 `--json` 时 `stepFinished` 打印 `line N: <detail>`；带 `--json` 时不打印，结束后一次输出。
5. 成功：不带 `--json` 打印 `Ran K steps on <device>.`（一步时写 `1 step`）；带 `--json` 打印 `CommandEnvelope(ok: true, data: ScriptResult(device:steps:))`。
6. `ScriptFailure`：不带 `--json` 往标准错误打印 `Error: line N: <message> (M of K steps ran.)`；带 `--json` 打印失败信封，`error` 带 `line` 与 `completedSteps`（数字）。退出码 1。

### JSON 信封

```swift
struct CommandEnvelope<Payload: Encodable>: Encodable {
    struct Failure: Encodable, Equatable {
        var code: String
        var message: String
        /// The script line that failed; only `run` sets it.
        var line: Int? = nil
        /// How many steps finished before the failure; only `run` sets it.
        var completedSteps: Int? = nil
    }

    var ok: Bool
    var data: Payload?
    var error: Failure?
}

/// What `run` reports on success.
struct ScriptResult: Encodable, Equatable {
    var device: String
    var steps: [StepResult]
}
```

合成的 `Encodable` 对可选属性用 `encodeIfPresent`，为 `nil` 时不出现这个键，所以单条命令的 JSON 一字不变（现有的 `CommandLineOutputTests` 两条 JSON 断言兜底）。成功与失败的样例：

```json
{"data":{"device":"Lab iPhone","steps":[{"action":"tap","detail":"Tapped pixel (414.0, 120.0)","line":2},{"action":"wait","detail":"Waited 1.5 seconds","line":5}]},"ok":true}
{"error":{"code":"locationOutOfBounds","completedSteps":3,"line":6,"message":"…"},"ok":false}
```

### 会话里混用多种输入（真机冒烟后加入）

真机冒烟发现：一个会话里**不是第一个**取到的能力，刚取到就发出的第一组事件会被设备丢掉，调用照样成功返回。`run` 让一个会话混用触摸、按键、键盘成了常态，所以在库里修：

```swift
/// How long to wait after looking up a remote HID capability before sending input through it.
package struct CapabilityLookupSettling: Sendable {
    /// The wait after every lookup but the first.
    package static let settleDuration = Duration.milliseconds(500)

    package init()

    /// Records one capability lookup and returns how long to wait before sending through that capability.
    package mutating func recordLookup() -> Duration
}
```

`CoreDeviceInputTransport` 仍在第一次用到某种输入时才取能力，取到后问 `CapabilityLookupSettling`：会话里第一个取到的能力不等，之后每个先等 0.5 秒再发第一组事件。只用一种输入的单条命令因此一点不变慢；混用多种输入的会话，每多一种输入多付一次 0.5 秒。库的公开 API 不变。

## 替代方案考量

- **后台常驻进程（像 sim-use 的 `daemon`）**：每条命令都变快，“截图 → 操作 → 再截图”循环也受益；但要管启停、闲置退出、断线重连与多设备，工作量约两三倍。用户决定先做批处理，常驻进程另写提案；本提案的 `InputStep` 正是它也要的那层抽象，不白做。
- **JSON 格式的脚本**（`[{"action": "tap", "x": 509, "y": 818}, …]`）：要多定义、多维护、多写一份文档的第二套语法，而 agent 已经从 skill 里学会了命令行写法。否决。
- **在一条命令里用参数列出多步**（`device-input run --step "tap 1 2" --step "key return"`）：每步要在 shell 里再套一层引号，`type`、`paste` 的文本一带引号就难写对；heredoc 一行一步更清楚。否决。
- **调 `/bin/sh` 拆词**：会做变量展开、通配符、命令替换，脚本里的 `$`、`*` 会被改掉，还多一个子进程。自己按 POSIX 规则拆、不做展开。否决。
- **在库里加脚本 API**（`InputSession.run(script:)`）：库的调用方直接按顺序调用方法就能复用会话，脚本只是命令行的需要。否决。
- **失败后继续执行**：见非目标；需要时以后加 `--keep-going`，与本方案不冲突。
- **每步之间默认多等一段**：每步返回时已送达，等动画是调用方才知道的事，显式写 `wait` 更可控。否决。

## 影响

### 源码兼容性（source compatibility）

纯新增。库 `DeviceInput` 的公开 API 不变。命令行多一个子命令 `run`；已有子命令的参数、默认值、输出文字与退出码都不变。`--json` 的失败信封只有 `run` 会多出 `line`、`completedSteps` 两个键，单条命令的 JSON 一字不变。

### ABI 兼容性（条件项）

不适用 —— 本库以 SPM 源码分发，使用方每次重新编译；本提案也不改库的代码。

### 下游影响

- 本仓库：`DeviceInputCommand` 与 `DeviceInputCommandTests`；`DeviceInput` 只改内部的 `CoreDeviceInputTransport` 并新增 `CapabilityLookupSettling`，公开 API 不变。
- 库的调用方：同一个会话里混用多种输入时，第一组事件不再丢失；代价是每多一种输入，第一次用到时多等 0.5 秒。只用一种输入的会话行为与耗时不变。
- agent 插件 `device-input`：skill 增加 `run` 的用法，版本提到 0.2.0；已安装插件的会话要更新插件才看得到。
- 已知下游仓库：无。

### 文档与示例

README 的命令列表与示例、使用指南、实现说明、术语表、skill 与 troubleshooting，见改动地图第 17–23 行。

## API 演进与废弃策略

- 没有被替代或废弃的 API。
- 命令行 `version` 0.1.0 → 0.2.0；插件 `version` 0.1.0 → 0.2.0（与命令行版本号碰巧相同，两者仍各自独立）。
- 库没有发过版、没有 tag，不涉及 semver 跃迁。

## 落地步骤

1. **`InputStep` 重构，行为不变**（已完成） —— 改动地图第 1–5、12 行
   - 行为：everyExistingCommandLineTestStillPasses
   - 行为：tapStepPerformsATapOnTheGivenSession
   - 行为：typeStepReadsStandardInputOnlyWithTheStdinFlag
   - 行为：actionNameMatchesTheSubcommandName
2. **拆词与脚本解析**（已完成） —— 第 6、7、13、14 行
   - 行为：blanksSeparateWords
   - 行为：quotedTextStaysOneWord
   - 行为：backslashOutsideQuotesKeepsTheNextCharacter
   - 行为：unquotedHashAtWordStartCommentsOutTheRest
   - 行为：unterminatedQuoteIsASyntaxError
   - 行为：blankAndCommentLinesAreSkipped
   - 行为：everyInputCommandParsesAsAStep
   - 行为：waitTakesPositiveSeconds
   - 行为：unknownStepNamesTheAvailableSteps
   - 行为：sessionOptionsInsideAStepAreRejected
   - 行为：stdinInsideAStepIsRejected
   - 行为：syntaxErrorsCarryTheLineNumber
3. **脚本执行**（已完成） —— 第 8、15 行
   - 行为：stepsRunInOrderOnOneSession
   - 行为：waitSleepsOnTheClockWithoutSendingInput
   - 行为：theFirstFailingStepStopsTheRun
   - 行为：failureReportsTheLineAndTheCompletedSteps
   - 行为：aFailedTouchStillLiftsTheFinger
4. **`run` 子命令与输出**（已完成） —— 第 9、10、11、16 行
   - 行为：runReadsTheScriptFromAFileOrStandardInput
   - 行为：scriptErrorsExitWith64BeforeConnecting
   - 行为：anEmptyScriptIsAUsageError
   - 行为：humanOutputPrintsOneLinePerStepAndASummary
   - 行为：jsonSuccessListsEveryStep
   - 行为：jsonFailureCarriesLineAndCompletedSteps
   - 行为：singleCommandJsonIsUnchanged
5. **文档、skill、插件版本与真机冒烟**（已完成；冒烟中发现并修复会话里后取到的能力丢事件） —— 第 17–23、25–27 行
   - 行为：skillCommandsMatchDeviceInputHelp
   - 行为：bothPluginManifestsHaveTheSameVersion
   - 行为：claudePluginValidatePasses（用 `claude-isolated` 跑）
   - 行为：aFiveStepScriptRunsOnTheDeviceOverOneConnection（**要先取得用户同意再往真机发输入**）
   - 行为：inputStillArrivesAfterAThirtySecondWait（同上；验证长时间闲置后连接仍可用）
   - 行为：runIsFasterThanSeparateCommandsForTheSameSteps（同上；记录两种方式的耗时）
   - 行为：laterLookupsWaitBeforeTheirFirstEvent（单元测试）
   - 行为：aSwipeAfterAHomePressOrAKeyArrives（真机）
   - 行为：aHomePressAfterATouchArrives（真机）
   - 行为：aSingleCommandIsNoSlowerThanBefore（真机）

**收尾时必须判断两件事**（判断结果写进决策日志）：

- **要不要配套专题文章**：预计更新现有的使用指南（脚本格式、先校验后连接、失败即停都是调用方契约）与实现说明（`InputStep` 与 `Script/` 的结构），不另写新文章。
- **有没有引入新术语**：预计登记“输入脚本（input script）”一条。

## 决策日志

| 日期 | 变更 | 说明 |
|------|------|------|
| 2026-11-26 | Created as Draft | 用户从候选功能里选定批处理：每条命令约 1 秒都花在建会话上，固定的几步操作可以一次连接跑完 |
| 2026-11-26 | 先做批处理，常驻进程另写提案 | 用户在“一次性批处理”与“后台常驻进程”之间选了前者：后者能让每条命令都变快，但要管进程生命周期，工作量约两三倍；本提案的 `InputStep` 重构留给它复用 |
| 2026-11-26 | Accepted | 用户批准，开始实现；实现分支 `feature/run-script`，worktree `.worktrees/swift-device-input-RunScript` |
| 2026-11-26 | 第 1 步完成 | 九个输入命令遵循 `InputStep`，原有 54 个测试不变通过，新增 4 个 |
| 2026-11-26 | `--help` 的处理与设计不同 | 实测 `parseAsRoot(["tap", "--help"])` 不抛 `CleanExit`，而是返回 ArgumentParser 内部的帮助命令；“不是 `WaitStep` 也不是 `InputStep`”的分支因此也报“脚本里不能看帮助” |
| 2026-11-26 | 步骤名列表不用 key path | Swift 6.4.2 在 SILGen 里对根类型为 `any ParsableCommand.Type` 的 key path `\.configuration.commandName` 崩溃；`InputScript.stepNames` 改用闭包，代码注释写明原因 |
| 2026-11-26 | 第 2 步完成 | 拆词与解析的测试全部通过；另加了 Windows 换行、单引号保留反斜杠、`wait -h` 等用例 |
| 2026-11-26 | 第 3 步完成 | `ScriptRunner` 的 5 个行为都有测试；`wait` 的 `action` 取 `WaitStep` 的命令名，与其他步骤一样来自子命令配置 |
| 2026-11-26 | `run` 的测试缝与输出流 | 为了不连设备测完整的 `run`，读完脚本之后的流程放进 `RunCommand.execute(scriptText:startSession:clock:streams:)`，会话、时钟与输出流由调用方传入；输出经新的 `OutputStreams`，进程版用 `FileHandle` 直接写、不经 `print` 的缓冲，管道里也能逐步看到进度。`performInput` 一并改为经它输出，单条命令的输出文字不变 |
| 2026-11-26 | `run` 的测试放进新文件 | 改动地图第 16 行原定往 `CommandLineParsingTests.swift` 里加，实际新建 `RunCommandTests.swift`，原文件不动 |
| 2026-11-26 | 第 4 步完成 | 命令行测试 48 个通过；用编出的二进制实测：`--version` 为 0.2.0，脚本有错、没有步骤、文件读不到都以退出码 64 结束且不连设备。这几种用法错误的提示后面跟的是根命令的 `Usage: device-input <subcommand>`，因为 `ValidationError` 出自 `run()` 而不是解析阶段；与单条命令里 `--stdin` 读到非 UTF-8 时一致，不另处理 |
| 2026-11-26 | 第 5 步的文档部分完成；文档判断 | 使用指南加“一次连接执行多步：`run`”一节并同步会话、耗时与验证的说法；实现说明加四条设计决策（命令即步骤、脚本行用单独的根解析、步骤名不用 key path、输出经 `OutputStreams`）与模块结构；术语表登记“input script（输入脚本）”；README 的命令行一节加 `run`；skill 在命令一节加 `run` 小节、description 加 `device-input run` 触发词（823 字符，无尖括号、无预执行块），troubleshooting 的耗时一条指向 `run`；两份 `plugin.json` 提到 0.2.0。`claude-isolated plugin validate` 对插件目录与 marketplace（`--strict`）都通过 |
| 2026-11-26 | 实现完成，待用户看过后收尾 | 全部 92 个测试通过。真机冒烟（五步脚本、`wait 30` 后仍送达、与分条命令比耗时）要往真机发输入，按项目规则等用户同意后再做 |
| 2026-11-26 | 真机冒烟：`run` 本身可用，耗时符合预期 | 用户同意后在 iOS 27.2.1 的 iPhone 11（有线）上，只在桌面按 Home 与左右翻页。只用触摸的五步脚本五次滑动全部生效（截图停在预期的第二页），耗时 3.0 秒；同样五步分成五条命令 5.6 秒。闲置测试（Home → 等 30 秒 → 滑动）被下一行的问题挡住，没有得出结论，要等问题解决后重测 |
| 2026-11-26 | 发现：会话里先用按键、后用触摸时，第一组触摸悄悄丢失 | 复现命令：从桌面第一页跑 `printf 'button home\nwait 1\nswipe 700 900 100 900\n' \| device-input run --device <udid>`，截图仍在第一页（应为第二页），命令却报成功；把等待改成 30 秒结果相同。对照：只有一次滑动的脚本能翻页；“滑动 → Home → 滑动”两次滑动都生效；“Home → 滑动 → 滑动”只有第二次生效。推断与 `CoreDeviceInputTransport` 按需取能力有关：先取了按键能力，后取触摸能力时，刚取到就发出的事件丢失。这是 0001 起库里就有的问题，以前每条命令只用一种输入所以没暴露；`run` 和复用会话的库调用方都会踩到。键盘与其他顺序没有验证（验证要往设备打字，未经同意不做） |
| 2026-11-26 | 用户决定在本分支上修 | 问题会让 `run` 最常见的用法（先点再打字、先按 Home 再滑动）悄悄丢输入，修复改到库的内部实现，用户批准扩大到这一处 |
| 2026-11-26 | 查清规律：后取到的能力刚取到就发的事件会丢 | 加测“先按 Esc 再滑动”，滑动同样丢失，不止按键之后。试过在建会话时一次取齐三种能力：复现用例都通过，但取键盘能力要约 0.5 秒，单条命令从约 1.0 秒涨到 1.7–2.0 秒，否掉。改为只预取触摸能力：滑动不再丢，但之后取到的按键能力第一次按 Home 又丢了（两次截图确认），同时只按键的命令慢约 0.2 秒，也否掉。取齐三种能力那次能通过，是因为键盘那 0.5 秒恰好把前面取到的能力和第一组事件隔开了 |
| 2026-11-26 | 修法：会话里第一个之后取到的能力先等 0.5 秒 | 新增 `CapabilityLookupSettling`，`CoreDeviceInputTransport` 取到能力后按它等待。真机逐项截图验证全部符合预期：Home→滑动、Esc→滑动、滑动→Home→滑动、Home→等 30 秒→滑动都送达，单独按 Home 正常。新旧版本交替各按三次 Home，单条命令都在 1.0 秒左右，没有变慢。全部 94 个测试通过 |
| 2026-11-26 | 第 5 步完成 | 闲置 30 秒后连接仍能送达，前面那次“没有结论”的闲置测试以此为准 |
| 2026-11-26 | 实现完成，待用户看过后收尾 | 使用指南、实现说明随修复一起更新；skill 不用改（等待对调用方透明），插件版本不再提升 |
| 2026-11-26 | Implemented，编号 0003 | 实现合进 `main`。文档判断：使用指南“一次连接执行多步：`run`”一节、实现说明（命令即步骤、独立的根解析器、后取能力的等待等决策）、术语表“input script”已随实现提交并登记在头部；收尾时没有新术语，skill 与插件版本不用再改。后续项：后台常驻进程另写提案，复用 `InputStep` |
