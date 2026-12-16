# 0011 - 真机走查反馈：等画面静止、截图截一块、脚本逐步截图

- **状态**: Implemented
- **作者**: JH
- **创建日期**: 2026-12-16
- **最后更新**: 2026-12-16
- **所属愿景**: 无
- **关联提案**: [0007 发完输入顺手截图](0007-screenshot-after-input.md)（`--screenshot` 的规则与失败语义）；[0009 截图找字](0009-screen-text-recognition.md)（`wait-for-text`、粘贴确认框）；[0003 `run`](0003-run-script.md)（脚本执行与失败信封）
- **实现分支 / PR**: `feature/stable-screen-regions-and-step-screenshots`
- **配套文档**: [使用指南](../Guides/CommandLineUsage.md)“截图”里的 `--region`、“等画面静止：`wait-for-stable-screen`”一节、“一次连接执行多步：`run`”里的逐步与失败截图、契约里的粘贴确认框与 Control-空格；[实现说明](../Internal/CoreDeviceBinding.md)“判定画面静止用两道门槛”等三条决策；[术语表](../Glossary.md)“画面静止”
- **网页版**: 同目录同名的 `.html`

## 摘要

一个 agent 在 FormMaster 上用 device-use 0.9.0 走了约 45 步界面流程，提了六条反馈。本提案落实其中要改代码的三条：新增 `wait-for-stable-screen`，等画面在一段时间内不再变化（等 AI 回答这类事先不知道会出现什么文字的结果）；`screenshot --region` 只截一块；`run --screenshot-each` 与 `--screenshot-on-failure` 在脚本每一步之后、失败时各留一张截图。其余三条只改文档：粘贴确认框每次都弹、拼音输入法下用 Control-空格切到英文、插件过期时怎么更新。命令行与插件升到 0.10.0。

## 动机

反馈来自 2026-12-16 的一次走查：JH's Test iPhone（iPhone 11，iOS 27.2.1），FormMaster Debug 包，用到 `install`、`launch`、`screenshot`、`tap`、`double-tap`、`long-press`、`drag --hold`、`swipe`、`type`、`paste`、`key` 与 `run`。逐条看：

- **等网络结果只能猜秒数。** 等 AI 回答时，结果里会出现什么字事先不知道，`wait-for-text` 用不上，只能写 `wait <秒>` 或加大 `--screenshot-delay`：猜短了截到加载中，猜长了白等。现有工具里没有「等画面不再变」的办法。
- **看局部要自己裁图，还会裁错。** skill 教的是 `sips -c <高> <宽> --cropOffset <上> <左>`（`SKILL.md:78-84`）。对方在 macOS 27.2 上复现了 sips 的边界问题：起点加高度正好等于图高时（`-c 800 828 --cropOffset 992 0`，992 + 800 = 1792），sips 不报错、输出整张图；差一个像素（991 或 799）就正常。agent 想省 token 只看一块，却拿回整张图。
- **`run` 中途界面变了，后面的步骤会接着错，事后也查不出是哪一步。** 走查中一个按钮从 ✓ 变成了返回键，脚本照坐标点下去，弹出「放弃编辑」。这一步本身没有失败，`run` 只报每步做了什么；要看当时的画面，只能事先在每行写 `--screenshot`。步骤真的失败时，也没有失败那一刻的截图。
- **粘贴确认框每次都弹。** 对方加载的是 0.4.0 的 skill，写着确认框只在「第一次」出现；实际上六次 `paste` 次次都弹。0.9.0 的 `paste --allow-prompt` 已能自动点「允许粘贴」，但确认框弹出期间键盘会收起再升起，测跟随键盘的界面时，中间状态会被打乱。现行 skill 没写确认框每次都弹，也没写这个副作用，只用一句话提到可以在设置里关掉（`SKILL.md:211`）。
- **拼音输入法下 `type` 打不出英文字母。** 字母进了候选（`SKILL.md:204`），对方只好全程改用 `paste`，也就躲不开上一条。
- **插件版本落后。** 本机 Claude Code 的插件缓存只有 `device-use/0.4.0`（`~/.claude/plugins/installed_plugins.json`，安装于 2026-12-04）；marketplace 克隆停在改名那次提交，而仓库与 GitHub 上的插件早已是 0.9.0。第三方 marketplace 不会自动更新，README 也没写怎么更新。因为插件落后，对方不知道 0.9.0 已有的 `--allow-prompt`、`wait-for-text`、`find-text`，反馈里的一部分其实已经解决了。

## 前期调研

- **现状代码**
  - `Sources/DeviceUse/InputSession.swift:203` `screenshot()`：经 `devicectl device capture screenshot` 写临时文件再读回，返回 `Screenshot { pngRepresentation, pixelWidth, pixelHeight }`（`Sources/DeviceUse/Screenshot.swift`）。库里没有任何解码或比较像素的代码。
  - `Sources/DeviceUse/InputSession.swift:304-343` `waitForText` / `waitForTextToDisappear`：经 `repeatUntilFound(timeout:)` 轮询，间隔 250 ms，至少读一次；超时抛 `textNotFound`。新的等待照这个形状写。
  - `Sources/DeviceUse/DeviceUseError.swift`：`Code` 是带静态成员的 struct，文档写明「New kinds may be added」，加一个码不破坏调用方。
  - `Sources/DeviceUseCommand/ScreenshotDestination.swift`：`ScreenshotDestination(validating:)` 在连接前检查文件夹；`ScreenshotRecord { path, pixelWidth, pixelHeight, landscape }` 是结果与 JSON 里的截图记录。
  - `Sources/DeviceUseCommand/Script/ScriptRunner.swift`：逐步执行，带 `--screenshot` 的行在输入送达后截图；第一步失败即抛 `ScriptFailure { lineNumber, underlyingError, completedSteps }`。`Sources/DeviceUseCommand/CommandOutput.swift:91` 把它渲染成 `Error: line N: … (k of n steps ran.)`，JSON 失败信封已有可选键 `line`、`completedSteps`、`inputDelivered`。
  - `Sources/DeviceUseCommand/Script/InputScript.swift` 的 `ScriptStepParser` 列出脚本能用的子命令；`Tests/DeviceUseCommandTests/AgentPluginTests.swift` 会核对 skill 与 README 列全了每个子命令、每个脚本步骤与每个错误码，插件两份清单版本一致，skill 写的最低版本不高于命令行版本。
