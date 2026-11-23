# 0002 - 随库发布的 agent 插件：教 agent 用 device-input 操控真机

- **状态**: Implemented
- **作者**: JH
- **创建日期**: 2026-11-23
- **最后更新**: 2026-11-23
- **所属愿景**: 无
- **关联提案**: [0001 经 CoreDevice 远程 HID 控制真机输入的库与命令行](0001-physical-device-input.md)
- **实现分支 / PR**: `feature/agent-plugin`
- **配套文档**: 无需另写 —— skill（`AgentPlugins/device-input/skills/device-input-cli/SKILL.md`）本身就是给 agent 的使用文档
- **网页版**: 同目录同名的 `.html`

## 摘要

在本仓库加一个可安装进 Claude Code 与 Codex 的 agent 插件 `device-input`，内含一个英文 skill `device-input-cli`：教 agent 用 `device-input` 命令行给有线连接的 iPhone / iPad 发触摸、键盘与硬件按键输入，按“截图 → 取坐标 → 发输入 → 截图核对”的循环工作，并写明 0001 落地时在真机上踩出来的契约与坑（坐标空间、粘贴确认框、输入法组字、总是写 `--device`、偶发的隧道失败）。插件布局照 MachOSwiftSection 的 `AgentPlugins/swift-section/`：两份 marketplace、两份 `plugin.json`、skill 只此一份。同批次给仓库加 agent 指令文件，写明插件的维护规则；全局 `maintain-agent-config` skill 的“随库插件”表加一行。

## 动机

- `device-input` 是给 agent 用的工具，但新会话不会知道它存在：全局指令里关于设备操作只提到 sim-use，而 sim-use 对真机的输入只支持按标识激活元素（0001 的前期调研）。agent 遇到“在真机上点一下”时，要么说做不到，要么去试 sim-use 并失败。
- 用对它需要几条从命令签名看不出来、违反了就会出错的约定，都是 0001 收尾时在真机上实测出来的：
  - 坐标按全分辨率截图的像素算，原点在竖屏左上角；在缩小的截图上估坐标会偏（冒烟测试时按 480 px 缩略图估的“允许粘贴”按钮偏了约 100 px，没点中）。
  - `paste` 会先弹出系统的“想从 dtpasteboardd 粘贴”确认框，要点“允许粘贴”文字才上屏。
  - `type` 经过设备的输入法，拼音输入法下字母成为待选拼音；输入法组字时组合键只确认组字。
  - 不带 `--device` 时，任何此刻与 CoreDevice 有连接的真机都算候选（冒烟时另一台 iPhone 经 Wi‑Fi 连上，命令因此报歧义）。
  - 建会话偶尔在 devicectl 里报隧道失败，重跑一次通常就好。
- 按全局规则（`maintain-agent-config` skill“随库插件”一节），用户自己库或工具的 skill 以插件形式放在那个仓库里，一份副本同时服务两个工具，不放进全局 `Skills/`。

## 前期调研

- **范例布局**（MachOSwiftSection `main`，提案 0051-agent-plugin）：
  - `.claude-plugin/marketplace.json`（Claude Code）：`name`、`owner`、`metadata.description`、`plugins[{name, source: "./AgentPlugins/<plugin>", description}]`。
  - `.agents/plugins/marketplace.json`（Codex）：`name`、`interface.displayName`、`plugins[{name, source: {source: "local", path}, policy: {installation: "AVAILABLE", authentication: "ON_INSTALL"}, category: "Developer Tools"}]`。
  - `AgentPlugins/<plugin>/.claude-plugin/plugin.json`：`name`、`version`、`description`、`author`、`homepage`、`repository`、`license`、`keywords`。
  - `AgentPlugins/<plugin>/.codex-plugin/plugin.json`：同上，再加 `"skills": "./skills/"` 与 `interface`（`displayName`、`shortDescription`、`longDescription`、`developerName`、`category`、`capabilities`、`websiteURL`、`defaultPrompt`）。
  - skill 在 `AgentPlugins/<plugin>/skills/<skill>/SKILL.md`，frontmatter 只有 `name` 与 `description`。
  - 目录叫 `AgentPlugins/` 而不是 `plugins/`：在不区分大小写的磁盘上 `plugins/` 与 SwiftPM 的 `Plugins/` 冲突。
  - 仓库的 `AGENTS.md` 写明插件维护规则，`CLAUDE.md` 是指向它的符号链接。
