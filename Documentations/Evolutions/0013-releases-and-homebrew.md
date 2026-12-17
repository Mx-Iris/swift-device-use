# 0013 - 每个版本发 GitHub release，并能用 Homebrew 安装

- **状态**: Implemented
- **作者**: JH
- **创建日期**: 2026-12-17
- **最后更新**: 2026-12-17
- **所属愿景**: 无
- **关联提案**: [0012 常驻进程](0012-shared-connection-daemon.md)（0.11.0，第一个要发的版本；brew 升级后常驻进程自然换新）；[0002 随库发布的 agent 插件](0002-agent-plugin.md)（skill 的前置检查教 agent 怎么安装与升级）
- **实现分支 / PR**: `feature/releases-and-homebrew`
- **配套文档**: [发版说明](../Internal/Releasing.md)
- **网页版**: 同目录同名的 `.html`

## 摘要

命令行的版本号每变一次，就发一个 GitHub release，附上编好的 Apple Silicon 二进制，并更新新建的 tap 仓库 `Mx-Iris/homebrew-tap` 里的 formula。用户用 `brew install mx-iris/tap/device-use` 安装、`brew upgrade device-use` 升级，不再需要克隆仓库、自己编译；每个 release 的说明末尾都推荐用 brew 安装。发版由一个本地脚本完成，第一次发 0.11.0。

## 动机

- **只能从源码编**：README 与 skill 的安装办法都是克隆仓库后双击 `Install device-use.command` 或 `swift build -c release`。依赖 FrameworkToolbox 的宏会连带编 swift-syntax，第一次要几分钟；升级要先拉取再重编。agent 遇到旧版本只能停下请用户去编（skill 第 1 节）。
- **没有版本记录**：仓库公开（`Mx-Iris/swift-device-use`），但 2026-12-17 查到没有一个 tag、没有一个 release（`git tag`、`gh release list` 都为空）。用户和协作的会话（如 FormMaster 的验收会话）看不到哪一版改了什么，也没有可以指名的版本可装。
- **0.11.0 刚落地**：常驻进程（提案 0012）明显改变了耗时与恢复步骤，是第一个值得正式发布的版本。

## 前期调研

- **桩只有 arm64**：`Frameworks/CoreDevice.xcframework` 只有 `macos-arm64` 一个切片，`.tbd` 的 targets 是 `arm64-macos`、`arm64e-macos`，所以编出来的二进制只能是 arm64。macOS 27 只支持 Apple Silicon，不损失用户。
- **运行时要 Xcode 27**：二进制按绝对 install name 加载 `/Library/Developer/PrivateFrameworks/CoreDevice.framework`（README「How it works」），这个框架由 Xcode 27 首次启动时装上；没有它进程一启动就因 dyld 找不到库而退出。
- **源码编很慢**：`Package.swift` 是 `swift-tools-version: 6.2`、`platforms: [.macOS(.v15)]`，依赖 FrameworkToolbox（宏要编 swift-syntax）与 swift-argument-parser。
- **前人怎么做的**：同一作者的 `swift-section` 在 homebrew-core 里，tag 写成 `0.28.0`（不带 v），formula 从 tag 的源码包编。device-use 依赖私有框架、离不开 Xcode 27，进不了 homebrew-core，只能放自己的 tap。
- **账号与工具**：本机 `gh` 已登录 `Mx-Iris`，权限含 `repo`；`Mx-Iris/homebrew-tap` 还不存在；本机 Homebrew 7.0.21；仓库许可证是 MIT。
- **现有安装脚本**：`Install device-use.command` 用 `swift build -c release` 编，在有 `queued-build` 的机器上经它排队，再把 `.build/release/device-use` 链接到 `~/.local/bin`。发版脚本沿用这个排队写法。
- **常驻进程与升级**：常驻进程的身份含解析后的可执行文件路径与修改时间（提案 0012），brew 升级后 Cellar 里的路径变了，下一条命令自然拉起新的常驻进程，旧的空闲 10 分钟后退出，不用额外处理。
- **验收时核实**：Homebrew 下载 formula 资源时不加 `com.apple.quarantine`，没公证的二进制装好就能运行（见实测结果）。

## 提议方案