- **截图耗时**（2026-12-16，iPhone 11，只截图）：单条 `device-use screenshot` 1.27 秒；`run` 里连续五张共 3.73 秒，扣掉约 0.9 秒建连接，每张约 0.55 秒。画面没变时，连续六张 PNG 的 MD5 完全相同。
- **截图是 16 位 sRGB PNG**：`magick identify` → `828x1792 16-bit sRGB`。
- **小实验：Control-空格能否在拼音与英文之间切换** —— 做法：在 Safari 地址栏打 `abc`（拼音下进候选），`key escape` 清掉组字，`key space --modifiers control`，再打 `abc`；清空后再按一次 Control-空格，紧接着打 `ni`。结论：第一次切到 English (US)，屏幕中央弹出输入法列表（English (US)、简体拼音、表情符号），空格键角标由「拼」变「A」，`abc` 直接上屏；第二次切回简体拼音，紧接着打的 `ni` 进了候选，不用等列表消失。它在最近用过的两个输入法之间来回切，不是按列表轮流。`key escape` 能清掉未上屏的组字。证据：`device-use key space --modifiers control --device <udid> --screenshot …` → 截图里的列表与「A」角标；随后 `type abc` 的截图里地址栏是 `abc`、没有候选栏。实验后设备已切回拼音。
- **小实验：哪些画面变化不该算「画面在变」** —— 做法：Safari 地址栏获得焦点、按右方向键取消选中，让光标闪烁，在 `run` 里连续截 8 张；另在主屏幕上跨一次整分钟截两张；用 `magick … -compose difference -composite` 统计逐像素差。结论：
  - 闪烁的光标：每次变化 4 × 44 像素，占全屏 0.0119%，色差很大（最多 185/255）。
  - 状态栏时钟跳一位数字：18 × 25 像素，占 0.0131%。
  - 毛玻璃区域的渲染噪声：一块 812 × 1035 的区域里有约 0.045% 的像素变化，但每个通道最多变 144/65535，不到 8 位里的一个色阶。
  - 主屏幕跨整分钟：时钟与小组件一起变，占 0.144%，色差可达 239/255，这是真变化。

  所以判定要两道门槛：先忽略每个通道不超过 2/255 的色差（滤掉渲染噪声），再允许一小块变化（滤掉光标，门槛取 0.03%，是光标的 2.5 倍）。证据：`magick blink-4.png blink-5.png -compose difference -composite -threshold 0 -format "%@ %[fx:mean*100]" info:` → `4x44+414+1010 0.0118616`。实验在 `/tmp/spikes/stable-screen/`，与项目代码无关，没有建分支。
- **sips 的边界问题**（对方会话在 macOS 27.2 上复现）：`sips -c 800 828 --cropOffset 992 0` 与 `-c 300 828 --cropOffset 1492 0`（起点加高度都等于 1792）输出 828 × 1792 整张图、不报错；`--cropOffset 991` 或 `-c 799` 正常；超出 1 到 108 像素时反而按要求的高度输出。
- **裁剪与解码的先例**：ImageIO 的 `CGImageSourceCreateWithData` 解码 PNG，`CGImage.cropping(to:)` 取像素矩形，`CGImageDestinationCreateWithData` 写回 PNG；`Tests/DeviceUseTests/TextRecognitionTests.swift:238` 已用 `CGContext` 现画测试图，测试里造 PNG 有先例。
- **插件更新命令**：`claude plugin marketplace update [name]` 从源头更新 marketplace，`claude plugin update <plugin>` 把插件更新到最新版、重启后生效（`claude plugin --help`）；Codex 有 `codex plugin marketplace upgrade`（「Refresh configured Git marketplace snapshots」）。Codex 升级 marketplace 后已安装的插件会不会跟着更新，要在落地时实测【推测：要重新 `codex plugin add`】。

## 提议方案

### 等画面静止：`wait-for-stable-screen`

- **用法**：`device-use wait-for-stable-screen [--for <seconds>] [--timeout <seconds>] [--region <x>,<y>,<width>,<height>] [--screenshot <path>]`。画面连续 `--for` 秒（默认 1）没有变化时返回；`--timeout` 秒（默认 10，从命令开始算）内等不到就失败。`--timeout` 小于 `--for` 是用法错误（不可能成功）。不发任何输入。
- **怎么判定「没变」**：连续截图（真机上每张 0.55 到 0.9 秒；两张之间至少隔 0.25 秒，截图更快时才会多等），时间都按截图开始拍的时刻算：静止期从它第一张开始拍时算起，某张晚 `--for` 秒以上开始拍的截图仍与第一张相同才算静止够了（静止的画面因此要拍三张），超时也看截图开始拍的时刻，所以命令最多比 `--timeout` 多一张截图的时间；每张都和「静止期的第一张」比，而不是和上一张比，这样缓慢的渐变也能累积成变化。比较时把两张图都转成 8 位 sRGB：某个像素任一通道差超过 2 个色阶，就算这个像素变了；变了的像素不超过整张截图像素数的 0.03%（iPhone 11 上约 445 个），就算画面没变。闪烁的光标（约 0.012%）、时钟跳一位数字（约 0.013%）、毛玻璃渲染噪声都不算变化；一行新文字、转圈的加载图标都算。门槛固定，不开放成选项。
- **`--region`**：只比较这块区域里的像素，用来避开与结果无关、一直在动的东西（视频、跑马灯、计时器）。门槛仍按整张截图的像素数算，所以光标在区域里也不算变化。坐标是截图上的像素，横屏时就是横屏截图上的像素；区域超出截图时报 `locationOutOfBounds`。
- **结果**：成功时说静止了多久、总共等了多久，例如 `The screen held still for 1.0 seconds after 4.37 seconds`。`--screenshot <path>` 把最后一张（已静止的那张）存下来，规则同 `find-text --screenshot`，省掉紧接着的一次截图。
- **失败**：超时报新错误码 `screenNotStable`，退出码 1，说明里写最后一次变化覆盖的像素范围（写法与 `--region` 相同），提示只看要紧的区域或等更久。失败时不存截图。
- **脚本**：可以作为 `run` 的一步，与 `wait-for-text` 一样，失败就让脚本停下。
- **库**：`InputSession.waitForStableScreen(for:timeout:in:)`，返回最后一张 `Screenshot`；判定规则与命令行相同。

### 只截一块：`screenshot --region`

