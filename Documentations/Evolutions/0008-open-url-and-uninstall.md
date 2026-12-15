# 0008 - 打开 URL 与卸载 App：`open-url`、`uninstall`

- **状态**: Implemented
- **作者**: JH
- **创建日期**: 2026-12-15
- **最后更新**: 2026-12-15
- **所属愿景**: 无
- **关联提案**: [0004 device-input 补齐截图、转方向、更多手势与 App 控制](0004-self-contained-device-control.md)（`install`、`launch`、`terminate`）；同批起草的 [横屏坐标换算](0006-landscape-coordinates.md)、[动作后顺手截图](0007-screenshot-after-input.md)、[截图找字](0009-screen-text-recognition.md)（粘贴后恢复剪贴板放在那里）
- **实现分支 / PR**: `feature/open-url-and-uninstall`
- **配套文档**: [使用指南](../Guides/CommandLineUsage.md)“安装、启动、结束、卸载 App”与“打开 URL”两节
- **网页版**: 同目录同名的 `.html`

## 摘要

新增两个命令与脚本步骤：`open-url <url>` 在设备上用默认的 App 打开一个 URL（网页、App 的自定义 scheme、universal link），`uninstall <bundle-id>` 从设备上删掉一个 App。库的 `InputSession` 加对应的 `open(_:)` 与 `uninstallApplication(bundleIdentifier:)`。两者都经 `devicectl`，不发触摸或按键。

## 动机

- **到某个页面只能一路点过去。** agent 要验证 App 里某个深层页面时，现在只能从首页逐级点击，每一级都要“截图 → 算坐标 → 点 → 截图”。App 支持深链（deep link，用 URL 直接打开 App 内某个页面）时，一条命令就能到；网页同理，不必先点开 Safari 再输入地址。
- **测首次安装只能手动删 App。** 验证首次启动流程（引导页、权限弹窗）要先删掉 App。现在得长按图标、点菜单、确认，三四轮截图，还可能点错成别的 App；`install` 已经有了，缺的是反方向。
- **`devicectl` 都有现成命令**（见前期调研），按项目的分工（私有 API 只用于发输入，其余走 `devicectl` 的 JSON 接口，实现说明“背景与目标”）直接包装即可。

## 前期调研

- **现状代码**
  - `Sources/DeviceUse/Devicectl/DevicectlClient.swift`：`installApplication`、`launchApplication`、`applications(withBundleIdentifier:)`、`terminateProcess` 等都经 `runJSONCommand`；只看成败的命令用 `runCheckingOutcome`。
  - `Sources/DeviceUse/InputSession.swift`：`terminateApplication(bundleIdentifier:)` 先用 `applications(withBundleIdentifier:)` 判断有没有装，没装抛 `applicationNotFound`；`launchApplication` 失败时也用它把“没装”区分出来。
  - `Sources/DeviceUseCommand/Commands/ApplicationCommands.swift`：`InstallCommand`、`LaunchCommand`、`TerminateCommand` 都是 `InputStep`，所以自动可作脚本步骤（`ScriptStepParser` 里列着）。
- **`devicectl` 的命令**（CoreDevice 689.2，`--help` 原文）
  - `devicectl device process openURL --device <id> <url> [--activate] [--no-activate] [--terminate-existing] [--display <display>]`：“opens a URL on the device using the default application registered to handle that URL type”，例子有 `https://apple.com` 与 `myapp://action`；`--activate` 是默认值。
  - `devicectl device uninstall app --device <id> <bundle-identifier>`：“removes an app from the device”。
- **验证结果**：`openURL` 的 JSON 与没有 App 处理时的报错见 C1 的证据；`uninstall app` 对真实安装的 App 的表现等用户指定 App 后核实。

## 提议方案

