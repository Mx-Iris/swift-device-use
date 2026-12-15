# Documentations

`swift-device-use` 的文档索引。新增或重命名文档时同批次更新本表。

| 文档 | 说明 |
|------|------|
| [Guides/CommandLineUsage.md](Guides/CommandLineUsage.md) | 使用指南：命令行与库怎么用、坐标空间、截图找字、`type` 与 `paste` 的取舍、粘贴确认框与恢复剪贴板、送达保证与设备前提 |
| [Internal/CoreDeviceBinding.md](Internal/CoreDeviceBinding.md) | 实现说明：桩 XCFramework、手写 CoreDevice 接口、devicectl 调用方式、Vision 识别与剪贴板恢复的取舍，与提案的差异 |
| [Internal/ReviewRulings.md](Internal/ReviewRulings.md) | 已裁决清单：代码审查里判为误报、不修或改了做法的发现，每次审查前先对照 |
| [Glossary.md](Glossary.md) | 术语表：远程 HID、CoreDevice 标识、归一化坐标、barrier、稳定时间、桩 XCFramework、截图找字 |
| [Evolutions/README.md](Evolutions/README.md) | 提案状态表 |
| [Evolutions/0001-physical-device-input.md](Evolutions/0001-physical-device-input.md) | 新建本库的提案：经 CoreDevice 远程 HID 给真机发触摸、键盘与硬件按键，库加命令行 |
| [Evolutions/0002-agent-plugin.md](Evolutions/0002-agent-plugin.md) | 提案：随库发布 agent 插件 `device-use`，教 agent 用命令行操控真机 |
| [Evolutions/0003-run-script.md](Evolutions/0003-run-script.md) | 提案：`device-use run` 从脚本读多步输入，一次连接按序执行 |
| [Evolutions/0004-self-contained-device-control.md](Evolutions/0004-self-contained-device-control.md) | 提案：截图、转方向、装与启动 App 都由 device-use 自己完成，补上双击、拖动与关键帧触摸；读界面经探针证实走不通，移进后续工作 |
| [Evolutions/0005-rename-to-device-use.md](Evolutions/0005-rename-to-device-use.md) | 提案：项目、库、命令行、插件与 skill 从 device-input 改名为 device-use |
| [Evolutions/draft-landscape-coordinates.md](Evolutions/draft-landscape-coordinates.md) | 草案：坐标命令加 `--orientation`，横屏截图上读的坐标由 device-use 换算成竖屏 |
| [Evolutions/draft-screenshot-after-input.md](Evolutions/draft-screenshot-after-input.md) | 草案：发输入的命令加 `--screenshot`，动作后在同一连接里截图 |
| [Evolutions/draft-open-url-and-uninstall.md](Evolutions/draft-open-url-and-uninstall.md) | 草案：新增 `open-url` 与 `uninstall` |
| [Evolutions/draft-screen-text-recognition.md](Evolutions/draft-screen-text-recognition.md) | 草案：用 Vision 识别截图文字，`find-text`、`tap --text`、`wait-for-text`，`paste` 自动允许确认框与恢复剪贴板 |
| [Evolutions/draft-automatic-orientation.md](Evolutions/draft-automatic-orientation.md) | 草案：`--orientation` 默认 `auto`，按显示器报告的界面方向自动换算横屏坐标 |