- **用法**：`device-use screenshot <path> --region <x>,<y>,<width>,<height>`，四个非负整数，宽高大于 0；写错是用法错误（退出码 64），在连接设备前报出。坐标是这次截图上的像素（横屏时就是横屏截图上的）。
- **越界**：区域超出截图报 `locationOutOfBounds`，什么都不写；横竖要等截到图才知道，所以这一条在截图之后检查。
- **结果**：存下的 PNG 就是那一块，保持原始像素，不缩放。输出写明区域和换算方法，例如 `Saved the region 0,992,828,800 of the screenshot (828 × 800 pixels) to /tmp/bottom.png. A pixel (x, y) in it is (x + 0, y + 992) on the screen.`；JSON 结果多一个 `region: {x, y, width, height}`（`screenshot` 的 JSON 本来就没有截图记录，尺寸在 `region` 的宽高里）。横屏截图照旧附横屏提示：加上偏移后的坐标就是横屏截图上的像素，device-use 会自己换算。
- 在 `run` 里同样可用。库不新增公开 API：裁剪是包内能力，`Screenshot` 文档承诺「它的像素就是坐标」，裁过的图不再满足这一条，所以不公开。

### 脚本逐步截图：`run --screenshot-each` 与 `--screenshot-on-failure`

- **`--screenshot-each <folder>`**：文件夹必须已存在（用法错误，在连接前报出）。除 `wait` 以外的每一步结束后，在文件夹里留一张 `line-<N>.png`，N 是脚本行号，按最后一个步骤行号的位数补零（14 行的脚本写 `line-03.png`），方便按名字排序。已有的同名文件被覆盖。
  - 那一行自己存了整张截图的，把那张复制过去，不再截第二次：发输入的步骤带的 `--screenshot`，不带 `--region` 的 `screenshot`，带 `--screenshot` 的 `find-text` 与 `wait-for-stable-screen`。
  - 其余发输入的步骤，等 0.5 秒（同 `--screenshot-delay` 的默认值）再截；不发输入的步骤（`screenshot`、`find-text`、`wait-for-text`、`wait-for-stable-screen`）立刻截。
  - 代价：每步多约 0.55 秒截图，发输入的步骤再加 0.5 秒等待。
  - 结果：人读输出那一行后面多一句 `Saved the step screenshot to /tmp/trace/line-03.png`；JSON 的每个步骤多一个 `stepScreenshot` 记录。
  - 逐步截图本身失败（截图或写文件出错）时，整份脚本按那一步失败处理：退出码 1，说明里写那一步已经做了什么（`…, but the screenshot failed: …`），不计入 `completedSteps`；那一步发过输入的，沿用 0007 的 `inputDelivered: true`，只读屏幕的步骤不带这个键。
- **`--screenshot-on-failure <path>`**：某一步失败时，立刻截一张存到这个路径（规则同 `screenshot <path>`）。只给了 `--screenshot-each` 时，失败截图写进同一个文件夹，名为 `line-<N>-failed.png`；两个都给时只写 `--screenshot-on-failure` 的路径。
  - 失败信息末尾多一句 `Saved a screenshot taken after the failure to <path>.`，JSON 错误对象多一个 `failureScreenshot` 记录；失败截图本身也失败时改成一句 `The screenshot after the failure failed too: <原因>.`，不改原错误码与退出码。
  - 脚本还没连上设备就失败的（连接失败），不截图。

### 只改文档的三条

- **粘贴确认框**：skill 与使用指南写明确认框每次 `paste` 都会弹（文字总是经 `dtpasteboardd` 写进剪贴板，对 App 来说每次都是从别的 App 粘贴），弹出期间键盘会收起再升起；要彻底不弹，由用户在设备的「设置 › App › <App 名> › 从其他 App 粘贴」里选「允许」。agent 不替用户改这个设置。设置路径落地时在真机上核对。
- **拼音输入法**：skill 写明 `key space --modifiers control` 切到上一个用过的输入法（实验里是 English (US)），打完再按一次切回；切之前用 `key escape` 清掉未上屏的组字；从截图里空格键的角标看当前是哪个（「拼」或「A」）。troubleshooting 里「不要切换键盘」那句改成：临时切换不改设置，用完切回。
- **插件过期**：README 的插件一节加更新步骤（Claude Code 与 Codex 各一组命令）。skill 的预检多一句：`device-use --version` 比 skill 写的版本新时，插件可能过期，告诉用户更新命令，然后照常继续。
- **其他顺带的改动**：skill 里坐标点击前的守卫写法——在关键的坐标点击前插一行 `wait-for-text "<能证明界面没变的字>" --timeout 0`，界面不对时脚本停在这一行；能用 `tap --text` 的地方本身就有这个效果。裁图示例从 sips 换成 `screenshot --region`。

### 非目标

- **不给动作的 `--screenshot` 加区域**：在 `run` 里补一行 `screenshot --region` 只多约 0.55 秒；等真有需要再加。
- **不让 `type` 自动切换输入法**：device-use 读不到当前是哪个输入法，而 Control-空格是在最近两个之间来回切，自动按一次可能反而从英文切到拼音。
- **不消除粘贴确认框**：这是系统行为，devicectl 写剪贴板只能经 `dtpasteboardd`；只有用户在设置里能关掉。
- **单条命令不加失败截图**：agent 在单条命令失败后的下一步本来就是截图。
- **不开放像素门槛选项**：两道门槛已经覆盖光标、时钟和渲染噪声；剩下一直在动的东西用 `--region` 避开。
- **`wait-for-stable-screen` 失败时不存截图**：错误说明给出变化的范围，足够决定下一步怎么做。
- **不改插件的分发方式**：客户端何时更新第三方 marketplace 不由本仓库决定，只能写清楚更新命令。

## 改动地图