**什么时候发版。** 命令行的 `version`（`Sources/DeviceUseCommand/DeviceUseCommandLine.swift`）变了的改动，合进 `main` 并推送之后，紧接着发版，版本号就是这个 `version`。只改 skill 文字、只升插件版本的不发：插件经 marketplace 直接从 git 取，不走 release。这条规则写进 `CLAUDE.md` 与 `AGENTS.md`，收尾的 agent 照做。

**tag。** 写成 `<version>`，不带 v（与 `swift-section` 一致），带注释，指向发版时已推送的 `main` 提交。

**发版脚本。** `Scripts/Release.sh <version> --notes <file>`，在装了 Xcode 27 的 Apple Silicon Mac 上跑，依次：
- 检查：参数与 `version` 相同；说明文件存在且不空；tap 检出在默认分支上（Homebrew 只读它）、干净、不落后于远端，领先的只能是本版本的 formula 提交（上次推送失败留下的）；正式发布时另查工作区干净、`gh` 已登录 github.com，还没有这个 tag 时要在 `main` 上且与 `origin/main` 一致，已有 tag 时要正好在 tag 那个提交上、且它在 `origin/main` 里（`main` 前进后在 tag 上收尾）。检查里的任何失败（包括 `git fetch`）都是退出码 2，什么都没编、没发布。
- 编译：`swift build -c release`（预检已要求在 Apple Silicon 上跑，原生编出来就是 arm64），有 `queued-build` 就经它排队；`--scratch-path` 可以指定，agent 照规矩用自己的目录。
- 核对：编出的 `device-use --version` 等于版本号，`lipo -archs` 是 `arm64`，链接着 CoreDevice。
- 打包：`device-use-<version>-macos-arm64.tar.gz`，内含 `device-use` 与 `LICENSE`，算 SHA-256。
- 发布：打 tag 并推送；`gh release create` 上传压缩包，说明用 `--notes` 的文件，末尾由脚本接上固定的「Install」一段；从公开地址下载这个压缩包，用下载到的文件的 SHA-256 整份重写 tap 里的 `Formula/device-use.rb`，提交并推送。先确认能公开下载再写 formula，formula 不会指向下载不了的地址。
- `--dry-run` 做检查（不查本仓库的分支与推送状态，tap 照查）、编译、核对、打包，并打印 formula 的预览，什么都不发布。
- 中途失败可以原样重跑：tag 已在当前提交上就跳过；release 已存在就不重新上传，缺文件时补传、还是草稿就发布；formula 提交了却没推上去的，预检放行、接着推送。formula 一律取公开下载到的文件的校验和，与用户下载到的永远对得上。编译、核对、打包失败时退出码 1、什么都没发布；发布阶段失败时退出码 1、重跑接着做。

**release 说明。** 收尾的 agent 照 `write-release-notes` skill 写用户看得到的变化。脚本在末尾接上固定的「Install」：推荐 `brew install mx-iris/tap/device-use`，已装的 `brew upgrade device-use`；写明要 Apple Silicon 与 Xcode 27；从源码编的办法放在后面。

**tap 仓库。** 新建公开仓库 `Mx-Iris/homebrew-tap`，本地检出放在 `/Volumes/Repositories/Private/Personal/Other/homebrew-tap`（脚本默认找这里，`--tap <path>` 可改）。里面是 `Formula/device-use.rb` 与一份英文 README；以后别的工具也可以放进来。formula 安装预编译二进制，要求 arm64 与 Xcode 27，`brew test` 跑 `device-use --version`。

**文档里的安装方式。** README 的「Install」把 brew 放在第一位，源码编与 `Install device-use.command` 留作第二种；skill 第 1 节的安装、升级指引加上 brew 命令（插件版本升到 0.11.1，命令行仍是 0.11.0）；使用指南开头加一段安装。维护者的发版步骤写进 `Documentations/Internal/Releasing.md`。

### 非目标

- **进 homebrew-core**：依赖 Xcode 27 的私有框架，不符合它的收录要求。
- **Intel 与通用二进制**：CoreDevice 桩只有 arm64，macOS 27 也只支持 Apple Silicon。
- **GitHub Actions 自动发版**：用户选了本地脚本；runner 上未必有 Xcode 27，CoreDevice 也没法在 CI 里实测。
- **签名与公证**：brew 装的不带隔离属性（验收时核实），用不上；只有以后要让人直接下载压缩包时才考虑。
- **给库（`DeviceUse`）单独发包**：SwiftPM 直接按 tag 取源码，有了 tag 就够了。

