# 0005 - 项目与产品改名为 device-use

- **状态**: Implemented
- **作者**: JH
- **创建日期**: 2026-12-01
- **最后更新**: 2026-12-01
- **所属愿景**: 无
- **关联提案**: [0002 随库发布的 agent 插件](0002-agent-plugin.md)、[0004 device-input 补齐截图、转方向、更多手势与 App 控制](0004-self-contained-device-control.md)
- **实现分支 / PR**: 直接提交到 `main`
- **配套文档**: 无新增；[README](../../README.md)、[使用指南](../Guides/CommandLineUsage.md)、[实现说明](../Internal/CoreDeviceBinding.md)、[术语表](../Glossary.md) 原地改名
- **网页版**: 同目录同名的 `.html`

## 摘要

把项目和它的产品从 `device-input` 改名为 `device-use`，名字里的每一种写法一起改：

| 对象 | 改前 | 改后 |
|---|---|---|
| SwiftPM 包、GitHub 仓库、两个插件 marketplace | `swift-device-input` | `swift-device-use` |
| 可执行 product 与命令名 | `device-input` | `device-use` |
| 库 product 与模块 | `DeviceInput` | `DeviceUse` |
| 命令行 target 与入口类型 | `DeviceInputCommand`、`DeviceInputCommandLine` | `DeviceUseCommand`、`DeviceUseCommandLine` |
| 错误类型 | `DeviceInputError` | `DeviceUseError` |
| 测试 target | `DeviceInputTests`、`DeviceInputCommandTests` | `DeviceUseTests`、`DeviceUseCommandTests` |
| agent 插件与 skill | `device-input`、`device-input-cli` | `device-use`、`device-use-cli` |
| 日志 subsystem | `com.mxiris.DeviceInput` | `com.mxiris.DeviceUse` |
| 真机测试的环境变量 | `DEVICE_INPUT_TEST_DEVICE` | `DEVICE_USE_TEST_DEVICE` |
| 安装脚本 | `Install device-input.command` | `Install device-use.command` |

行为不变。命令行版本从 0.3.0 升到 0.4.0，插件版本从 0.3.1 升到 0.4.0。

## 动机

- **名字只说了一半**：0004 之后，这个工具除了发输入，还截图、转方向、安装/启动/结束 App（`README.md` 第 3 行）。`device-input` 让人以为它只管输入，agent 想截图时还会去找别的工具。
- **和模拟器那边的工具对上**：skill 里写着「模拟器用 `sim-use`」，真机这边叫 `device-use`，两者一看就是一对，agent 按名字就能选对工具。
- **改名由用户决定**：范围（Swift 层一起改、GitHub 仓库一起改、全局 agent 指令一起改）都经用户确认。

## 前期调研

- **旧名出现在哪**：改名前，`device-input` 在 37 个受跟踪文件里出现 490 次，`DeviceInput` 在 61 个文件里出现 457 次，`swift-device-input` 在 20 个文件里出现 57 次，`DEVICE_INPUT` 在 9 个文件里出现 13 次（`git grep` 统计，含历史提案）。
- **`CoreDeviceInputTransport` 不是旧名**：它是 CoreDevice 加 `InputTransport` 拼成的类型名（`Sources/DeviceUse/Transport/CoreDeviceInputTransport.swift`），批量替换时必须避开，否则会变成 `CoreDeviceUseTransport`。
- **没有下游仓库**：在 `/Volumes/Repositories` 下搜所有 `Package.swift` 与 `project.pbxproj`，除本仓库外没有引用 `swift-device-input` 的。
- **已安装的副本**：`~/.local/bin/device-input` 是指向本检出 `.build/release/device-input` 的符号链接；Claude Code 从 GitHub marketplace `Mx-Iris/swift-device-input` 装了插件 `device-input@swift-device-input` 0.3.0。marketplace 和插件都按 `name` 识别，改名后要卸掉旧的、重新添加。
- **仓库外的引用**：全局 agent 指令 `AgentInstructions/Global/Shared.md` 两处、`diagnose-bug` 与 `maintain-agent-config` 两个 skill 各一处写着 `device-input`。
- **GitHub 改名会保留跳转**：仓库改名后，旧地址的网页访问和 git 操作都会跳转到新地址，所以已有的 remote 和 marketplace 来源不会立刻失效；但旧名一旦被新仓库占用，跳转就断，所以 remote 仍要改成新地址。

## 提议方案

按摘要的对照表一次改完，代码、测试、插件、文档同一个提交。