| 文件 / 类型 | 动作 | 改什么 | 为什么 | 步骤 |
|---|---|---|---|---|
| `Sources/DeviceUse/ScreenshotPixels.swift` · `ScreenshotPixels`、`ScreenDifference` | 新增 | `package`：把 PNG 解码成 8 位 sRGB RGBA；`difference(from:within:)` 统计变了的像素数与范围 | 判定画面静止的基础，命令行与库共用 | 1 |
| `Sources/DeviceUse/ScreenshotPixels.swift` · `Screenshot` 的扩展 | 新增 | `package func cropped(to:)`：用 ImageIO 裁出像素矩形、写回 PNG；`checkContains(_:)` 越界抛 `locationOutOfBounds` | `screenshot --region` 用；解码与 PNG 编码和比较放在同一个文件 | 1 |
| `Sources/DeviceUse/DeviceUseError.swift` · `DeviceUseError.Code` | 修改 | 加 `screenNotStable`；解码失败沿用 `devicectlFailed` | 等不到静止要有自己的码，agent 才能区分 | 3 |
| `Sources/DeviceUse/InputSession.swift` · `InputSession` | 修改 | 加 `waitForStableScreen(for:timeout:in:)` 与两个门槛常量 | 库与命令行同一套判定 | 3 |
| `Sources/DeviceUseCommand/Options.swift` · `PixelRegionArgument` | 新增 | `--region` 的解析：四个逗号分隔的非负整数，宽高大于 0 | `screenshot` 与 `wait-for-stable-screen` 共用 | 2 |
| `Sources/DeviceUseCommand/Commands/ScreenshotCommand.swift` · `ScreenshotCommand` | 修改 | `--region`；人读输出写偏移与换算 | 只截一块 | 2 |
| `Sources/DeviceUseCommand/ScreenshotDestination.swift` · `ScreenshotDestination`、`ScreenshotRecord` | 修改 | `save` 接受区域；记录多 `region`；新增复制到另一路径的方法 | 结果与 JSON 报出区域；逐步截图复制已有的那张 | 2、5 |
| `Sources/DeviceUseCommand/Commands/WaitForStableScreenCommand.swift` · `WaitForStableScreenCommand` | 新增 | 子命令与脚本步骤：`--for`、`--timeout`、`--region`、`--screenshot` | 等画面静止 | 4 |
| `Sources/DeviceUseCommand/DeviceUseCommandLine.swift` · `DeviceUseCommandLine` | 修改 | 加子命令；`version` 0.9.0 → 0.10.0 | 新子命令要登记；skill 依赖新选项 | 4、6 |
| `Sources/DeviceUseCommand/Script/InputScript.swift` · `ScriptStepParser` | 修改 | 加 `WaitForStableScreenCommand` | 让它能作为脚本的一步 | 4 |
| `Sources/DeviceUseCommand/Commands/RunCommand.swift` · `RunCommand` | 修改 | `--screenshot-each`、`--screenshot-on-failure`，连接前检查文件夹与路径 | 逐步截图与失败截图 | 5 |
| `Sources/DeviceUseCommand/Script/ScriptRunner.swift` · `ScriptRunner`、`StepResult`、`ScriptFailure` | 修改 | 每步后存 `line-<N>.png`；失败时截图；`StepResult.stepScreenshot`、`ScriptFailure.failureScreenshot` | 同上 | 5 |
| `Sources/DeviceUseCommand/InputStep.swift` · `InputStep`、`ScriptLineOutcome` | 修改 | 加 `performAsScriptLine(on:)`，默认只交回描述；`ScriptLineOutcome` 带上步骤自己存的整张截图 | 逐步截图要知道哪些步骤已经存了图，复制而不再截 | 5 |
| `Sources/DeviceUseCommand/Commands/TextCommands.swift`、`WaitForStableScreenCommand.swift`、`ScreenshotCommand.swift` | 修改 | 实现 `performAsScriptLine(on:)`，交回 `--screenshot` 或 `screenshot` 存的图（带 `--region` 的不交） | 同上 | 5 |
| `Sources/DeviceUseCommand/ScreenshotDestination.swift` · `ScreenshotAfterInputFailure` | 修改 | 加 `inputWasSent`，只读屏幕的步骤逐步截图失败时不报 `inputDelivered` | 这类步骤没发输入 | 5 |
| `Sources/DeviceUseCommand/CommandOutput.swift` · `CommandEnvelope.Failure`、`render(scriptFailure:…)` | 修改 | 失败信封加 `failureScreenshot`；人读失败信息加一句；`inputDelivered` 看 `inputWasSent` | 同上 | 5 |
| `Tests/TestingSupport/Clocks/ImmediateClock.swift` · `ImmediateClock` | 修改 | 加 `advance(by:)` | 模拟真机上每张截图要花的时间 | 3 |
| `Tests/TestingSupport/Fixtures/ScreenshotImages.swift` | 新增 | 现画测试用 PNG（纯色底加若干矩形，可选 16 位） | 比较与裁剪要真图；不提交真机截图 | 1 |
| `Tests/TestingSupport/Fakes/RecordingDevicectl.swift` | 修改 | 按顺序返回一串 PNG 的截图替身 | 等待静止要一串会变的截图 | 3 |
| `Tests/DeviceUseTests/ScreenshotPixelsTests.swift` | 新增 | 两道门槛、区域、范围、裁剪与越界 | 回归 | 1 |
| `Tests/DeviceUseTests/InputSessionStableScreenTests.swift` | 新增 | 静止、先变后静、一直在变、区域、慢渐变 | 回归 | 3 |
| `Tests/DeviceUseCommandTests/ScreenshotCommandTests.swift` | 修改 | `--region` 的输出、JSON、越界、用法错误 | 回归 | 2 |
| `Tests/DeviceUseCommandTests/WaitForStableScreenCommandTests.swift` | 新增 | 参数校验、输出、失败、脚本步骤 | 回归 | 4 |
| `Tests/DeviceUseCommandTests/RunCommandTests.swift` | 修改 | 逐步截图的命名、复制、延迟，失败截图的路径与信封 | 回归 | 5 |
| `AgentPlugins/device-use/skills/device-use-cli/SKILL.md` | 修改 | 新命令与选项、错误码、预检版本与过期提示、粘贴确认框、Control-空格、守卫写法、裁图改用 `--region` | 插件是 agent 读到的唯一说明 | 6 |
| `AgentPlugins/device-use/skills/device-use-cli/references/troubleshooting.md` | 修改 | 拼音、裁图、`screenNotStable`、插件过期 | 同上 | 6 |
| `AgentPlugins/device-use/.claude-plugin/plugin.json`、`.codex-plugin/plugin.json` | 修改 | `version` 0.9.0 → 0.10.0 | skill 改了必须升版本，客户端才会更新 | 6 |
| `README.md` | 修改 | 子命令列表、需要 0.10.0、插件更新步骤 | 测试核对列表与版本；补更新说明 | 6 |
| `Documentations/Guides/CommandLineUsage.md` | 修改 | 新命令与选项的契约；粘贴确认框每次都弹；Control-空格 | 使用指南 | 6 |
| `Documentations/Internal/CoreDeviceBinding.md` | 修改 | 像素比较的两道门槛与依据、裁剪不公开的理由 | 实现说明 | 6 |
| `Documentations/Glossary.md` | 修改 | 新术语「画面静止」，注明与「稳定时间」无关 | 两个词容易混 | 6 |