## 改动地图

| 文件 / 类型 | 动作 | 改什么 | 为什么 | 步骤 |
|---|---|---|---|---|
| `Scripts/Release.sh` | 新增 | 检查、编译、核对、打包、打 tag、建 release、下载公开文件、重写 formula；`--dry-run`、`--tap`、`--scratch-path`；可重跑，`main` 前进后可在 tag 上收尾 | 每个版本都用同一套步骤发 | 1 |
| `Scripts/TestRelease.sh` | 新增 | 用本地裸仓库与替身 `gh`、`curl` 把发版脚本的各种情况跑一遍，不发到 GitHub | 发布是一次性的对外操作，重跑的分支要先跑过 | 审查 |
| `Mx-Iris/homebrew-tap`（新仓库）· `README.md` | 新增 | tap 的用法与收录的工具 | brew 安装的来源 | 2 |
| `Mx-Iris/homebrew-tap` · `Formula/device-use.rb` | 新增 | 预编译二进制的 formula，由发版脚本整份写出 | 同上 | 4 |
| `AGENTS.md`（`CLAUDE.md` 是指向它的符号链接） | 修改 | 加「Releases」一节：版本号变了就在收尾时发版，怎么跑脚本 | 让以后每次收尾的 agent 都发 | 3 |
| `Documentations/Internal/Releasing.md` | 新增 | 发版步骤、脚本参数与出错后怎么重跑、tap 的位置 | 维护者文档 | 3 |
| `Documentations/README.md` | 修改 | 登记发版说明与本提案 | 文档索引 | 3 |
| `README.md` | 修改 | 「Install」先写 brew，再写源码编 | 用户首选的安装方式 | 3 |
| `AgentPlugins/device-use/skills/device-use-cli/SKILL.md`、`references/troubleshooting.md` | 修改 | 安装与升级指引加 brew 命令 | agent 能告诉用户最省事的装法 | 3 |
| `AgentPlugins/device-use/.claude-plugin/plugin.json`、`.codex-plugin/plugin.json` | 修改 | 版本 0.11.1 | skill 改了就升插件版本 | 3 |
| `Documentations/Guides/CommandLineUsage.md` | 修改 | 开头加「安装」 | 使用指南从安装讲起 | 3 |
| `Tests/DeviceUseCommandTests/AgentPluginTests.swift` | 修改 | 新测试：README、skill 与 troubleshooting 都写了 brew 的安装与升级命令 | 文档改动有测试守着 | 3 |

## 架构图

改了什么：

```text
swift-device-use (this repository)
├── + Scripts/Release.sh              build, package, tag, release, formula
├── ~ README.md, SKILL.md, guide      brew first, building from source second
└── ~ CLAUDE.md, AGENTS.md            + Releases: every version change is released

GitHub
├── + Mx-Iris/swift-device-use releases   <version>: device-use-<version>-macos-arm64.tar.gz
└── + Mx-Iris/homebrew-tap               Formula/device-use.rb -> that release asset

user's Mac
└── brew install mx-iris/tap/device-use   -> /opt/homebrew/bin/device-use (arm64, needs Xcode 27)
```

发一个版本：

```text
Scripts/Release.sh 0.12.0 --notes notes.md
  -> preflight   version matches, gh logged in, clean; main == origin/main, or HEAD is the tag's commit
                 already in origin/main; tap on its default branch, clean, ahead only by this formula
  -> build       swift build -c release (arm64 host)   (through queued-build when present)
  -> check       --version == 0.12.0, lipo: arm64, links CoreDevice
  -> package     device-use-0.12.0-macos-arm64.tar.gz (device-use, LICENSE) + sha256
                 (--dry-run stops here and prints the formula)
  -> tag         git tag -a 0.12.0; git push origin 0.12.0          (skipped when it marks HEAD already)
  -> release     gh release create 0.12.0 <asset> --notes notes + Install section
                                                                    (exists: upload if missing, publish a draft)
  -> download    the public asset URL (up to 5 tries); its sha256 goes into the formula
  -> formula     homebrew-tap/Formula/device-use.rb rewritten, committed, pushed (unpushed commit: pushed)
```