- **`open-url <url>`**：URL 必须带 scheme（`https:`、`maps:`、`myapp:`），否则是用法错误（退出码 64），在连接设备之前报出。经 `devicectl device process openURL` 打开并把处理它的 App 带到前台，输出 `Opened <url>`。失败（没有 App 处理这个 scheme、设备锁屏）原样报 `devicectlFailed`，说明里带上 devicectl 的原文。
- **`uninstall <bundle-id>`**：先用与 `terminate` 相同的查询确认装了这个 App，没装报 `applicationNotFound`；装了就经 `devicectl device uninstall app` 删除，输出 `Uninstalled <bundle-id>`。App 的数据随之删除，命令没有确认步骤——skill 里写明只在用户要求时用。
- **脚本**：两者都是 `InputStep`，`run` 里可以直接写；带[动作后顺手截图](0007-screenshot-after-input.md)的 `--screenshot`（该提案先落地时）。
- **库**：`open(_ url: URL)` 与 `uninstallApplication(bundleIdentifier:)`。前者照 `NSWorkspace.open(_:)`、`UIApplication.open(_:)` 命名；后者与已有的 `installApplication(at:)`、`terminateApplication(bundleIdentifier:)` 成组。

### 非目标

- **`openURL` 的 `--no-activate`、`--terminate-existing`、`--display`**：agent 打开 URL 就是要看到它；需要时再加。
- **粘贴后恢复剪贴板**：最初列在这份提案里；调研发现恢复要先确认没有弹出“允许粘贴”确认框，依赖截图找字，所以放进[截图找字](0009-screen-text-recognition.md)。
- **外观、定位、状态栏等 `devicectl` 的其他能力**（`settings appearance`、`simulate location`、`simulate statusBar`）：这次没有需求，另行评估。
- **卸载前的确认提示**：命令行工具由调用方负责；skill 约束 agent 只在用户要求时卸载。

## 改动地图

| 文件 / 类型 | 动作 | 改什么 | 为什么 | 步骤 |
|---|---|---|---|---|
| `Sources/DeviceUse/Devicectl/DevicectlClient.swift` · `DevicectlClient` | 修改 | 新增 `openURL(_:ofDevice:)`、`uninstallApplication(bundleIdentifier:ofDevice:)`，都走 `runCheckingOutcome` | 包装 devicectl 命令 | 1 |
| `Sources/DeviceUse/InputSession.swift` · `InputSession` | 修改 | 新增 `open(_:)`、`uninstallApplication(bundleIdentifier:)`（先查是否已装） | 库的公开 API | 1 |
| `Tests/DeviceUseTests/InputSessionApplicationTests.swift` | 修改 | 参数、未安装、失败透传 | 回归保护 | 1 |
| `Sources/DeviceUseCommand/Commands/ApplicationCommands.swift` · `OpenURLCommand`、`UninstallCommand` | 新增 | 两个子命令，`validate()` 检查 URL 的 scheme 与非空 bundle ID | 命令行入口 | 2 |
| `Sources/DeviceUseCommand/DeviceUseCommandLine.swift` | 修改 | 注册两个子命令；`version` 升一个次版本（落地时以 `main` 上的版本为准） | 命令行入口；skill 要用新命令 | 2、3 |
| `Sources/DeviceUseCommand/Script/InputScript.swift` · `ScriptStepParser` | 修改 | 注册两个步骤 | 脚本里可用 | 2 |
| `Tests/DeviceUseCommandTests/CommandLineParsingTests.swift`、`InputScriptParsingTests.swift`、`InputStepTests.swift`、`RunCommandTests.swift` | 修改 | 解析、URL 校验、脚本步骤 | 回归保护 | 2 |
| `Documentations/Guides/CommandLineUsage.md` | 修改 | “安装、启动、结束 App”一节加卸载；新增“打开 URL” | 文档与代码同批 | 3 |
| `README.md` | 修改 | 命令概览加两行 | 同上 | 3 |
| `AgentPlugins/device-use/skills/device-use-cli/SKILL.md` | 修改 | 命令表加两行；`uninstall` 只在用户要求时用；导航优先用深链；preflight 最低版本；description 提到打开 URL 与卸载 | agent 用法改变 | 3 |
| `AgentPlugins/device-use/.claude-plugin/plugin.json`、`.codex-plugin/plugin.json` | 修改 | 两份 `version` 同时升 | skill 改了 | 3 |
| `Tests/DeviceUseCommandTests/AgentPluginTests.swift` | 修改 | skill 与 README 列出每个子命令与脚本步骤；description 少于 1024 个字符、不含尖括号；skill 不含预执行块 | description 已贴近上限，防止以后加命令时漏改或超长 | 3 |
| `Sources/DeviceUse/Devicectl/DevicectlClient.swift` · `publicCommandName(of:)`、`runInstalledDevicectl` 的调试日志 | 修改 | 调试日志只公开命令名（如 `device process openURL`），其余参数标为私有 | 自审发现：完整 URL（可能带 token）与 `launch` 的环境变量会以明文进系统日志 | 自审 |
| `Tests/DeviceUseTests/DevicectlClientTests.swift` | 修改 | `logsOnlyTheCommandNamePublicly` | 日志脱敏的回归保护 | 自审 |