## 架构图

```text
DeviceUse
  Screenshot
+   cropped(to: CGRect) throws -> Screenshot                  package
+ ScreenshotPixels                                             package, 8-bit sRGB RGBA
+   init(decoding: Screenshot) throws
+   difference(from:within:) -> ScreenDifference
+ ScreenDifference { changedPixelCount, changedBounds }        package
  InputSession
    screenshot()
+   waitForStableScreen(for:timeout:in:) -> Screenshot         public
  DeviceUseError.Code
+   screenNotStable                                            public

DeviceUseCommand
  ScreenshotCommand
+   --region x,y,width,height  -> Screenshot.cropped(to:)
+ WaitForStableScreenCommand   -> InputSession.waitForStableScreen
  ScriptStepParser
+   WaitForStableScreenCommand
  RunCommand
+   --screenshot-each <folder>
+   --screenshot-on-failure <path>
  ScriptRunner
    perform(step)
+   saveStepScreenshot(after: step)     -> <folder>/line-NN.png
+   saveFailureScreenshot()             -> --screenshot-on-failure | <folder>/line-NN-failed.png
```

```text
waitForStableScreen(for: 1 s, timeout: 10 s, in: region)
  screenshot() -> reference, stableSince = now
  loop
    screenshot() -> latest
    ScreenshotPixels(latest).difference(from: reference, within: region)
      changed pixels > 0.03% of screenshot pixels
        -> reference = latest, stableSince = now, lastChange = changedBounds
      else if now - stableSince >= 1 s
        -> return latest
    elapsed >= timeout -> throw screenNotStable(lastChange)
```

```text
ScriptRunner.run(script)  with --screenshot-each /tmp/trace
  line 3: tap 414 1676 --screenshot /tmp/a.png
    perform -> input delivered -> --screenshot after 0.5 s -> /tmp/a.png
    copy /tmp/a.png -> /tmp/trace/line-03.png
  line 4: type abc
    perform -> sleep 0.5 s -> screenshot -> /tmp/trace/line-04.png
  line 5: wait-for-text 完成 --timeout 0       (fails: textNotFound)
    screenshot at once -> /tmp/trace/line-05-failed.png
    throw ScriptFailure(line 5, failureScreenshot)
```

## 界面原型图

无 —— 只改命令行与库，不涉及界面。

## 详细设计

### 库

```swift
extension DeviceUseError.Code {
    /// The screen kept changing until the timeout.
    public static let screenNotStable = Code("screenNotStable")
}

extension InputSession {
    /// Takes screenshots until the screen stays unchanged for `stableDuration`, and returns the last one.
    ///
    /// Each screenshot is compared with the first of the current still period. A pixel counts as changed
    /// when a channel differs by more than 2 of 255 levels; the screen counts as unchanged while at most
    /// 0.03% of the screenshot's pixels changed, so a blinking text cursor, the status bar clock and
    /// rendering noise in translucent materials do not count. `region`, in the screenshot's pixels, limits
    /// the comparison to that rectangle; the threshold stays a share of the whole screenshot.
    ///
    /// - Precondition: `stableDuration` is positive and `timeout` is at least `stableDuration`.
    /// - Throws: ``DeviceUseError/Code/screenNotStable`` when the screen still changed after `timeout`,
    ///   ``DeviceUseError/Code/locationOutOfBounds`` when `region` reaches past the screenshot.
    public func waitForStableScreen(
        for stableDuration: Duration = .seconds(1),
        timeout: Duration = .seconds(10),
        in region: CGRect? = nil
    ) async throws -> Screenshot
}

/// A screenshot decoded to 8-bit sRGB RGBA, for comparing two screenshots pixel by pixel.
package struct ScreenshotPixels: Sendable {
    package let pixelWidth: Int
    package let pixelHeight: Int
    /// - Throws: ``DeviceUseError/Code/devicectlFailed`` when the PNG cannot be decoded.
    package init(decoding screenshot: Screenshot) throws
    /// The pixels inside `region` (the whole screenshot when `nil`) whose channels differ from `other`'s by
    /// more than `channelTolerance` levels. Both must have the same size.
    package func difference(
        from other: ScreenshotPixels,
        within region: CGRect?,
        channelTolerance: UInt8 = 2
    ) -> ScreenDifference
}

package struct ScreenDifference: Sendable, Equatable {
    package var changedPixelCount: Int
    /// The smallest rectangle holding every changed pixel; `nil` when none changed.
    package var changedBounds: CGRect?
}

extension Screenshot {
    /// The pixels inside `region`, a rectangle of whole pixels, as a PNG of their own. The bit depth and
    /// color space are kept.
    ///
    /// - Throws: ``DeviceUseError/Code/locationOutOfBounds`` when `region` reaches past the screenshot.
    package func cropped(to region: CGRect) throws -> Screenshot
}
```

- 截图尺寸在静止期内变了（界面转向），算作变化：参考图换成新图，静止期重新开始。`region` 每次都按当前截图检查边界。
- 计时用会话的时钟（`startStopwatch()`），测试里换成 `ImmediateClock`；测试里截图不花时间，靠两张之间至少 0.25 秒的间隔推进时间，要模拟真机上截图的耗时就用 `ImmediateClock.advance(by:)`。
- 静止与超时都按截图开始拍的时刻判断，都从第一张开始拍时算起：`lastCaptureStarted - stillSince >= stableDuration` 算静止够了；某张截图开始拍时已到 `timeout`（`lastCaptureStarted - firstCaptureStarted >= timeout`）而它没凑满静止期，就超时。同一个起点保证从头到尾没变的画面一定在超时之前凑满静止期（`timeout` 不小于 `for`）。
- 门槛用整数比较：`changedPixelCount * 10_000 > pixelCount * 3`，避免浮点把 0.03% 舍成少一个像素。

### 命令行

```text
device-use screenshot <path> [--region <x>,<y>,<width>,<height>]
device-use wait-for-stable-screen [--for <seconds>] [--timeout <seconds>]
                                  [--region <x>,<y>,<width>,<height>] [--screenshot <path>]
device-use run [<script-file> | -] [--screenshot-each <folder>] [--screenshot-on-failure <path>]
```

