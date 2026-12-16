# 已裁决清单

代码审查里判为误报、不修，或改了做法的发现。每次审查开始前先对照本表：裁决的理由仍成立的条目不再报；新证据推翻了理由的，更新这一行并重新裁决。

| 日期 | 发现 | 位置 | 裁决 | 理由 |
|------|------|------|------|------|
| 2026-12-15 | 功能分支按落地步骤分开提交，代码与 skill、文档不在同一个提交里，违反 `CLAUDE.md`“When a command-line subcommand, option, default or error code changes, update the skill in the same commit”与“Documentation lands in the same commit as the code it describes” | `feature/landscape-coordinates` 的各个提交；0003、0004 落地时也是这样 | 改规则（用户决定） | `main` 是线性历史，0003、0004 都是把分步提交快进进来的；收尾流程禁止 squash，逐提交合规又要改写已推送的功能分支（强推）。代码与文档在同一次落地里一起进 `main`，中间提交不单独发布。2026-12-15 用户决定沿用快进合并，`AGENTS.md` 的两条规则改为“同一次落地”，不再要求同一个提交 |
| 2026-12-15 | `pinch` / `rotate` 的中心离横屏边缘太近时，`locationOutOfBounds` 的说明给的是换算后的原生竖屏比例，不是调用方传的横屏坐标 | `Sources/DeviceUse/Gestures/GesturePlanner.swift:134, 161` | 不修 | 只是说明文字对不上，不影响送达的输入；调用方看到越界就会换中心点 |
| 2026-12-15 | `open-url localhost:8080`、`apple.com:443` 这类 `host:port` 写法通过了“要有 scheme”的检查，连上设备后才报 `devicectlFailed` | `Sources/DeviceUseCommand/Commands/ApplicationCommands.swift` · `OpenURLCommand.parsedURL()` | 不修 | iOS 上 `com.example.app:/path` 这类带点的 scheme 很常见，按语法区分不了 `host:port`；devicectl 的报错原文已经说明没有 App 处理它 |
| 2026-12-15 | 提案网页版的状态与进度落后于 `.md` | `Documentations/Evolutions/0006`–`0010` 的 `.html`（当时名为 `draft-*.html`） | 不修（按流程） | 提案流程规定状态变化与补证据不重新生成，正式收尾取号时按最终提案统一重新生成；已在 2026-12-15 收尾时重新生成 |
| 2026-12-15 | iPad 倒置（`portrait-upside-down`）而 App 跟着转时，`paste --allow-prompt` 按竖屏换算点“允许”会点到转了半圈的位置 | `Sources/DeviceUse/InputSession.swift` · `checkPastePrompt` | 已修 | 库现在能从显示器读界面方向；确认框出现、要点“允许”时总读一次，按读到的方向换算，不再只看截图横竖。回归测试：`InputSessionPasteTests.upsideDownPastePromptIsAllowed`（竖的截图、显示器报 `rot180` 时“允许”落在转了半圈的位置）；`rot180` 的对应仍未在 iPad 上核实 |
| 2026-12-15 | 设备剪贴板为空时 `pasteboard transfer from/to` 可能失败，让 `--restore-pasteboard` 报错 | `Sources/DeviceUse/InputSession.swift` · `paste(_:options:)` | 疑似误报 | 2026-12-15 在 iPhone 11 上把空的 Mac 剪贴板写过去后设备仍有一项内容，构造不出空剪贴板；存、取都以退出码 0 结束 |
| 2026-12-15 | Command-V 的 V 按下已送达、之后的事件发送失败时，粘贴可能已经发生，带恢复时却按“Nothing was pasted”写回 | `Sources/DeviceUse/InputSession.swift` · `paste(_:options:)` | 不修（推测） | 要求传输层送达一个事件后紧接着让下一个失败，没见过；区分它要按事件记录送达进度，代价与收益不相称 |
| 2026-12-15 | `paste --restore-pasteboard` 被 Ctrl-C 杀掉时，专用 Mac 剪贴板不释放 | `Sources/DeviceUse/InputSession.swift` · `defer` | 不修，文档写明 | 进程被信号杀掉时 `defer` 不执行；那个剪贴板到注销时由系统清掉；实现说明已改掉“取消也会释放”的说法 |
| 2026-12-15 | 屏幕上碰巧有别的文字含 `dtpasteboardd`（不是这次粘贴的内容）时，会被当成确认框 | `Sources/DeviceUse/InputSession.swift` · `showsPastePrompt` | 不修 | 改成必须看到按钮，遇到不认识语言的确认框就会判为没有、把旧剪贴板写回，被晚点的“允许”粘出去；现在的误判代价是不恢复剪贴板，不泄露内容；使用指南已写明 |
| 2026-12-15 | `--language` 不校验 Vision 是否支持 | `Sources/DeviceUseCommand/Options.swift` · `TextRecognitionOptions` | 不修，文档写明 | 2026-12-15 实测 Vision 对 `xx-YY` 不报错、退回英文识别；校验要列出支持的语言，留给有需要时再加 |
| 2026-12-15 | 单条 `screenshot --json` 的 `orientation` 取自会话开始时，转屏那一瞬可能与截图的横竖不一致 | `Sources/DeviceUseCommand/Commands/ScreenshotCommand.swift` · `report(on:)` | 不修，文档写明 | 截图后再读方向要多花约 0.3 秒，而截图本身比方向字段晚约 1 秒才跟上转屏，现读也消除不了不一致；横竖以截图和 `landscape` 为准即可。使用指南与 skill 已改为“命令开始时界面的方向，转屏后约 1 秒内可能与截图不一致” |
| 2026-12-15 | `paste --allow-prompt` 因截图与方向对不上而重截时，不再确认新截图上还有确认框，直接找“允许”；若用户恰在这 1 秒内自己点掉了确认框，会报“找不到允许按钮” | `Sources/DeviceUse/InputSession.swift` · `checkPastePrompt` | 不修（推测） | 要转屏与用户手动点掉确认框同时发生在 1 秒内，构造不出来；后果只是报错文字误导、剪贴板按“确认框还在”处理而不恢复，不会泄露内容 |
| 2026-12-16 | `wait-for-stable-screen` 的静止期从第一张截图拍完才算、超时从命令开始算，真机上 `--timeout` 等于 `--for` 时静止画面也报 `screenNotStable` | `Sources/DeviceUse/InputSession.swift` · `waitForStableScreen(for:timeout:in:)` | 已修 | 静止期改从截图开始拍的时刻算。回归测试：`InputSessionStableScreenTests.slowScreenshotsStillMeetATimeoutEqualToTheStillDuration`（每张截图让时钟前进 0.55 秒） |
| 2026-12-16 | `run --screenshot-each` 对自己存了图的 `find-text --screenshot`、`wait-for-stable-screen --screenshot` 又截一张，与提案不符 | `Sources/DeviceUseCommand/Script/ScriptRunner.swift` | 已修 | 步骤协议加 `performAsScriptLine(on:)` 交回步骤自己存的整张截图，`screenshot`（不带 `--region`）也算。回归测试：`RunCommandTests.stepsThatSaveTheirOwnScreenshotAreCopied`、`regionScreenshotStepIsNotCopied` |
| 2026-12-16 | 只读屏幕的步骤逐步截图失败时也报 `inputDelivered: true` | `Sources/DeviceUseCommand/Script/ScriptRunner.swift`、`CommandOutput.swift` | 已修 | `ScreenshotAfterInputFailure.inputWasSent` 只对发输入的步骤为真。回归测试：`RunCommandTests.readingStepScreenshotFailureDoesNotClaimDeliveredInput` |
| 2026-12-16 | 提案的改动地图写错两个文件，示例输出写 `1.00 seconds` | `Documentations/Evolutions/draft-stable-screen-regions-and-step-screenshots.md` | 已修 | 改动地图与示例按实现更正 |
