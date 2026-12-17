# Evolutions

- **项目类型**: library

本目录存放 `swift-device-use`（0.3.0 及以前叫 `swift-device-input`）的演进提案。进行中的提案命名为 `draft-<slug>.md`，实现合进 `main` 时才分配编号。

| # | 标题 | 状态 |
|---|------|------|
| 0001 | [经 CoreDevice 远程 HID 控制真机输入的库与命令行](0001-physical-device-input.md) | Implemented |
| 0002 | [随库发布的 agent 插件：教 agent 用 device-input 操控真机](0002-agent-plugin.md) | Implemented |
| 0003 | [`device-input run`：一次连接连续执行多步输入](0003-run-script.md) | Implemented |
| 0004 | [device-input 补齐截图、转方向、更多手势与 App 控制](0004-self-contained-device-control.md) | Implemented |
| 0005 | [项目与产品改名为 device-use](0005-rename-to-device-use.md) | Implemented |
| 0006 | [横屏截图上读的坐标由 device-use 自己换算](0006-landscape-coordinates.md) | Implemented |
| 0007 | [发完输入顺手截图：`--screenshot <path>`](0007-screenshot-after-input.md) | Implemented |
| 0008 | [打开 URL 与卸载 App：`open-url`、`uninstall`](0008-open-url-and-uninstall.md) | Implemented |
| 0009 | [截图找字：按文字定位、点击与等待，并据此处理粘贴确认框、恢复剪贴板](0009-screen-text-recognition.md) | Implemented |
| 0010 | [自动判断界面方向：坐标命令默认按屏幕当前方向换算](0010-automatic-orientation.md) | Implemented |
| 0011 | [真机走查反馈：等画面静止、截图截一块、脚本逐步截图](0011-stable-screen-regions-and-step-screenshots.md) | Implemented |
| 0012 | [常驻进程：各条命令共用到设备的连接](0012-shared-connection-daemon.md) | Implemented |
| draft | [每个版本发 GitHub release，并能用 Homebrew 安装](draft-releases-and-homebrew.md) | In Progress |