```text
$ device-use screenshot /tmp/bottom.png --region 0,992,828,800 --device <udid>
Saved the region 0,992,828,800 of the screenshot (828 × 800 pixels) to /tmp/bottom.png on JH's Test iPhone. A pixel (x, y) in it is (x + 0, y + 992) on the screen.

$ device-use wait-for-stable-screen --timeout 30 --device <udid> --screenshot /tmp/screen.png
The screen held still for 1.0 seconds after 4.37 seconds on JH's Test iPhone. Saved the screenshot (828 × 1792 pixels) to /tmp/screen.png.

$ device-use wait-for-stable-screen --timeout 5 --device <udid>
Error: The screen of JH's Test iPhone kept changing for 5.0 seconds; the last change was inside pixels 120,640,588,340 (x, y, width, height). Watch only the region that matters, or wait longer.

$ device-use run steps.txt --device <udid> --screenshot-each /tmp/trace
line 1: Launched com.example.app (pid 812). Saved the step screenshot to /tmp/trace/line-1.png
line 2: Tapped pixel (414.0, 1676.0). Saved the step screenshot to /tmp/trace/line-2.png
Error: line 3: No text on the screen of JH's Test iPhone reads "完成". (2 of 3 steps ran.) Saved a screenshot taken after the failure to /tmp/trace/line-3-failed.png.
```

JSON 新增的键（都是可选，没有时不出现）：

```json
{"action": "screenshot", "detail": "Saved the region 0,992,828,800 of the screenshot (828 × 800 pixels) to /tmp/bottom.png",
 "region": {"x": 0, "y": 992, "width": 828, "height": 800}, "landscape": false, "orientation": "portrait", "device": "…"}
{"steps": [{"line": 2, "action": "tap", "detail": "…",
            "stepScreenshot": {"path": "/tmp/trace/line-2.png", "pixelWidth": 828, "pixelHeight": 1792}}]}
{"error": {"code": "textNotFound", "message": "…", "line": 3, "completedSteps": 2,
           "failureScreenshot": {"path": "/tmp/trace/line-3-failed.png", "pixelWidth": 828, "pixelHeight": 1792}}}
```

- `--region` 的解析错误信息：`--region takes x,y,width,height in whole pixels, such as 0,992,828,800; width and height must be positive.`
- `--timeout` 小于 `--for`：`--timeout (0.5) must be at least --for (1.0): the screen has to hold still that long.`
- `--screenshot-each` 的文件夹不存在：`The folder /tmp/trace for --screenshot-each does not exist.`

## 影响

### 源码兼容性（source compatibility）

纯新增：库多一个公开方法、一个错误码；命令行多一个子命令、四个选项，JSON 只增可选键。现有调用点与脚本不变。

### 下游影响

本仓库的 `DeviceUseCommand` 与插件随同更新。没有已知的下游仓库依赖 `DeviceUse` 库。已安装插件的用户要更新插件才能读到新 skill，README 写明命令。

## 落地步骤

1. **截图像素：解码、比较与裁剪**（已完成） —— 改动地图第 1、2、18、20 行
   - 依赖：无
   - 行为：`identicalScreenshotsHaveNoDifference`；`subLevelNoiseInSixteenBitPNGIsIgnored`；`changeBelowThresholdIsCounted`（门槛判定留给调用方，这里只数）；`toleranceIsExclusive`；`differenceWithinRegionCountsOnlyThatRegion`；`changedBoundsCoverEveryChangedPixel`；`croppedScreenshotHasRegionSizeAndPixels`；`regionEndingAtTheEdgeIsCropped`（起点加高度正好等于图高）；`croppingPastTheEdgeThrowsLocationOutOfBounds`；`undecodableScreenshotFails`
   - 验收：只有单元测试 → `queued-build swift test --filter ScreenshotPixelsTests` 退出码 0
   - 证据：`queued-build swift test --filter ScreenshotPixelsTests` → 退出码 0，`Test run with 10 tests in 1 suite passed`

2. **`screenshot --region`**（已完成） —— 第 5、6、7、22 行
   - 依赖：步骤 1
   - 行为：`regionIsParsedFromFourIntegers`；`malformedRegionIsAUsageError`（含超过 100000 的数）；`screenshotWithRegionSavesTheCrop`；`regionOutputNamesTheOffset`；`regionOfALandscapeScreenshotKeepsTheLandscapeHint`；`regionAppearsInJSON`；`regionPastTheScreenshotFailsAndWritesNothing`；`scriptScreenshotStepTakesRegion`
   - 验收：真机 `device-use screenshot /tmp/bottom.png --region 0,992,828,800 --device <udid>` → 退出码 0，`magick identify` 报 `828x800`；`--region 0,992,828,801` → 退出码 1、`locationOutOfBounds`；`--region 0,0,0,5` → 退出码 64
   - 证据：iPhone 11 主屏幕，`--region 0,992,828,800` → 退出码 0，`magick identify` → `828x800 16-bit sRGB`，图里是主屏幕下半截与程序坞；`0,992,828,801` → 退出码 1，`The region 0,992,828,801 reaches past the screenshot (828 × 1792 pixels).`，没写文件；`0,0,0,5` → 退出码 64

3. **库：`waitForStableScreen` 与 `screenNotStable`**（已完成） —— 第 3、4、17、19、21 行
   - 依赖：步骤 1
   - 行为：`stillScreenReturnsAfterStableDuration`；`changingThenStillScreenWaitsForTheStillPeriod`；`cursorSizedChangeDoesNotResetTheStillPeriod`；`thresholdIsThreeTenThousandthsOfTheScreenshot`（80,000 像素里 24 个不算、25 个算）；`slowFadeAccumulatesAgainstTheFirstStillScreenshot`；`keepsChangingThrowsScreenNotStableWithTheLastChange`；`regionIgnoresChangesOutsideIt`；`regionPastTheScreenshotThrowsLocationOutOfBounds`；`sizeChangeRestartsTheStillPeriod`；`timeoutEqualToStillDurationCanSucceed`；`slowScreenshotsStillMeetATimeoutEqualToTheStillDuration`（每张截图 0.55 秒时，`--timeout` 等于 `--for` 也能成功）；`slowScreenshotsNeedAFullStillDurationBetweenTheirStarts`（相隔 0.55 秒开始拍的两张相同截图还不算静止 1 秒）；`hugeRegionThrowsLocationOutOfBounds`
   - 验收：只有单元测试 → `queued-build swift test --filter InputSessionStableScreenTests` 退出码 0
   - 证据：`queued-build swift test` → 退出码 0，`Suite "Waiting for a still screen" passed`（审查修复后 13 个测试）；skill 错误表同批加了 `screenNotStable` 一行，插件测试要求列全错误码