- 目录与文件用 `git mv` 改名：`Sources/DeviceUse/`、`Sources/DeviceUseCommand/`、`Tests/DeviceUseTests/`、`Tests/DeviceUseCommandTests/`、`AgentPlugins/device-use/skills/device-use-cli/`、`DeviceUseError.swift`、`DeviceUseCommandLine.swift`、`Install device-use.command`。
- 文本按四条规则替换，排除历史提案 0001–0004：`swift-device-input` → `swift-device-use`，`device-input` → `device-use`，`DEVICE_INPUT` → `DEVICE_USE`，前面不是 `Core` 的 `DeviceInput` → `DeviceUse`。
- skill 的预检改成要求 `device-use --version` 不低于 0.4.0，并说明 0.3.0 及以前叫 `device-input`、不要拿残留的旧命令顶替；troubleshooting 增加「`device-use: command not found`」一节；description 的触发词保留旧名 `device-input`，让还在用旧名的请求也能找到这个 skill。
- README 加两段迁移说明：删掉旧的 `~/.local/bin/device-input` 链接；卸掉旧名的插件和 marketplace 再装新的。
- 仓库外：GitHub 仓库改名、本地 remote 改成新地址、全局 agent 指令里的三处引用改成新名。

### 非目标

- **不改以 `Input` 开头的类型**：`InputSession`、`InputTransport`、`InputStep`、`InputScript`、`CoreDeviceInputTransport` 说的是「输入」这个概念本身，与产品名无关。
- **不改历史提案 0001–0004 及其网页版**：它们记录当时的决定，里面的路径和命令是当时的样子。只有 `Documentations/Evolutions/README.md` 开头说明本目录的那句改成新包名，索引里的旧标题保持原文；其他文档引用旧提案标题的地方也保持原文。
- **不留旧名的过渡别名**：不加 `typealias DeviceInputError`，不留 `device-input` 命令的符号链接，理由见「替代方案考量」。
- **不改本地检出目录名**：`swift-device-input/` 目录由用户自己改，agent 改会让正在运行的会话失去工作目录。

## 改动地图

| 文件 / 类型 | 动作 | 改什么 | 为什么 | 步骤 |
|---|---|---|---|---|
| `Package.swift` | 修改 | 包名、两个 product、四个 target 与依赖里的名字 | 包与产品改名 | 2 |
| `Sources/DeviceInput/` → `Sources/DeviceUse/` | 移动 | 模块目录改名；`Logging.swift` 的 subsystem、临时文件前缀 `device-use-` | 模块改名 | 1、2 |
| `Sources/DeviceUse/DeviceUseError.swift` · `DeviceUseError` | 移动、修改 | 由 `DeviceInputError` 改名，所有抛出与捕获处跟着改 | 类型名带模块名 | 1、2 |
| `Sources/DeviceInputCommand/` → `Sources/DeviceUseCommand/` | 移动 | target 目录改名；帮助文本与报错里的命令名 | 命令改名 | 1、2 |
| `Sources/DeviceUseCommand/DeviceUseCommandLine.swift` · `DeviceUseCommandLine` | 移动、修改 | 由 `DeviceInputCommandLine` 改名；`commandName` 改为 `device-use`，`version` 改为 0.4.0 | 命令改名，版本标出不兼容 | 1、2、3 |
| `Tests/DeviceUseTests/`、`Tests/DeviceUseCommandTests/` | 移动、修改 | 目录改名；`import`、类型名、期望的报错文本、版本断言 0.4.0、环境变量 `DEVICE_USE_TEST_DEVICE` | 跟着源码改 | 1、2、3 |
| `Tests/TestingSupport/` | 修改 | `import DeviceUse`、`DeviceUseError` | 跟着源码改 | 2 |
| `AgentPlugins/device-input/` → `AgentPlugins/device-use/` | 移动 | 插件目录与 skill 目录 `device-use-cli` 改名 | 插件改名 | 1 |
| `AgentPlugins/device-use/.claude-plugin/plugin.json`、`.codex-plugin/plugin.json` | 修改 | `name`、描述、主页与仓库地址；`version` 0.3.1 → 0.4.0 | 插件改名；改 skill 必须升版本 | 2、3 |
| `AgentPlugins/device-use/skills/device-use-cli/SKILL.md` | 修改 | `name`、全文命令；预检要求 0.4.0 并说明旧名；触发词保留 `device-input` | skill 改名 | 2、3 |
| `AgentPlugins/device-use/skills/device-use-cli/references/troubleshooting.md` | 修改 | 命令名、最低版本 0.4.0；新增「`device-use: command not found`」 | 旧安装只剩 `device-input` 时给出原因 | 2、3 |
| `.claude-plugin/marketplace.json`、`.agents/plugins/marketplace.json` | 修改 | marketplace 名、插件名与路径 | 插件改名 | 2 |
| `Install device-input.command` → `Install device-use.command` | 移动、修改 | 构建与链接的可执行文件名 | 命令改名 | 1、2 |
| `Frameworks/CoreDevice.xcframework/.../arm64-apple-macos.swiftinterface`、`Frameworks/CoreDeviceRequiredSymbols.txt` | 修改 | 注释里的包名与可执行文件名 | 注释跟着改；符号本身不含本包名字 | 2 |
| `README.md` | 修改 | 全文改名；版本 0.4.0；两段迁移说明 | 对外文档 | 2、3 |
| `AGENTS.md`（`CLAUDE.md` 是指向它的符号链接） | 修改 | 全文改名 | agent 指令 | 2 |
| `Documentations/README.md`、`Guides/CommandLineUsage.md`、`Internal/CoreDeviceBinding.md`、`Glossary.md` | 修改 | 全文改名；引用旧提案的文件名与标题保持原文；登记本提案 | 文档与代码同批 | 2、4 |
| `Documentations/Evolutions/README.md` | 修改 | 开头的包名；登记本提案 | 索引 | 4 |
| `Documentations/Evolutions/0005-rename-to-device-use.md`、`.html` | 新增 | 本提案与网页版 | 记录这次改名 | 4 |
| GitHub 仓库 `Mx-Iris/swift-device-input` | 修改 | 改名为 `swift-device-use`；本地 `origin` 改成新地址 | 仓库名与包名一致 | 5 |
| 全局 agent 指令 `Shared.md`、`diagnose-bug`、`maintain-agent-config` | 修改 | 三处 `device-input` 改为 `device-use` | 全局规则指向新命令和新 skill | 5 |