- **语言**：全局规则规定随库以插件发布的 skill 是对外文档，保持英文。
- **校验**：Claude 侧 `claude plugin validate <插件目录>` 与 `claude plugin validate .claude-plugin/marketplace.json --strict`，按全局规则改用 `claude-isolated` 运行；Codex 侧本机没有 `plugin-creator` 的 `validate_plugin.py`，只有 `~/.codex/skills/.system/skill-creator/scripts/quick_validate.py` 能校验 skill 的 frontmatter。
- **更新机制**：两个工具都只在插件 `version` 变化时更新已安装的插件，所以改 skill 必须同时提升两份 `plugin.json` 的 `version`。
- **安装**：Claude Code 在每个账号的会话里用 `/plugin`（`claude plugin` 命令行忽略 `CLAUDE_CONFIG_DIR`）；Codex 用 `codex plugin marketplace add <owner/repo>` 再 `codex plugin add <plugin>@<marketplace>`。仓库是私有的，安装依赖本机 git 能访问 `Mx-Iris/swift-device-input`（**推测**可行：两台 Mac 的 git 都已登录该账号，未实测私有 marketplace）。
- **skill 正文的依据**：0001 的使用指南 `Guides/CommandLineUsage.md`、实现说明与决策日志中的真机冒烟记录（2026-11-20，iOS 27.2.1 的 iPhone 11）。

## 提议方案

1. 仓库根加两份 marketplace，marketplace 名 `swift-device-input`。
2. 新建 `AgentPlugins/device-input/`：两份 `plugin.json`（`version` 从 `0.1.0` 起），一个 skill `skills/device-input-cli/SKILL.md`，必要时带一份 `references/troubleshooting.md` 放错误码对照与少见问题，保持主文件精简。
3. skill 正文（英文）的结构：
   - **What it is / when to use**：真机输入；模拟器用 sim-use；只在用户要求操作设备时才动手。
   - **Preflight**：`device-input --version`；`device-input devices` 看状态；设备前提（有线、解锁、开发者模式、开发者磁盘镜像）。
   - **The loop**：截图（`xcrun devicectl device capture screenshot` 或 `sim-use ios-device screenshot`）→ 在全分辨率图上取像素坐标（看局部就裁剪，不在缩略图上估）→ 发输入 → 再截图核对。
   - **Commands**：各子命令的一行用法，坐标空间，`--json` 信封与退出码。
   - **Text entry**：`type` 与 `paste` 的取舍，输入法组字，粘贴确认框的处理。
   - **Device selection**：总写 `--device`；`devices` 各标签的含义（隧道空闲不等于没插线）。
   - **Failures**：每个错误码的含义与下一步；`devicectlFailed` 隧道类错误重跑一次。
   - **Limits**：横屏坐标不换算、没有模拟器、没有指针 / 表冠。
4. 仓库加 `AGENTS.md`（英文）与指向它的 `CLAUDE.md` 符号链接：构建与测试命令、插件维护规则（改 skill 就同时提升两份 `version`、目录名、校验命令）、文档规则（提案与文档同批次）。
5. README 加 “Agent plugin” 一节：安装命令。
6. 全局 `maintain-agent-config` skill 的“随库插件”表加一行 `device-input-cli`。

### 非目标

- 不改全局 agent 指令（`Shared.md`）：skill 的 description 覆盖“physical device / real iPhone / tap on device”等触发词，够它及时浮现；是否在全局“模拟器操作”一节补一句真机走 device-input，等用过一阵再定。
- 不替用户安装插件：两个工具的安装都要在用户自己的会话或终端里做。
- 不写库（`DeviceInput`）的 API 教程：skill 只用一小段指向 README 与使用指南。
- 不做发版、不打 tag。

## 改动地图