4. **`wait-for-stable-screen` 子命令与脚本步骤**（已完成） —— 第 8、9、10、23 行
   - 依赖：步骤 3
   - 行为：`defaultsAreOneSecondAndTenSeconds`；`timeoutShorterThanForIsAUsageError`；`nonPositiveDurationsAreUsageErrors`；`malformedRegionAndMissingFolderAreUsageErrors`；`successSaysHowLongItHeldAndWaited`；`screenshotOptionSavesTheLastScreenshot`；`failureReportsScreenNotStable`；`regionLimitsWhatIsWatched`；`worksAsAScriptStep`（含失败的一步让脚本停下）
   - 验收：真机主屏幕 `device-use wait-for-stable-screen --device <udid>` → 退出码 0，拍三张截图后返回（约 1.7–2.7 秒，看每张截图要多久）；Safari 地址栏光标闪烁时同一命令 → 退出码 0（光标不算变化）
   - 证据：审查修复后的 release 版本，静止的主屏幕 → 退出码 0，`after 2.73 seconds`，日志里正好三张截图，当时每张 0.85–0.92 秒（同一时间五连截图的老版本也是每张约 0.8 秒）；Safari 地址栏光标闪烁时 `after 1.96 seconds`、退出码 0。修复前量的是 1.86 秒与 2.06 秒，那时静止期少算一张截图

C1. **检查点：真机上等一个会变的画面**（已完成） —— 依赖：步骤 2、4。用户已授权往测试机发输入。
   - 验收：「时钟」App 秒表开始计时后 `wait-for-stable-screen --timeout 3` → 退出码 1、`screenNotStable`，说明里的范围框住秒表数字；同一画面 `--region` 避开数字 → 退出码 0；Safari `open-url` 一个网页后 `wait-for-stable-screen --timeout 20 --screenshot …` → 截图是加载完的页面
   - 证据：审查修复后重测：秒表走着时 `--timeout 3` → 退出码 1，`kept changing for 3.0 seconds; the last change was inside pixels 419,357,378,714`，框住跳动的秒数与当前分段一行；`--region 0,1250,828,350` → `after 1.87 seconds`、退出码 0；`open-url https://www.apple.com.cn/watch/` 后 `--timeout 20` → `after 4.84 seconds`，截图是渲染完的页面。秒表测完已停（停在 01:47.14，分段记录保留）

5. **`run --screenshot-each` 与 `--screenshot-on-failure`**（已完成） —— 第 7、11–16、24 行
   - 依赖：无（与步骤 2–4 互不依赖，可并行）
   - 行为：`missingEachFolderIsAUsageError`；`stepScreenshotsAreNamedByPaddedLineNumber`；`lineWithOwnScreenshotIsCopiedNotRetaken`；`stepScreenshotTiming`（发输入的步骤等 0.5 秒、只读屏幕的立刻截、`wait` 不截）；`stepsThatSaveTheirOwnScreenshotAreCopied`（`screenshot`、`find-text --screenshot`、`wait-for-stable-screen --screenshot`）；`regionScreenshotStepIsNotCopied`；`stepScreenshotIsReported`；`failureScreenshotGoesToItsPath`；`failureScreenshotFallsBackToTheEachFolder`；`failureScreenshotPrefersItsPathOverTheEachFolder`；`failedFailureScreenshotKeepsTheOriginalCode`；`connectionFailureTakesNoScreenshot`；`stepScreenshotFailureCountsAsDeliveredInput`；`readingStepScreenshotFailureDoesNotClaimDeliveredInput`
   - 验收：真机四行脚本（`launch` 设置、`wait-for-text 通用`、`tap --text 通用`、`button home`）加 `--screenshot-each /tmp/trace` → 退出码 0，`/tmp/trace` 下有 `line-1.png` 到 `line-4.png`；把第二行换成 `wait-for-text 不存在 --timeout 0` 并加 `--json --screenshot-on-failure /tmp/failed.png` → 退出码 1，JSON 有 `failureScreenshot`，文件存在
   - 证据：四行脚本退出码 0，每行末尾 `Saved the step screenshot to …/line-N.png`，`line-1.png` 到 `line-4.png` 都在，`line-3.png` 是「通用」页面；失败的脚本退出码 1，JSON `"code":"textNotFound","completedSteps":1,"failureScreenshot":{"path":"/tmp/device-use-acceptance/failed.png",…}`，文件存在

6. **文档、skill 与版本**（已完成） —— 第 9、25–31 行
   - 依赖：步骤 2、4、5
   - 行为：`AgentPluginTests` 全部通过（子命令、脚本步骤、错误码列全，版本一致）；skill 预检写 0.10.0；README 有插件更新步骤
   - 验收：`queued-build swift test` 退出码 0；`claude-isolated plugin validate AgentPlugins/device-use` 与 `claude-isolated plugin validate .claude-plugin/marketplace.json --strict` 通过；skill 里每条新命令对照 `device-use <subcommand> --help` 核过；「从其他 App 粘贴」的设置路径在真机上核对（只看不改，需用户同意）
   - 证据：`queued-build swift test` → 退出码 0（167 + 204 个测试）；两条 `claude-isolated plugin validate` 都是 `✔ Validation passed`；`device-use --version` → `0.10.0`，三个命令的 `--help` 用法行与 skill 一致；真机上走到 设置 › App › 表格大师-测试，看到「从其他 App 粘贴」（当前「询问」），没有点进去

## 实测结果

最终验证：`queued-build swift test` 退出码 0（两个测试目标共 378 个测试）；两条 `claude-isolated plugin validate` 通过；`device-use --version` 为 `0.10.0`。真机都是 iOS 27.2.1 的 iPhone 11、release 版本：

| 场景 | 结果 |
|---|---|
| 静止的主屏幕，`wait-for-stable-screen` | 拍三张后返回；早上每张截图约 0.55 秒，下午 Mac 较忙时 0.85–0.92 秒，共 2.73 秒 |
| Safari 地址栏光标闪烁 | 1.96 秒返回，光标不算变化 |
| 秒表走着，`--timeout 3` | 退出码 1、`screenNotStable`，范围框住跳动的数字 |
| 同上加 `--region` 避开数字 | 1.87 秒返回 |
| 打开网页后 `--timeout 20` | 4.84 秒返回，截图是渲染完的页面 |
| `screenshot --region 0,992,828,800` | 828 × 800 的 16 位 PNG；越界退出码 1，宽为 0 退出码 64 |
| `run --screenshot-each` 四行脚本 | `line-1.png` 到 `line-4.png` 都在；失败脚本带 `--screenshot-on-failure` 存下失败截图 |

