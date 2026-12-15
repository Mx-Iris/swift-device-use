# 已裁决清单

代码审查里判为误报、不修，或改了做法的发现。每次审查开始前先对照本表：裁决的理由仍成立的条目不再报；新证据推翻了理由的，更新这一行并重新裁决。

| 日期 | 发现 | 位置 | 裁决 | 理由 |
|------|------|------|------|------|
| 2026-12-15 | 功能分支按落地步骤分开提交，代码与 skill、文档不在同一个提交里，违反 `CLAUDE.md`“When a command-line subcommand, option, default or error code changes, update the skill in the same commit”与“Documentation lands in the same commit as the code it describes” | `feature/landscape-coordinates` 的各个提交；0003、0004 落地时也是这样 | 已修（改做法） | 功能分支保留分步历史便于审查与回溯；合进 `main` 时每份提案压成一个提交，`main` 上的每个提交里代码、skill 与文档一致 |
