# device-use 怎么发版

> 面向维护者与收尾的 agent。配套提案：[每个版本发 GitHub release，并能用 Homebrew 安装](../Evolutions/0013-releases-and-homebrew.md)。

## 什么时候发

命令行的 `version`（`Sources/DeviceUseCommand/DeviceUseCommandLine.swift`）变了的改动合进 `main` 并推送之后，紧接着发，版本号就是这个 `version`。只改 skill、只升插件版本的不发：插件经 marketplace 直接从 git 取。

## 前提

- Apple Silicon 的 Mac，装好 Xcode 27 并打开过一次：脚本核对编出的二进制链接着 `/Library/Developer/PrivateFrameworks/CoreDevice.framework`。
- `gh` 登录的账号能推本仓库的 tag、建 release，也能推 `Mx-Iris/homebrew-tap`。
- tap 仓库检出在 `/Volumes/Repositories/Private/Personal/Other/homebrew-tap`，停在默认分支 `main` 上（Homebrew 只读默认分支）。另一台 Mac 上没有就 `git clone https://github.com/Mx-Iris/homebrew-tap.git` 到同一路径，或者给脚本传 `--tap <path>`。
- 本仓库在 `main` 上、工作区干净、与 `origin/main` 一致；tap 检出干净、与远端一致。

## 步骤

1. **写说明**：照 `write-release-notes` skill，只写用户看得到的变化，存成一个临时文件，不进仓库。不用写安装：脚本会在末尾接上固定的「Install」一段，推荐 `brew install mx-iris/tap/device-use`、已装的 `brew upgrade device-use`。
2. **先试一遍**：`Scripts/Release.sh <version> --notes <file> --dry-run --scratch-path <自己的构建目录>`。它只检查、编译、核对、打包，打印 formula，不发布；不查本仓库的分支与推送状态（功能分支上也能跑），但照样检查 tap 检出。
3. **发布**：同一条命令去掉 `--dry-run`。
4. **核对**：`brew update && brew upgrade device-use`（没装过就 `brew install mx-iris/tap/device-use`），`device-use --version` 是新版本。

agent 跑脚本时照全局规则给 `--scratch-path` 指定自己的目录；脚本在有 `queued-build` 的机器上经它排队编译。

## 脚本做了什么

| 阶段 | 内容 | 失败时 |
|---|---|---|
| 预检 | 版本号格式与 `version` 一致；说明文件不空；Apple Silicon；装了 CoreDevice；tap 检出在默认分支上、干净、不落后于远端，领先的只能是本版本的 formula 提交（上次推送失败留下的）。正式发布时另查：`gh` 已登录 github.com、工作区干净；还没有这个 tag 时要在 `main` 上且与 `origin/main` 一致，已有 tag 时要正好在 tag 那个提交上、且它在 `origin/main` 里 | 退出码 2，这次运行什么都没编、没发布 |
| 编译 | `swift build -c release`（本机就是 arm64） | 退出码 1，什么都没发布 |
| 核对 | `--version` 等于版本号；`lipo -archs` 只有 `arm64`；链接着 CoreDevice | 退出码 1，什么都没发布 |
| 打包 | `<scratch>/release-artifacts/<version>/device-use-<version>-macos-arm64.tar.gz`，内含 `device-use` 与 `LICENSE`；`--dry-run` 到此为止 | 退出码 1，什么都没发布 |
| tag | 带注释的 `<version>`（不带 v）指向当前提交并推送；已在当前提交上就跳过 | 退出码 1 |
| release | `gh release create`，标题 `device-use <version>`，说明是你的文件加「Install」。已存在就不重建：缺文件时补传，还是草稿就发布 | 退出码 1 |
| 下载 | 从公开地址下载 release 上的压缩包（最多试 5 次），算 SHA-256 | 退出码 1 |
| formula | 用下载到的文件的 SHA-256 整份重写 tap 里的 `Formula/device-use.rb`，有变化才提交 `device-use <version>`，有没推送的提交就推送 | 退出码 1 |

## 出错了

- **退出码 2**：预检没过（包括预检里的 `git fetch` 失败），这次运行什么都没编、没发布，按提示改完再跑。已有这个版本的 tag 时，提示还会说之前的运行已经发布了一部分：按下面「重跑前 `main` 又前进了」收尾，不要删 tag 重来。`git fetch` 失败且本地有与远端不同的同名 tag（另一台 Mac 已经发过），先 `git tag -d <version>`。
- **退出码 1**：某一步失败。编译、核对、打包失败时什么都没发布；发布阶段失败时，修好原因后原样重跑同一条命令：tag 已在当前提交上就跳过；release 已存在就不重新上传，草稿会被发布；formula 提交了但没推上去的，重跑时预检放行、接着推送。
- **重跑前 `main` 又前进了**：脚本会拦下并提示到 tag 那个提交上收尾：`git worktree add <临时路径> <version>`，在那里跑同一条命令（`<临时路径>/Scripts/Release.sh …`），做完删掉这个 worktree。
- **下载一直失败**：release 上可能留着一个没传完的同名文件。按提示 `gh release delete-asset <version> <文件名> --repo Mx-Iris/swift-device-use` 删掉再重跑，脚本会补传。
- **为什么 formula 只认公开下载到的那份文件**：tar 里带着文件时间，同一份代码每编一次压缩包的 SHA-256 都不同；先确认公开地址能下载、再用下载到的文件算校验和写 formula，formula 与用户下载到的永远一致，也不会指向一个下载不了的地址。
- **发错了要撤回**：`gh release delete <version> --cleanup-tag --repo Mx-Iris/swift-device-use` 删掉 release 与远端 tag，`git tag -d <version>` 删本地 tag，再在 tap 仓库里 `git revert` 那次 `device-use <version>` 提交并推送。已经 `brew upgrade` 过的用户不受撤回影响，下次 `brew upgrade` 回到 formula 指的版本。

## 改了发版脚本之后

跑 `Scripts/TestRelease.sh --scratch-path <自己的构建目录>`。它用本地裸仓库代替本仓库与 tap 的远端，用替身 `gh` 与 `curl` 把 release 存在临时文件夹里，把 dry run（含不在 `main` 上时）、首发、重跑不变、草稿、缺文件、formula 推送失败、`main` 前进后在 tag 上收尾、版本号对不上、tap 领先别的提交、tap 的远端连不上、tap 不在默认分支几种情况都跑一遍，什么都不发到 GitHub。全部通过退出码 0。

## formula 与安装

- 安装的是 release 上的预编译二进制，不在用户机器上编译；formula 要求 `arch: :arm64` 与 Xcode 27（`depends_on xcode: "27.0"`），`brew test` 跑 `device-use --version`。
- Homebrew 下载 formula 的文件不加 `com.apple.quarantine`，没公证的二进制装好就能运行（发 0.11.0 时核实）。`brew test`、`brew audit` 第一次跑要先给 Homebrew 装 gem，要能联网。
- brew 升级后可执行文件换了路径，下一条命令自然拉起新的常驻进程，旧的空闲 10 分钟后退出。
- 用户同时有 brew 版和 `~/.local/bin` 的源码版时，`PATH` 里排在前面的那个生效；README 让用户只留一种。