## 架构图

```text
DeviceUseCommand
  ApplicationCommands.swift
    InstallCommand / LaunchCommand / TerminateCommand
+   OpenURLCommand      open-url <url>
+   UninstallCommand    uninstall <bundle-id>
  ScriptStepParser.subcommands  + OpenURLCommand, UninstallCommand

DeviceUse
  InputSession
+   open(_ url: URL)
+   uninstallApplication(bundleIdentifier:)
      -> DevicectlClient.applications(withBundleIdentifier:ofDevice:)   (existing)
  DevicectlClient
+   openURL(_:ofDevice:)                 devicectl device process openURL
+   uninstallApplication(bundleIdentifier:ofDevice:)   devicectl device uninstall app
```

## 界面原型图

无：命令行工具，没有界面布局。

## 详细设计

```swift
extension InputSession {
    /// Opens `url` on the device with the app registered for its scheme, bringing that app to the
    /// foreground: a web page opens in the default browser, a custom scheme or universal link in its app.
    ///
    /// Sends no touches or keys. Fails with ``DeviceUseError/Code/devicectlFailed`` when no app handles the
    /// URL or the device refuses.
    public func open(_ url: URL) async throws

    /// Removes an installed app, and its data, from the device.
    ///
    /// - Throws: ``DeviceUseError/Code/applicationNotFound`` when no app with the bundle identifier is
    ///   installed.
    public func uninstallApplication(bundleIdentifier: String) async throws
}

extension DevicectlClient {
    package func openURL(_ url: URL, ofDevice coreDeviceIdentifier: String) async throws
    // ["device", "process", "openURL", "--device", id, url.absoluteString]
    package func uninstallApplication(bundleIdentifier: String, ofDevice coreDeviceIdentifier: String) async throws
    // ["device", "uninstall", "app", "--device", id, bundleIdentifier]
}
```

```swift
struct OpenURLCommand: AsyncParsableCommand, InputStep {
    // commandName "open-url", abstract "Open a URL on the device with the app that handles it."
    @Argument(help: "The URL, with its scheme: https://…, maps://…, myapp://…") var url: String
    @OptionGroup var options: SessionOptions
    func validate() throws   // URL(string:) with a non-empty scheme, else ValidationError
    func perform(on session: InputSession) async throws -> String   // "Opened <url>"
}

struct UninstallCommand: AsyncParsableCommand, InputStep {
    // commandName "uninstall", abstract "Remove an installed app and its data from the device."
    @Argument(help: "The app's bundle identifier.") var bundleIdentifier: String
    @OptionGroup var options: SessionOptions
    func perform(on session: InputSession) async throws -> String   // "Uninstalled <bundle-id>"
}
```

用法错误举例：`device-use open-url apple.com` → `Error: "apple.com" has no scheme; write the full URL, such as https://apple.com.`（退出码 64）。

## 影响

### 源码兼容性（source compatibility）