## 架构图

改了什么（只改名，依赖关系不变）：

```text
package swift-device-input                    ->  swift-device-use
├── library DeviceInput                       ->  DeviceUse
│   ├── DeviceInputError                      ->  DeviceUseError
│   └── InputSession, CoreDeviceInputTransport    (unchanged)
├── executable device-input                   ->  device-use
│   └── target DeviceInputCommand             ->  DeviceUseCommand
│       └── DeviceInputCommandLine            ->  DeviceUseCommandLine  (commandName "device-use", 0.4.0)
├── test DeviceInputTests                     ->  DeviceUseTests
└── test DeviceInputCommandTests              ->  DeviceUseCommandTests

AgentPlugins/device-input                     ->  AgentPlugins/device-use  (plugin 0.4.0)
└── skills/device-input-cli                   ->  skills/device-use-cli
marketplace swift-device-input                ->  swift-device-use
```

用户这边的安装（迁移路径）：

```text
- ~/.local/bin/device-input -> <checkout>/.build/release/device-input
+ ~/.local/bin/device-use   -> <checkout>/.build/release/device-use      (Install device-use.command)
- plugin device-input@swift-device-input  (marketplace Mx-Iris/swift-device-input)
+ plugin device-use@swift-device-use      (marketplace Mx-Iris/swift-device-use)
```

## 详细设计

`Package.swift` 改名后的 product 与 target：

```swift
let package = Package(
    name: "swift-device-use",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "DeviceUse", targets: ["DeviceUse"]),
        .executable(name: "device-use", targets: ["DeviceUseCommand"]),
    ],
    // targets: DeviceUse, DeviceUseCommand, TestingSupport, TestingSupportTests,
    //          DeviceUseTests, DeviceUseCommandTests
)
```

调用方的改动：

```swift
// Before
.product(name: "DeviceInput", package: "swift-device-input")
import DeviceInput
catch DeviceInputError.Code.unsupportedCharacter { … }

// After
.product(name: "DeviceUse", package: "swift-device-use")
import DeviceUse
catch DeviceUseError.Code.unsupportedCharacter { … }
```

其余细节：

- 读日志改成 `/usr/bin/log stream --predicate 'subsystem == "com.mxiris.DeviceUse"'`。
- 临时文件前缀从 `device-input-` 改为 `device-use-`（`DevicectlClient`、`InputSession.screenshot()` 与测试）。
- 文档代码块里对齐的注释列：整块每行都以命令名开头的，整块一起左移、仍然对齐；`Internal/CoreDeviceBinding.md` 的目录树里只有两行含旧名，手工补回两个空格。

## 替代方案考量

