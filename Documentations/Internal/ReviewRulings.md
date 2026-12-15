# 已裁决清单

代码审查里判为误报、不修，或改了做法的发现。每次审查开始前先对照本表：裁决的理由仍成立的条目不再报；新证据推翻了理由的，更新这一行并重新裁决。

| 日期 | 发现 | 位置 | 裁决 | 理由 |
|------|------|------|------|------|
| 2026-12-15 | 功能分支按落地步骤分开提交，代码与 skill、文档不在同一个提交里，违反 `CLAUDE.md`“When a command-line subcommand, option, default or error code changes, update the skill in the same commit”与“Documentation lands in the same commit as the code it describes” | `feature/landscape-coordinates` 的各个提交；0003、0004 落地时也是这样 | 不修（沿用既有做法），待用户定 | `main` 是线性历史，0003、0004 都是把分步提交快进进来的；收尾流程禁止 squash，逐提交合规又要改写已推送的功能分支（强推）。代码与文档在同一次落地里一起进 `main`，中间提交不单独发布 |
| 2026-12-15 | `pinch` / `rotate` 的中心离横屏边缘太近时，`locationOutOfBounds` 的说明给的是换算后的原生竖屏比例，不是调用方传的横屏坐标 | `Sources/DeviceUse/Gestures/GesturePlanner.swift:134, 161` | 不修 | 只是说明文字对不上，不影响送达的输入；调用方看到越界就会换中心点 |