纯新增：`InputSession` 加两个方法，命令行加两个子命令，已有命令不变。

### 下游影响

- 本仓库：`DeviceUse`、`DeviceUseCommand` 及其测试；`TestingSupport` 的 `RecordingDevicectl`。
- agent 插件：skill 的命令表与用法建议改变，要更新插件。
- 已知下游仓库：无。

## 落地步骤

1. **库：`open(_:)` 与 `uninstallApplication(bundleIdentifier:)`**（已完成） —— 改动地图第 1–3 行
   - 依赖：无
   - 行为：
     - `openPassesTheURLToDevicectl`
     - `openReportsDevicectlFailure`
     - `uninstallRemovesAnInstalledApp`
     - `uninstallOfAMissingAppThrowsApplicationNotFound`
   - 验收：`queued-build swift test --filter InputSessionApplicationTests` → 退出码 0（只有单元测试）
   - 证据：`queued-build swift test --filter InputSessionApplicationTests` → 退出码 0（14 个测试，含新增的打开、卸载、未安装、devicectl 失败）。

2. **命令行与脚本步骤**（已完成） —— 第 4–7 行
   - 依赖：步骤 1
   - 行为：
     - `openURLWithoutSchemeIsAUsageError`
     - `openURLAndUninstallAreScriptSteps`
     - `uninstallPrintsTheBundleIdentifier`
   - 验收：`device-use open-url apple.com` → 退出码 64；真机、不改设备状态：`device-use uninstall com.example.not-installed --device <udid>` → 退出码 1，`applicationNotFound`
   - 证据：`device-use open-url apple.com` → 退出码 64，`"apple.com" has no scheme; write the full URL, such as https://apple.com.`；`device-use uninstall com.example.not-installed --device <udid> --json` → 退出码 1，`applicationNotFound`；全部测试退出码 0。

C1. **检查点：真机上打开与卸载**（打开已完成；卸载待用户指定 App） —— 依赖：步骤 1、2。**会改变设备状态，实现时先征得用户同意；卸载哪个 App 由用户指定。**
   - 验收：`device-use open-url https://www.apple.com/cn/ --device <udid>` 后截图，Safari 在前台显示该页；`open-url maps://` 打开地图；`open-url nosuchscheme://x` → 退出码 1，记下 devicectl 的原文；`uninstall <用户指定的 App>` 后 `launch` 同一 bundle ID → `applicationNotFound`。记下 `openURL` 的 JSON `result` 结构。
   - 证据：iPhone 11：`open-url https://www.apple.com/cn/ --screenshot … --screenshot-delay 2` → 截图里 Safari 打开 apple.com.cn；`open-url maps://` → 地图在前台（“搜索地点或地址”）；`open-url nosuchscheme://x` → 退出码 1，`devicectlFailed`，devicectl 原文 `Unable to determine the default application for the specified URL. (… CoreDeviceError error 10007)`。`openURL` 的 JSON：`info.outcome` 为 `success`，`result` 有 `deviceIdentifier`、`process`（`processIdentifier`、`executable`、`auditToken`）与 `url`。卸载还没在真机上做，等用户指定要删的 App。

3. **文档、skill 与版本**（已完成） —— 第 5、8–12 行
   - 依赖：C1（文档写真机上看到的报错）
   - 行为：
     - 使用指南、README、skill 写明两个命令与 `uninstall` 的使用约束
     - 两份 `plugin.json` 的 `version` 相同且都升了
     - skill 的 preflight 版本等于 `device-use --version`
   - 验收：`claude-isolated plugin validate AgentPlugins/device-use` 与 `claude-isolated plugin validate .claude-plugin/marketplace.json --strict` 都通过；skill 的 description 仍少于 1024 个字符、不含尖括号
   - 证据：`claude-isolated plugin validate` 两条 → 退出码 0；`device-use --version` → 0.7.0，两份 `plugin.json` 都是 0.7.0；skill 的 description 合并空白后 1008 个字符、不含尖括号（新增守卫测试 `skillDescriptionFitsTheLoaders`）；全部测试退出码 0。