- **只改对外的短横线名字，Swift 模块仍叫 `DeviceInput`**：调用方会写 `.product(name: "DeviceInput", package: "swift-device-use")`，包名和模块名对不上。用户选择全部改名。
- **保留 `typealias DeviceInputError = DeviceUseError` 并标废弃**：模块名本身已变，调用方的每个 `import DeviceInput` 都得改，别名省不下任何一处改动；而且没有下游仓库。
- **保留 `device-input` 命令作为别名**（安装脚本多建一个链接）：会让 agent 继续用旧名，skill 的版本检查也就失去意义；README 和 troubleshooting 改为说明怎么删掉旧链接。
- **历史提案也一起改名**：提案是当时决定的快照，改了反而让「当时叫什么」无从查起；它们里的路径只是代码块里的文字，不是会失效的链接。

## 影响

### 源码兼容性（source compatibility）

有破坏。所有调用方都要改：

- 依赖声明：`.package(url: "https://github.com/Mx-Iris/swift-device-input", …)` → `swift-device-use`；`.product(name: "DeviceInput", …)` → `DeviceUse`。
- `import DeviceInput` → `import DeviceUse`。
- `DeviceInputError` → `DeviceUseError`。

不提供 `@available(*, deprecated, renamed:)` 过渡：模块改名无法用这种方式过渡，见「替代方案考量」。

命令行同样有破坏：命令名从 `device-input` 变为 `device-use`，子命令、选项与输出不变。日志 subsystem 和真机测试环境变量也换了名字。

### ABI 兼容性（条件项）

不适用 —— 本库以 SPM 源码分发，使用方每次重新编译。

### 下游影响

- 本仓库内：所有 target 跟着改名，见改动地图。
- 下游仓库：没有（见「前期调研」）。
- 用户机器上：要重新运行 `Install device-use.command` 并删掉 `~/.local/bin/device-input`；Claude Code 与 Codex 里要卸掉 `device-input@swift-device-input` 和 marketplace `swift-device-input`，再按 README 添加新的。
- 全局 agent 指令同批改成新名，否则 agent 会照规则去找已不存在的 `device-input`。

### 文档与示例

README、AGENTS.md、使用指南、实现说明、术语表、插件 skill 全文改名；README 增加迁移说明。

## API 演进与废弃策略

- 旧名直接删除，不留废弃期：模块改名做不了平滑过渡，且没有外部使用方。
- 版本：0.x 阶段以次版本号表示不兼容，命令行与插件都升到 0.4.0。

## 落地步骤

1. **目录与文件改名** —— 改动地图里所有「移动」行
   - 行为：目录与文件都经 `git mv` 改名；内容改动占比大的三个小文件（两份 `plugin.json`、`Logging.swift`）在 `git status` 里显示为删除加新增
2. **文本替换** —— 改动地图里的「修改」行（历史提案除外）
   - 行为：除历史提案外，`git grep` 找不到 `device-input`、`DeviceInput`、`DEVICE_INPUT`，只剩 `CoreDeviceInputTransport` 和刻意保留的旧名说明
   - 行为：引用旧提案文件名与标题的链接仍指向存在的文件
3. **版本与迁移说明** —— 命令行 0.4.0、插件 0.4.0、skill 预检、troubleshooting、README
   - 行为：`runIsRegisteredInTheCurrentVersion` 断言版本为 0.4.0
   - 行为：`device-use --version` 打印 0.4.0
4. **验证与登记** —— `swift test` 全部通过；`claude plugin validate`（隔离配置）通过；本提案与网页版登记进两个索引
   - 行为：skill 里的命令与 `device-use <subcommand> --help` 一致
5. **仓库外** —— GitHub 仓库改名、`origin` 改成新地址、全局 agent 指令三处改名、删掉旧的 `~/.local/bin/device-input` 链接

收尾判断：不需要新的使用指南或实现说明，已有文档原地改名即可；没有引入新术语。

## 决策日志

| 日期 | 变更 | 说明 |
|------|------|------|
| 2026-12-01 | Created as Draft | 用户要求把项目和产品从 device-input 改名为 device-use |
| 2026-12-01 | 范围定下 | 用户确认：Swift 层名字（模块、错误类型、日志 subsystem、环境变量）一起改；GitHub 仓库一起改；全局 agent 指令一起改 |
| 2026-12-01 | 不改历史提案、不留旧名别名 | 历史提案是当时决定的快照；模块改名无法平滑过渡，也没有下游使用方 |
| 2026-12-01 | Implemented，编号 0005 | 实现与提案同一个提交合进 `main`；不需要新的专题文档，没有新术语 |
