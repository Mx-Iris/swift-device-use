# device-use 怎么发版

> 面向维护者与收尾的 agent。配套提案：[每个版本发 GitHub release，并能用 Homebrew 安装](../Evolutions/draft-releases-and-homebrew.md)。

## 什么时候发

命令行的 `version`（`Sources/DeviceUseCommand/DeviceUseCommandLine.swift`）变了的改动合进 `main` 并推送之后，紧接着发，版本号就是这个 `version`。只改 skill、只升插件版本的不发：插件经 marketplace 直接从 git 取。

## 前提

- Apple Silicon 的 Mac，装好 Xcode 27 并打开过一次：脚本核对编出的二进制链接着 `/Library/Developer/PrivateFrameworks/CoreDevice.framework`。
- `gh` 登录的账号能推本仓库的 tag、建 release，也能推 `Mx-Iris/homebrew-tap`。
- tap 仓库检出在 `/Volumes/Repositories/Private/Personal/Other/homebrew-tap`。另一台 Mac 上没有就 `git clone https://github.com/Mx-Iris/homebrew-tap.git` 到同一路径，或者给脚本传 `--tap <path>`。
- 本仓库在 `main` 上、工作区干净、与 `origin/main` 一致；tap 检出干净、与远端一致。

## 步骤

1. **写说明**：照 `write-release-notes` skill，只写用户看得到的变化，存成一个临时文件，不进仓库。不用写安装：脚本会在末尾接上固定的「Install」一段，推荐 `brew install mx-iris/tap/device-use`、已装的 `brew upgrade device-use`。
2. **先试一遍**：`Scripts/Release.sh <version> --notes <file> --dry-run --scratch-path <自己的构建目录>`。它只检查、编译、核对、打包，打印 formula，不发布；不查分支与推送状态，功能分支上也能跑。
3. **发布**：同一条命令去掉 `--dry-run`。
4. **核对**：`brew update && brew upgrade device-use`（没装过就 `brew install mx-iris/tap/device-use`），`device-use --version` 是新版本。

agent 跑脚本时照全局规则给 `--scratch-path` 指定自己的目录；脚本在有 `queued-build` 的机器上经它排队编译。

## 脚本做了什么

| 阶段 | 内容 | 失败时 |
|---|---|---|
| 预检 | 版本号格式与 `version` 一致；说明文件不空；Apple Silicon；装了 CoreDevice。正式发布时另查：`gh` 已登录、在 `main` 上且干净、与 `origin/main` 一致、tag 没被别的提交占用、tap 检出干净且与远端一致 | 退出码 2，什么都没做 |
| 编译 | `swift build -c release`（本机就是 arm64） | 退出码 1 |
| 核对 | `--version` 等于版本号；`lipo -archs` 只有 `arm64`；链接着 CoreDevice | 退出码 1 |
| 打包 | `<scratch>/release-artifacts/<version>/device-use-<version>-macos-arm64.tar.gz`，内含 `device-use` 与 `LICENSE`，算 SHA-256；`--dry-run` 到此为止 | 退出码 1 |
| tag | 带注释的 `<version>`（不带 v）指向当前提交并推送；已在当前提交上就跳过 | 退出码 1 |
| release | `gh release create`，标题 `device-use <version>`，说明是你的文件加「Install」；已存在就不重建，只在缺文件时补传 | 退出码 1 |
| formula | 整份重写 tap 里的 `Formula/device-use.rb`（版本、地址、SHA-256），有变化才提交 `device-use <version>` 并推送 | 退出码 1 |
| 核对发布 | 下载 release 上的压缩包，SHA-256 必须等于 formula 里的 | 退出码 1 |

## 出错了

- **退出码 2**：预检没过，什么都没发布，按提示改完再跑。
- **退出码 1**：某一步失败。修好原因后原样重跑同一条命令：tag 已在当前提交上就跳过；release 已存在就不重新上传；formula 已是最新就不提交。
- **为什么 formula 只认 release 上那份文件的校验和**：tar 里带着文件时间，同一份代码每编一次压缩包的 SHA-256 都不同。重跑时脚本下载 release 上已有的压缩包算校验和，formula 与用户下载到的永远一致。
- **发错了要撤回**：`gh release delete <version> --cleanup-tag --repo Mx-Iris/swift-device-use` 删掉 release 与远端 tag，`git tag -d <version>` 删本地 tag，再在 tap 仓库里 `git revert` 那次 `device-use <version>` 提交并推送。已经 `brew upgrade` 过的用户不受撤回影响，下次 `brew upgrade` 回到 formula 指的版本。

## formula 与安装

- 安装的是 release 上的预编译二进制，不在用户机器上编译；formula 要求 `arch: :arm64` 与 Xcode 27（`depends_on xcode: "27.0"`），`brew test` 跑 `device-use --version`。
- Homebrew 下载 formula 的文件不加 `com.apple.quarantine`，没公证的二进制装好就能运行。
- brew 升级后可执行文件换了路径，下一条命令自然拉起新的常驻进程，旧的空闲 10 分钟后退出。
- 用户同时有 brew 版和 `~/.local/bin` 的源码版时，`PATH` 里排在前面的那个生效；README 让用户只留一种。