## 实测结果

- 最终验证：`queued-build swift test` → 退出码 0；`claude-isolated plugin validate` 两条都通过。
- 真机（iPhone 11，iOS 27.2.1）：`open-url` 打开 Safari 网页与地图都成功，没有 App 处理的 scheme 报 `devicectlFailed`，见 C1。
- 没做的验证：真机上卸载一个已安装的 App。用户决定暂不核实；`uninstall` 只经单元测试核对了传给 `devicectl` 的参数。

## 后续项

- **真机核实 `uninstall`**：有可以删的测试 App 时，在真机上卸载一次，确认 App 消失、`--json` 输出与报错（bundle ID 不存在时）符合使用指南。
- **`devicectl` 的其他设备控制**（外观、模拟定位、状态栏、VoiceOver）：有具体需求时再评估。

## 决策日志

| 日期 | 变更 | 说明 |
|------|------|------|
| 2026-12-15 | Created as Draft | 易用性评估时列出的改进之一：到深层页面只能逐级点击，测首次安装只能手动删 App，而 devicectl 已有对应命令 |
| 2026-12-15 | 可选工序：用了带验收、做小实验，没用独立方案对比 | 小实验只针对截图找字提案；本提案没有需要实验的技术未知 |
| 2026-12-15 | 粘贴后恢复剪贴板移到截图找字提案 | 恢复必须先确认没有弹出“允许粘贴”确认框，否则 App 会粘进旧内容；这要靠截图找字检测 |
| 2026-12-15 | 库方法命名为 `open(_:)` | 照 `NSWorkspace.open(_:)`、`UIApplication.open(_:)` 的先例 |
| 2026-12-15 | 用户批准，开始实现 | 状态改为 Accepted；可选工序（实现）：每步交给 subagent，照提案跑验收；真机验收已获授权发输入、改剪贴板，卸载哪个 App 到时再问 |
| 2026-12-15 | 第 1、2 步交给同一个实现者 | 两步都很小，一次读代码就能做完，省一个 subagent |
| 2026-12-15 | `uninstall` 校验 bundle ID 非空；两个命令都带 `--screenshot`；库的日志只记 URL 的 scheme | 空 ID 在连接前就报用法错误；与其他步骤命令一致；URL 里可能带 token |
| 2026-12-15 | skill 的 description 删去“the channel Xcode's Device Hub uses”，腾出位置写打开 URL 与卸载 | description 已到 1002 个字符，上限 1024；触发词都保留 |
| 2026-12-15 | 自审第 1 轮：devicectl 的调试日志只公开命令名；改动地图去掉没改的 `RecordingDevicectl`（它本来就记录全部参数） | 完整 URL 与 `launch` 的环境变量原本以 `privacy: .public` 写进系统日志；回归测试 `logsOnlyTheCommandNamePublicly`；`host:port` 被当成 scheme、网页版过时两条记为不修 |
| 2026-12-15 | 自审第 2 轮：改动地图里自审补的两行移到表尾，落地步骤的行号按新顺序改正 | 插行后步骤引用的行号错位 |
| 2026-12-15 | 自审三轮，第 3 轮 clean；之后在改动地图第 7 行补上漏列的 `InputStepTests`、`RunCommandTests` | 第 1 轮修了日志脱敏，`host:port` 与网页版两条记为不修；第 2、3 轮只有提案文字的建议；最后这处只改文档，没有复审 |
| 2026-12-15 | 实现完成，待用户看过后收尾；真机卸载待用户指定 App | 文档判断：使用指南、README、skill 已随实现更新；没有新术语，实现说明不用改 |
| 2026-12-15 | 真机卸载暂不核实（用户决定） | 实测结果写明没做，后续项加上真机核实 |
| 2026-12-15 | Implemented | 用户试用后决定收尾；编号 0008，与 0006、0007、0009、0010 一起推送到 `main`。配套文档已随实现更新，没有新术语 |