## 界面原型图

无：命令行与发布流程，没有界面。

## 详细设计

脚本用法与退出码：

```text
Scripts/Release.sh <version> --notes <file> [--tap <path>] [--scratch-path <path>] [--dry-run]

  <version>          must equal `version` in Sources/DeviceUseCommand/DeviceUseCommandLine.swift
  --notes <file>     release notes written for this version; the Install section is appended
  --tap <path>       the homebrew-tap checkout (default /Volumes/Repositories/Private/Personal/Other/homebrew-tap)
  --scratch-path     SwiftPM build folder (default <repository>/.build)
  --dry-run          check, build, verify and package only; print the formula

Exit status: 0 published (or dry run passed), 1 a step failed (rerun to continue), 2 usage or preflight error
(nothing built or published).
```

formula（版本与 SHA-256 由脚本填）：

```ruby
class DeviceUse < Formula
  desc "Drive a physical iPhone or iPad from a Mac: touches, keys, buttons, screenshots"
  homepage "https://github.com/Mx-Iris/swift-device-use"
  url "https://github.com/Mx-Iris/swift-device-use/releases/download/0.11.0/device-use-0.11.0-macos-arm64.tar.gz"
  sha256 "<sha256>"
  license "MIT"

  depends_on arch: :arm64
  depends_on xcode: "27.0"

  def install
    bin.install "device-use"
  end

  test do
    assert_equal version.to_s, shell_output("#{bin}/device-use --version").strip
  end
end
```

release 说明末尾接上的「Install」：

````markdown
## Install

```sh
brew install mx-iris/tap/device-use
```