| 文件 / 类型 | 动作 | 改什么 | 为什么 | 步骤 |
|---|---|---|---|---|
| `.claude-plugin/marketplace.json` | 新增 | Claude Code marketplace，列出 `device-input` 插件 | 让 `/plugin marketplace add Mx-Iris/swift-device-input` 能找到它 | 1 |
| `.agents/plugins/marketplace.json` | 新增 | Codex marketplace | 同上，Codex 侧 | 1 |
| `AgentPlugins/device-input/.claude-plugin/plugin.json` | 新增 | 插件元数据，`version` 0.1.0 | Claude Code 插件 manifest | 1 |
| `AgentPlugins/device-input/.codex-plugin/plugin.json` | 新增 | 同上，加 `skills` 与 `interface` | Codex 插件 manifest | 1 |
| `AgentPlugins/device-input/skills/device-input-cli/SKILL.md` | 新增 | 英文 skill 正文（结构见提议方案第 3 条） | 插件的全部内容 | 2 |
| `AgentPlugins/device-input/skills/device-input-cli/references/troubleshooting.md` | 新增（视篇幅） | 错误码对照、少见问题 | 主文件保持精简 | 2 |
| `AGENTS.md`、`CLAUDE.md`（符号链接） | 新增 | 构建测试、插件维护规则、文档规则 | 改 skill 的人要知道提升 `version` 与校验命令 | 3 |
| `README.md` | 修改 | 加 “Agent plugin” 一节 | 安装入口 | 3 |
| `Documentations/README.md`、`Documentations/Evolutions/README.md` | 修改 | 登记本提案 | 文档索引 | 0（随提案） |
| `Documentations/Evolutions/0002-agent-plugin.md` 与 `.html` | 新增 | 本提案与网页版 | — | 0（随提案） |
| iCloud `AgentInstructions/Global/Skills/maintain-agent-config/SKILL.md` | 修改 | “随库插件”表加一行 | 全局索引，下次维护时知道这份 skill 在哪 | 3 |

## 架构图

```text
swift-device-input
+ .claude-plugin/marketplace.json ─┐
+ .agents/plugins/marketplace.json ┴─► AgentPlugins/device-input/
+                                        ├─ .claude-plugin/plugin.json   (version 0.1.0)
+                                        ├─ .codex-plugin/plugin.json    (version 0.1.0, skills, interface)
+                                        └─ skills/device-input-cli/SKILL.md ──► teaches: device-input CLI
+ AGENTS.md  (+ CLAUDE.md -> AGENTS.md)   plugin maintenance rules
~ README.md                              + "Agent plugin" install section

Agent loop the skill teaches:
  screenshot (devicectl / sim-use) ─► pixel coordinates on the full-resolution image
        ▲                                         │
        └──── screenshot to verify ◄── device-input <verb> --device <id>
```

## 详细设计

`SKILL.md` 的 frontmatter（英文，触发面要覆盖真机输入的说法与 sim-use 的失败场景）：

```yaml
---
name: device-input-cli
description: >-
  Driving a physical iPhone or iPad from the Mac with the device-input CLI — tap, long-press,
  swipe, pinch, rotate, hardware buttons (home, lock, volume), typing, keyboard shortcuts and
  exact-text paste over CoreDevice remote HID, the channel Xcode's Device Hub uses. Use when
  asked to tap, swipe or type on a real (physical) device, to automate a connected iPhone or
  iPad, or when sim-use reports that a verb is not supported on physical iOS devices. Covers
  the screenshot → coordinates → input → screenshot loop, coordinate spaces, type versus
  paste, the paste confirmation prompt and device selection. Triggers on device-input,
  physical device input, real iPhone tap, tap on device.
---
```

正文约 150–250 行，按提议方案第 3 条分节；命令与 JSON 示例取自真实输出。插件 `description` 用一句话：“Teaches coding agents to drive a physical iPhone or iPad with the device-input CLI: touch, keyboard and hardware-button input over CoreDevice remote HID.”