与预期不符的发现：

- 每张截图的耗时会随 Mac 与设备的忙闲在 0.55 到 0.9 秒之间变，等待静止的总时间跟着变；文档按区间写。
- debug 版本逐像素比较慢得多（静止画面 3–4.7 秒），安装脚本编的是 release，不影响用户。
- 「时钟」App 秒表的「启动」按钮，单条 `tap`（不带 `--screenshot`）多次没有生效，带 `--screenshot` 的同一次点击生效；与本提案无关，记进后续项。

## 后续项

- 查清「时钟」秒表的「启动」按钮为什么单条 `tap` 不生效、带 `--screenshot` 才生效：推测进程退出太快，App 还没处理完点击；要先造一条能稳定复现的命令，另行处理。
- 两道门槛只在 @2x 的 iPhone 11 上量过；有 @3x 机型或 iPad 时复核光标与时钟的占比。
- Codex 的插件更新步骤（`codex plugin marketplace upgrade` 后重新 `add`）没有实测：本机 Codex 没装这个插件。

## 决策日志

| 日期 | 变更 | 说明 |
|------|------|------|
| 2026-12-16 | Created as Draft | 起因是另一个 agent 会话用 device-use 0.9.0 走完 FormMaster 界面流程后的六条反馈；用户选定全部四项改进（等画面静止、截图截一块、脚本逐步截图、文档修补），并同意在测试机上试 Control-空格 |
| 2026-12-16 | 可选工序 | 用了带验收、做小实验；没用独立方案对比（轻量档，方向明确） |
| 2026-12-16 | 拼音输入法只改文档 | 真机实验证实 Control-空格在最近两个输入法之间来回切；device-use 读不到当前输入法，自动切换可能切反，所以不改 `type` |
| 2026-12-16 | 判定画面静止用两道门槛 | 实验量到光标约 0.012%、时钟数字约 0.013%、毛玻璃噪声不到一个色阶；取色差大于 2/255、变化超过整屏 0.03% 才算变，门槛不开放成选项，避开动画用 `--region` |
| 2026-12-16 | 裁剪不进公开 API | `Screenshot` 承诺像素即坐标，裁过的图不满足；裁剪留在包内 |
| 2026-12-16 | 插件过期只补文档 | 仓库与 GitHub 上已是 0.9.0，落后的是本机 marketplace 克隆；用户自己跑更新命令，README 补更新步骤，skill 预检加过期提示 |
| 2026-12-16 | 用户批准，开始实现 | 状态改 Accepted；在当前会话里实现，照提案跑验收、写证据；用户一并授权验收时往测试机发输入（时钟秒表、Safari、设置里只看不改、`run` 脚本） |
| 2026-12-16 | `screenshot --region` 的 JSON 区域放在结果顶层 | `screenshot` 命令的 JSON 原本没有截图记录，给它加一份会让人读输出重复一句；改为结果多一个 `region` 键 |
| 2026-12-16 | 两张截图之间至少隔 0.25 秒 | 测试里截图不花时间，没有间隔就推不动时钟；真机上截一张约 0.55 秒，这条不多等 |
| 2026-12-16 | 门槛用整数比较 | `0.0003` 乘像素数会被浮点舍成少一个像素，24/80000 这种正好在门槛上的会判错 |
| 2026-12-16 | 错误信息不提命令行选项 | `screenNotStable` 的说明出自库，写成“只看要紧的区域，或等更久”，由 skill 对应到 `--region` 与 `--timeout` |
| 2026-12-16 | 插件更新写命令行命令 | skill 与 README 写 `claude plugin marketplace update` / `claude plugin update`（`claude plugin --help` 里核实过），不写没核实的斜杠命令；Codex 写 `codex plugin marketplace upgrade` 加重新 `add`，本机没装 Codex 版插件，没有实测 |
| 2026-12-16 | 审查后：静止期从截图开始拍的时刻算起 | 原来从第一张拍完才算、超时却从命令开始算，真机上 `--timeout` 等于 `--for` 时静止的画面也必定失败；两者改用同一个起点 |
| 2026-12-16 | 审查后：自己存了整张截图的步骤也复制 | `screenshot`（不带 `--region`）、`find-text --screenshot`、`wait-for-stable-screen --screenshot` 原来会被逐步截图再截一张，与提案“复制那一行自己存的图”不符；步骤协议加 `performAsScriptLine(on:)` 交回这张图 |
| 2026-12-16 | 审查后：只读屏幕的步骤不报 `inputDelivered` | 这类步骤没发输入，逐步截图失败时只说步骤做了什么，不再声称输入已送达 |
| 2026-12-16 | 第二轮审查后：静止与超时都按截图开始拍的时刻判断 | 上一轮的修复让起点按开始拍、终点按拍完，核验到的静止比 `--for` 少一张截图的时间；改为两头都按开始拍，超时也按开始拍，命令最多比 `--timeout` 多一张截图的时间 |
| 2026-12-16 | 第二轮审查后：`--region` 每个数不超过 100000 | 接近 `Int.max` 的数会在拼越界说明时让进程崩溃；解析时限定上限，拼说明改用格式化而不转 `Int`，越界检查放在“整数像素”的前置条件之前 |
| 2026-12-16 | 第二轮审查后：重测真机耗时 | 计时规则变了，证据与文档里的耗时按重测结果更新，按区间写 |
| 2026-12-16 | 第三轮审查后：超时也从第一张截图开始拍时算 | 原来超时从等待开始算、静止期从第一张开始拍算，两者差几微秒，`--timeout` 等于 `--for` 时理论上会把没变过的画面判成超时；改用同一个起点，并把注释与提案里“超时条件”的说法改准 |
| 2026-12-16 | 第三轮审查后：补两个测试 | 两个选项都给时失败截图只写 `--screenshot-on-failure` 的路径；`wait-for-stable-screen` 作为脚本一步失败时脚本停下、后面的按键不发 |
| 2026-12-16 | 实现完成，待用户看过后收尾 | 六个落地步骤与 C1 检查点都已完成并在真机上验收；三轮独立审查共 11 条发现，全部修复或补测试；文档判断：使用指南、实现说明、术语表、skill、README 已同批更新，不需要另写新文档 |
| 2026-12-16 | Implemented，编号 0011 | 用户看过后正式收尾：实现快进进 `main`。文档判断：使用指南、实现说明、术语表（新术语“画面静止”）已随实现提交并登记在头部，不需要另写新文档；后续项见上文 |