Already installed with Homebrew: `brew upgrade device-use`. It needs an Apple silicon Mac with Xcode 27 installed and opened once. To build from source instead, see the [README](https://github.com/Mx-Iris/swift-device-use#install).
````

`CLAUDE.md` 与 `AGENTS.md` 新增的一节：

```markdown
## Releases

Every change of `version` in `Sources/DeviceUseCommand/DeviceUseCommandLine.swift` is released once it is in `main` and pushed: write the notes for that version (user-visible changes only), then run `Scripts/Release.sh <version> --notes <file>` with your own `--scratch-path`. It tags the commit, publishes the GitHub release with the Apple silicon binary and an Install section that recommends Homebrew, and updates `Formula/device-use.rb` in `Mx-Iris/homebrew-tap` (checked out at `/Volumes/Repositories/Private/Personal/Other/homebrew-tap`; `--tap` picks another checkout). If a step fails, run the same command again: it keeps what is done. Changes that bump only the plugin version are not released. See `Documentations/Internal/Releasing.md`.
```

## 影响

### 下游影响

- 用户与 agent：多了 brew 这种安装方式，升级只要 `brew upgrade device-use`；源码编照旧可用。
- 协作的会话（如 FormMaster 的验收会话）：可以按版本号指名要装哪一版。
- 已经用 `~/.local/bin/device-use` 链接的：链接还在，PATH 里排在 `/opt/homebrew/bin` 前面的那个生效；README 写明两种只留一种。

### 文档与示例

README、skill（插件 0.11.1）、使用指南、`CLAUDE.md` 与 `AGENTS.md`、新的发版说明，见改动地图。

## 落地步骤

1. **发版脚本**（已完成） —— `Scripts/Release.sh`
   - 依赖：无
   - 行为：版本号对不上就报用法错误（退出码 2）；`--dry-run` 编出 arm64 的 `device-use`、版本正确、打出含 `device-use` 与 `LICENSE` 的压缩包，并打印 formula；正式发布中途失败后重跑会跳过已做的步骤
   - 验收：在功能分支上跑 `Scripts/Release.sh 0.11.0 --notes <file> --dry-run --scratch-path <agent 目录>` → 退出码 0，压缩包里两个文件，`device-use --version` 是 0.11.0，`lipo -archs` 是 arm64，formula 预览里的 SHA-256 与 `shasum -a 256` 一致；再跑 `Scripts/Release.sh 0.10.9 --notes <file> --dry-run` → 退出码 2，说明版本对不上
   - 证据：dry run 退出码 0，`tar -tzf` 列出 `device-use`、`LICENSE`，解开后 `--version` 输出 `0.11.0`、`lipo -archs` 输出 `arm64`，预览里的 `sha256` 与 `shasum -a 256` 同为 `556ec8e1…8ad1`；`0.10.9` 退出码 2：`Error: 0.10.9 is not the command line's version, 0.11.0 (…)`
2. **tap 仓库**（已完成） —— 新建 `Mx-Iris/homebrew-tap`，写 README，检出到默认位置
   - 依赖：无
   - 行为：公开仓库，`brew tap mx-iris/tap` 能加上
   - 验收：`gh repo view Mx-Iris/homebrew-tap --json visibility` → `PUBLIC`；`brew tap mx-iris/tap` 退出码 0，之后 `brew untap mx-iris/tap`
   - 证据：`gh repo view` → `PUBLIC main`；`brew tap mx-iris/tap` → `Tapped (13 files, 5.3KB).`、退出码 0；`brew untap mx-iris/tap` → `Untapped`。本地检出在 `/Volumes/Repositories/Private/Personal/Other/homebrew-tap`
3. **文档与规则**（已完成） —— `CLAUDE.md`、`AGENTS.md`、`Releasing.md`、README、skill、troubleshooting、两份 `plugin.json`、使用指南、索引、插件测试
   - 依赖：步骤 1
   - 行为：`readmeSkillAndTroubleshootingNameTheHomebrewInstall`（README、skill 与 troubleshooting 都写了 `brew install mx-iris/tap/device-use` 与 `brew upgrade device-use`）；插件两份版本相同
   - 验收：`swift test` 全部通过；`claude-isolated plugin validate AgentPlugins/device-use` 与 `… .claude-plugin/marketplace.json --strict` 都通过
   - 证据：新测试先在改文档前失败（6 处：三个文件各缺两条命令），改完后全部测试 `283 + 177 + 2` 通过；两条 `claude-isolated plugin validate` 都是 `✔ Validation passed`
4. **发 0.11.0**（已完成） —— 本功能合进 `main` 并推送后，照 `write-release-notes` 写 0.11.0 的说明，跑 `Scripts/Release.sh 0.11.0 --notes <file>`
   - 依赖：步骤 1、2、3
   - 行为：tag `0.11.0`、release 带压缩包与「Install」一段、tap 里的 formula 指向它
   - 验收：`gh release view 0.11.0` → 有 `device-use-0.11.0-macos-arm64.tar.gz`，说明末尾是「Install」；本机 `brew install mx-iris/tap/device-use` → `$(brew --prefix)/bin/device-use --version` 是 0.11.0，`xattr` 没有 `com.apple.quarantine`，`brew test device-use` 通过；验收后 `brew uninstall device-use` 与 `brew untap mx-iris/tap`，不动用户现有的 `~/.local/bin` 链接
   - 证据：`Scripts/Release.sh 0.11.0 --notes …` 退出码 0，tag `0.11.0` 标在 `4063709`；`gh release view 0.11.0` → 不是草稿，文件 `device-use-0.11.0-macos-arm64.tar.gz`，说明末尾是「Install」；tap 提交 `device-use 0.11.0`。`brew install mx-iris/tap/device-use` 退出码 0，`/opt/homebrew/bin/device-use --version` → `0.11.0`，`xattr` 里没有 quarantine。`brew test` 卡在 Homebrew 给自己装测试 gem 的 `bundle install`（联网），停掉了；它测的 `--version` 已直接核对。之后已卸载并 untap

## 实测结果

2026-12-17，公司 Mac Studio（macOS 27.2，Xcode 27.2），Homebrew 7.0.21。

- **发布**：0.11.0 一次跑通，脚本从编译到推 formula 约 1 分钟（编译走增量）；release 是正式版、带一个文件，formula 的校验和取自公开下载到的文件。
- **brew 安装**：几秒装好；brew 下载的二进制不带 `com.apple.quarantine`，直接能运行；`depends_on xcode: "27.0"` 在装了 Xcode 27.2 的机器上放行。
- **发版脚本的测试**：`Scripts/TestRelease.sh` 47 项检查全过；用审查前的脚本跑时，新加的组按预期失败。
- **完整验证**：`swift test` 全部通过（283 + 177 + 2）；`claude-isolated plugin validate` 插件与市场两条都通过。
- **没做的**：`brew test`、`brew audit` 卡在 Homebrew 自己装 gem（要联网），没跑完。

## 后续项

- **用 GitHub Actions 在推 tag 时自动编**：runner 有了 Xcode 27 时再考虑。
- **签名与公证**：要让人不经 brew 直接下载压缩包时再做。

## 决策日志

| 日期 | 变更 | 说明 |
|---|---|---|
| 2026-12-17 | Created as Draft | 用户要求以后每个版本都发 release，并加 Homebrew 安装方式；轻量档 |
| 2026-12-17 | 可选工序 | 用了带验收；独立方案对比与做小实验没有问（轻量档，技术事实已查清：桩只有 arm64、运行时要 Xcode 27） |
| 2026-12-17 | formula 放新建的 `Mx-Iris/homebrew-tap` | 用户选定；安装命令短，以后别的工具也能放。否了放在本仓库的 `Formula/`：用户要先带 URL 手动 tap，命令长 |
| 2026-12-17 | brew 装预编译的 arm64 二进制 | 用户选定；几秒装好。否了装时从源码编：要编 swift-syntax，一次几分钟 |
| 2026-12-17 | 本地脚本发版 | 用户选定；在有 Xcode 27 的 Mac 上编最可靠。否了 GitHub Actions：runner 未必有 Xcode 27，出问题难查 |
| 2026-12-17 | release 说明推荐用 brew 安装 | 用户要求；由脚本在说明末尾接上固定的「Install」一段，不靠每次手写 |
| 2026-12-17 | 用户批准，开始实现 | 状态改 Accepted |
| 2026-12-17 | 第 1 步：不加 `--arch arm64` | 预检已要求在 Apple Silicon 上跑，原生编译就是 arm64，并由 `lipo -archs` 核对；`--arch` 会让 SwiftPM 改走 XCBuild、产物换位置 |
| 2026-12-17 | Implemented | 合进 `main`、编号 0013，0.11.0 已发布。配套文档是新写的发版说明 `Documentations/Internal/Releasing.md`；没有新术语 |
| 2026-12-17 | 第 4 步：`brew test` 没跑完 | 卡在 Homebrew 给自己装测试 gem 的 `bundle install`（联网），按规矩不动网络设置；它测的 `--version` 已直接核对 |
| 2026-12-17 | 第 3 轮审查：预检失败的提示说“这次运行”，已有 tag 时说明之前发布了一部分；测试补齐预检；formula 描述 79 个字符 | 重跑时预检失败原先说“什么都没编、没发布”，会让人以为可以删 tag 重来；前两轮修过的几条预检行为只手工复现过；`brew audit` 要求描述不超过 80 个字符。这一轮的修复没有再复审 |
| 2026-12-17 | 第 2 轮审查：tap 要在默认分支；`main` 前进后在 tag 上收尾；加 `Scripts/TestRelease.sh` | formula 推到别的分支 Homebrew 看不到；发布中途失败后 `main` 又前进了，原样重跑过不了预检；重跑的几条分支原先一条都没跑过，发布又是一次性的对外操作，所以用本地裸仓库与替身 `gh`、`curl` 把它们跑一遍并永久保留 |
| 2026-12-17 | 审查：formula 取公开下载到的文件的校验和，草稿先发布 | 原先 formula 先推送、最后才核对公开下载；残留的草稿 release 会让 formula 指向下载不了的地址。现在先下载再写 formula |
| 2026-12-17 | 审查：tap 只许领先本版本的 formula 提交；预检失败一律退出码 2；dry run 也查 tap | 推 formula 失败后原样重跑会被“与远端一致”的检查拦下；预检里 `git fetch` 失败原先退出码是 1，还提示重跑会保留已做的；dry run 查 tap 才能在发布前发现 tap 的问题，也让这条能复现 |
| 2026-12-17 | 第 1 步：每次打的压缩包校验和不同 | tar 里带文件时间，重编一次校验和就变；所以 formula 一律取 release 上那份文件的校验和，重跑时不重新上传 |