`AGENTS.md` 要点：`swift test`（真机测试要 `DEVICE_INPUT_TEST_DEVICE`）；Xcode 升级后 `Scripts/GenerateCoreDeviceStub.sh verify`；插件的唯一副本在 `AgentPlugins/device-input/`，改 skill 时两份 `plugin.json` 的 `version` 同时加一；校验命令；目录名不用 `plugins/`；提案与文档同批次。

## 替代方案考量

- **放进全局 `Skills/`**：只服务本机两个工具，库的其他使用者拿不到，也违反全局“随库插件”的规定。否决。
- **只写进 README，不做 skill**：agent 不会主动读别的仓库的 README，起不到让它及时浮现的作用。否决。
- **在全局指令里加一条“真机用 device-input”**：常驻指令最贵，且 skill 的触发词已够用；先不加（见非目标）。
- **skill 写中文**：全局规则规定随库插件的 skill 是对外文档，保持英文。否决。

## 影响

### 源码兼容性（source compatibility）

纯新增：不动 Swift 代码。

### ABI 兼容性（条件项）

不适用 —— 本库以 SPM 源码分发，使用方每次重新编译；本提案不改代码。

### 下游影响

无代码下游。安装了插件的 Claude Code 与 Codex 会话会多一个可触发的 skill。

### 文档与示例

README 加安装一节；skill 引用使用指南。

## API 演进与废弃策略

插件 `version` 从 0.1.0 起，每次改 skill 两份 `plugin.json` 同时提升；与库的版本号独立，库发版时不强制对齐。

## 落地步骤

1. **插件骨架**（已完成） —— 改动地图第 1–4 行
   - 行为：claudePluginValidatePassesForThePluginDirectory
   - 行为：claudeMarketplaceValidatePassesInStrictMode
   - 行为：codexManifestListsTheSkillsDirectory
2. **skill 正文**（已完成） —— 改动地图第 5–6 行
   - 行为：skillFrontmatterHasOnlyNameAndDescription（`quick_validate.py` 通过）
   - 行为：everyCommandInTheSkillMatchesDeviceInputHelp
   - 行为：noPreExecutionBlockAppearsInTheSkill
3. **仓库指令、README 与全局索引**（已完成） —— 改动地图第 7–8、11 行
   - 行为：agentsFileStatesTheVersionBumpRule
   - 行为：readmeShowsInstallCommandsForBothTools

**收尾时必须判断两件事**：要不要配套专题文章（预计不需要，skill 本身就是使用文档）；有没有新术语（预计没有）。结论写进决策日志。

## 决策日志

| 日期 | 变更 | 说明 |
|------|------|------|
| 2026-11-23 | Created as Draft | 用户要求为 `device-input` 写一个 skill，选定“用 device-input 操控真机”这一主题；按全局规定，用户自己工具的 skill 以随库插件发布，写英文 |
| 2026-11-23 | Accepted | 用户批准，开始实现；实现分支 `feature/agent-plugin` |
| 2026-11-23 | 第 1、2 步完成 | `claude-isolated plugin validate` 对插件目录与 marketplace（`--strict`）都通过，仅提示仓库没有许可证文件（只影响向公开插件目录投稿，不适用）；manifest 因此不写 `license`。本机没有装 PyYAML，`quick_validate.py` 跑不起来，按它的规则手动核对 frontmatter：只有 `name`、`description`，description 708 字符、无尖括号；无预执行块。skill 里的每条命令、选项与默认值都与编译出的 `device-input --help` 核对过；错误码对照与少见问题放进 `references/troubleshooting.md` |
| 2026-11-23 | 第 3 步完成；文档判断 | 加了 `AGENTS.md`（`CLAUDE.md` 是指向它的符号链接）、README 的 “Agent plugin” 一节，全局 `maintain-agent-config` 的随库插件表加了 `device-input-cli` 一行（标注私有）。不另写使用指南或实现说明：skill 本身就是使用文档；没有新术语 |
| 2026-11-23 | 实现完成，待用户看过后收尾 | 插件需用户在自己的 Claude Code 会话（`/plugin`）与终端（`codex plugin`）里安装后才生效 |
| 2026-11-23 | Implemented，编号 0002 | 实现合进 `main`。文档判断：skill 即使用文档，不另写指南或实现说明；没有新术语 |
