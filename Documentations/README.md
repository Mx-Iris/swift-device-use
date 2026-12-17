# Documentations

`swift-device-use` 的文档索引。新增或重命名文档时同批次更新本表。

| 文档 | 说明 |
|------|------|
| [Guides/CommandLineUsage.md](Guides/CommandLineUsage.md) | 使用指南：命令行与库怎么用、坐标空间、截图找字、截一块与等画面静止、`type` 与 `paste` 的取舍（含 Control-空格切输入法）、粘贴确认框与恢复剪贴板、脚本逐步截图、触控报成功却没反应（`dtuhidd` 的泄漏与免重启恢复）、常驻进程（共用连接、`daemon status`/`stop`、`DEVICE_USE_NO_DAEMON`、`resultUnknown`）、送达保证与设备前提 |
| [Internal/CoreDeviceBinding.md](Internal/CoreDeviceBinding.md) | 实现说明：桩 XCFramework、手写 CoreDevice 接口、devicectl 调用方式、Vision 识别与剪贴板恢复的取舍（含原来为空的剪贴板）、判定画面静止的门槛、取到能力后为什么要等（`dtuhidd` 泄漏的诊断）、常驻进程（整条命令转过去、连接失效换进程、核对 `dtuhidd`、拉起与空闲退出），与提案的差异 |
| [Internal/ReviewRulings.md](Internal/ReviewRulings.md) | 已裁决清单：代码审查里判为误报、不修或改了做法的发现，每次审查前先对照 |
| [Internal/Releasing.md](Internal/Releasing.md) | 发版说明：什么时候发、`Scripts/Release.sh` 的步骤与出错后怎么重跑、release 资产与 Homebrew formula |
| [Glossary.md](Glossary.md) | 术语表：常驻进程、远程 HID、dtuhidd、CoreDevice 标识、归一化坐标、barrier、稳定时间、画面静止、桩 XCFramework、截图找字 |
| [Evolutions/README.md](Evolutions/README.md) | 提案状态表 |
| [Evolutions/0001-physical-device-input.md](Evolutions/0001-physical-device-input.md) | 新建本库的提案：经 CoreDevice 远程 HID 给真机发触摸、键盘与硬件按键，库加命令行 |
| [Evolutions/0002-agent-plugin.md](Evolutions/0002-agent-plugin.md) | 提案：随库发布 agent 插件 `device-use`，教 agent 用命令行操控真机 |
| [Evolutions/0003-run-script.md](Evolutions/0003-run-script.md) | 提案：`device-use run` 从脚本读多步输入，一次连接按序执行 |
| [Evolutions/0004-self-contained-device-control.md](Evolutions/0004-self-contained-device-control.md) | 提案：截图、转方向、装与启动 App 都由 device-use 自己完成，补上双击、拖动与关键帧触摸；读界面经探针证实走不通，移进后续工作 |
| [Evolutions/0005-rename-to-device-use.md](Evolutions/0005-rename-to-device-use.md) | 提案：项目、库、命令行、插件与 skill 从 device-input 改名为 device-use |
| [Evolutions/0006-landscape-coordinates.md](Evolutions/0006-landscape-coordinates.md) | 提案：坐标命令加 `--orientation`，横屏截图上读的坐标由 device-use 换算成竖屏 |
| [Evolutions/0007-screenshot-after-input.md](Evolutions/0007-screenshot-after-input.md) | 提案：发输入的命令加 `--screenshot`，动作后在同一连接里截图 |
| [Evolutions/0008-open-url-and-uninstall.md](Evolutions/0008-open-url-and-uninstall.md) | 提案：新增 `open-url` 与 `uninstall` |
| [Evolutions/0009-screen-text-recognition.md](Evolutions/0009-screen-text-recognition.md) | 提案：用 Vision 识别截图文字，`find-text`、`tap --text`、`wait-for-text`，`paste` 自动允许确认框与恢复剪贴板 |
| [Evolutions/0010-automatic-orientation.md](Evolutions/0010-automatic-orientation.md) | 提案：`--orientation` 默认 `auto`，按显示器报告的界面方向自动换算横屏坐标 |
| [Evolutions/0011-stable-screen-regions-and-step-screenshots.md](Evolutions/0011-stable-screen-regions-and-step-screenshots.md) | 提案：`wait-for-stable-screen` 等画面静止，`screenshot --region` 只截一块，`run --screenshot-each` / `--screenshot-on-failure` 逐步与失败截图，并补粘贴确认框、Control-空格切输入法与插件更新的文档 |
| [Evolutions/0012-shared-connection-daemon.md](Evolutions/0012-shared-connection-daemon.md) | 提案：第一条命令自动拉起常驻进程，各条命令共用到设备的连接，根治 `dtuhidd` 随命令数恶化，并省掉每条命令的连接开销 |
| [Evolutions/draft-releases-and-homebrew.md](Evolutions/draft-releases-and-homebrew.md) | 提案（草案）：每次命令行版本号变了就发 GitHub release（附 Apple Silicon 二进制），并经 `Mx-Iris/homebrew-tap` 用 brew 安装与升级 |
