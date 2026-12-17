# 0012 - 常驻进程：各条命令共用到设备的连接

- **状态**: Implemented
- **作者**: JH
- **创建日期**: 2026-12-17
- **最后更新**: 2026-12-17
- **所属愿景**: 无
- **关联提案**: [0001 经 CoreDevice 远程 HID 控制真机输入](0001-physical-device-input.md)（`InputSession` 与传输层）；[0003 `run`](0003-run-script.md)（一个会话执行多步、`OutputStreams`）；[0010 自动判断界面方向](0010-automatic-orientation.md)（`readsScreenOrientationFreshly`）
- **实现分支 / PR**: `feature/shared-connection-daemon`
- **配套文档**: [使用指南 › 常驻进程](../Guides/CommandLineUsage.md)；[实现说明](../Internal/CoreDeviceBinding.md)（命令交给常驻进程执行、连接失效就换进程、`accepted`、描述符生命周期、收尾 socket）
- **网页版**: 同目录同名的 `.html`

## 摘要

`device-use` 的第一条命令自动拉起一个常驻进程，此后各条命令把自己整个交给它执行：它一直开着到每台设备的连接，设备上的 `dtuhidd` 不再每条命令多一个会话、多漏一条连接，每条命令也省掉建连接、取能力和 0.5 秒的等待。空闲 10 分钟自行退出；拉不起来时命令照旧在自己的进程里执行。命令行的子命令、选项、输出与退出码不变，只多出 `daemon status`、`daemon stop` 和一个错误码 `resultUnknown`。库的公开 API 不变。

## 动机

- **泄漏只被推迟，没有消失。** 2026-12-17 查明：设备上的 `dtuhidd` 每个会话向 `backboardd` 漏一条管理连接，触控屏接管的延迟随之线性变长；0.10.0 一天里两次在约百次会话后丢掉全部触摸（`Documentations/Internal/CoreDeviceBinding.md`「每个能力取到后都先等 0.5 秒再发」）。0.10.1 让每种输入先等 0.5 秒，只把失效推迟到约 450 次会话；每条命令用到几种输入就开几个会话，一次几百步的界面走查照样会走到那里，而且走到之前手势节奏就开始变形。
- **每条命令都在重复付连接的钱。** 0.10.1 的单条 `tap` 约 1.34 秒（FormMaster 会话实测），其中查设备列表约 0.19 秒、读屏幕尺寸约 0.28 秒、CoreDevice 连接与取能力，再加 0.5 秒等待；点按本身 80 ms。agent 的「截图 → 操作 → 再截图」循环每一步都付一遍。
- **`run` 只救得了事先知道的几步。** 它在一个连接上执行整份脚本（[0003](0003-run-script.md)），但下一步取决于这一步结果的时候只能拆成单条命令，而这正是 agent 最常见的用法。

## 前期调研

- **现状代码**
  - `Sources/DeviceUseCommand/InputStep.swift:106` `performInput(_:to:clock:startSession:)`：每条输入命令建一个 `InputSession(device:configuration:)`，执行 `report(on:)`，按需截图，经 `OutputStreams` 写结果；失败时写失败信封并抛 `ExitCode.failure`。`startSession` 与 `streams` 已可注入。
  - `Sources/DeviceUseCommand/Commands/RunCommand.swift`：`execute(scriptText:startSession:clock:streams:)` 同样收下会话工厂与输出流；`run` 每完成一步就经 `OutputStreams` 写一行进度。
  - `Sources/DeviceUseCommand/DeviceUseCommandLine.swift:52` `main()`：先查第一个词是不是子命令，再交给 ArgumentParser 的 `main(_:)`。
  - 相对路径与标准输入都按进程自己的：`ScreenshotDestination.swift:13,59`、`ScriptRunner.swift:143`、`RunCommand.swift:64`、`ApplicationCommands.swift:23,30` 用 `URL(filePath:)`；`Options.swift:364` `readStandardInput()` 读 `FileHandle.standardInput`。各命令的 `validate()` 在解析时就检查路径（“连接之前报出”）。
  - `Sources/DeviceUse/InputSession.swift:979,1006` 两个 `perform`：发送途中出错（包括 `clock.sleep` 因取消抛出的 `CancellationError`）就抬起已按下的键、结束已按下的触摸，再 barrier。所以取消一个请求所在的 `Task` 不会把手指留在屏幕上。
  - `Sources/DeviceUse/Transport/CoreDeviceInputTransport.swift`：`init` 里 `RemoteDevice.connect()`，三种能力按需取一次、缓存到传输层销毁；`CapabilityLookupSettling.settleDuration` 是每次取到后的 0.5 秒。
  - `Sources/DeviceUseCommand/Commands/ScreenshotCommand.swift` 的 `--json` `orientation` 与单条坐标命令的 `auto` 方向，都用会话建立时读到的 `screenOrientationAtStart`；`run` 经 `InputStepContext.readsScreenOrientationFreshly` 让每步重读（约 0.3 秒）。
  - `Tests/DeviceUseCommandTests/AgentPluginTests.swift` `skillErrorTableListsEveryErrorCode` 从 `Sources/DeviceUse/DeviceUseError.swift` 读全部错误码，要求 skill 的错误表逐个列出；`skillAndReadmeListEverySubcommand` 要求列全子命令。
- **前人怎么做的：sim-use**（上游 `lycorp-jp/sim-use`，0.16.1，`docs/ai/001-daemon-and-hid-lifecycle/`）：第一条命令拉起每台模拟器一个常驻进程（`Process` 执行自身的 `daemon start`，stdin 接 `/dev/null`），`/tmp/sim-use-<uid>/<udid>.sock`（不用 `$TMPDIR`：路径会超过 Unix socket 的 104 字节上限；目录拒收符号链接与别人的属主、收回 0700），一行 JSON 请求一行 JSON 响应，请求串行，空闲 600 秒退出，`_ping` 比对版本不一致就重启，`SIM_USE_NO_DAEMON=1` 退回本进程；请求写出后连接断开报 `ambiguousExecution`、绝不重发；发送限时 30 秒。它也遇到过 `dtuhidd` 丢掉短命客户端的事件，同样靠常驻连接解决。真机支持是它尚未实现的 issue #120，卡在设备断开怎么察觉、会话怎么收尾。
- **系统能力**：`NWEndpoint.unix(path:)`（Network.framework，macOS 10.14 起）可作 `NWListener` / `NWConnection` 的端点；`<sys/spawn.h>` 有 `POSIX_SPAWN_SETSID`，`posix_spawn` 可让子进程脱离终端的会话。
- **耗时**（2026-12-17，公司 Mac Studio，iPhone 11 iOS 27.2.1 有线）：`devicectl list devices` 0.18–0.19 秒，`device info displays` 0.26–0.31 秒，`device info processes` 0.43 秒；0.10.1 单条 `tap` 约 1.34 秒。
- **小实验：同一条连接闲置后还能送达吗** —— 做法：`device-use run` 一个进程里 `tap 413 1487`（主屏幕“搜索”）→ `button home` → `wait 300` → 同样的 `tap` → `button home` → `wait 600` → 同样的 `tap` → `button home`。结论：闲置 5 分钟、15 分钟后都点开了搜索，968.6 秒、退出码 0。证据：三张逐步截图都是搜索界面；未建分支（只用现有命令，脚本与截图在 `/tmp/spikes/device-use-daemon-connection/`）。
- **小实验：常驻连接下 `dtuhidd` 开几个会话** —— 做法：同一时段用 `pymobiledevice3 syslog collect` 导出设备日志，数 `dtuhidd` 的 “Began session”。结论：16 分钟里只有两个（触摸、按键各一），都在进程退出时才 “Ended session”；泄漏不随命令数增长。这次触控屏 229 ms 后被接管（`dtuhidd` 当时已有约 210 次会话），0.5 秒等待盖住了它。
- **小实验：持有连接时 `dtuhidd` 退出会怎样** —— 做法：`tap` → `button home` → `wait 40`，第 15 秒用 `devicectl device process signal --signal SIGTERM` 结束 `dtuhidd`，再 `tap` → `button home`。结论：第二次 `tap` 报成功、退出码 0，截图仍是主屏幕，触摸被静默丢弃，设备也没有重新拉起 `dtuhidd`。Mac 侧客户端日志在同一时刻有 `com.apple.xpc.remote` 的 “Connection Disconnected … Socket is not connected” 与 “delivering XPC_ERROR_CONNECTION_INVALID”，`HIDDigitizer.send` 却不抛错。所以常驻进程必须自己察觉服务连接失效。
- **小实验：持有连接时拔插数据线** —— 做法：`device-use run` 里点“搜索” → `button home` → `wait 300`，其间用户拔下测试机的数据线约 13 秒再插回，再点“搜索” → `button home`。结论：拔线期间 Mac 的 `remotepairingd` 记下 “Migrating primary connection … due to failure of previous primary”，隧道迁到网络上；设备上两个 `dtuhidd` 会话没有中断，插回后同一条连接照常点开了搜索。所以拔插数据线不用重连（Mac 与设备在同一网络时）。证据：设备日志 `locationd` 的 “adapter details” 在 15:11:24–15:11:37 为 `none`、其余为 `usb charger`；逐步截图第二张是搜索界面。
- **逆向：CoreDevice 有没有记下连接失效** —— 做法：读 `/Volumes/RE/CoreDevice/689.2/CoreDevice/SwiftInterfaces/CoreDevice.swiftinterface`（swift-section 0.28.0 导出，Mach-O UUID `4B7CF0B7-61D7-37B2-9A3A-1FA4170D095B`，与本机装的 CoreDevice 一致），再用 `swift-section interface` 导出 CoreDevice 实际链接的 `/Library/Apple/System/Library/PrivateFrameworks/Mercury.framework`（`ProjectName` `SwiftXPC_host`）。结论：`HIDXPCService`（`IndigoHIDDigitizer`、`IndigoHIDButton` 的父类）只有 `_connection: any Mercury.XPCPeerConnection` 与 `_featureIdentifier` 两个字段，扩展里只有协议一致性；`Mercury.RemoteXPCPeerConnection` 只把失效错误交给 `setEventHandler(_:)` 设的回调，没有状态属性。调用方读不到失效，只能自己核对 `dtuhidd`。
- **实现中实测：CoreDevice 在一个进程里只建一次能力实现**（第 6 步真机验收）—— 常驻进程察觉 `dtuhidd` 变了、在同一进程里新建 `InputSession` 之后，Mac 侧日志是 “Returning cached implementation (CoreDevice.IndigoHIDDigitizer)”，设备上没有新的 `dtuhidd` 会话，点按照样被丢。`RemoteDevice` 把每个能力的实现缓存到进程结束，所以失效的连接在进程内换不掉，只能换进程。
- **推测（未验证）**：隧道多久关、关了以后持有的能力会不会同样静默失效没有测出来；Mac 与设备不在同一网络时拔线、设备锁屏、与 Xcode Device Hub 同时使用都没有测。

## 提议方案

**谁走常驻进程。** 发输入或读屏幕的子命令（遵循 `InputStep` 的 22 个）和 `run` 走常驻进程；`devices`、`daemon`、`--help`、`--version` 照旧在本进程执行。环境变量 `DEVICE_USE_NO_DAEMON=1` 让所有命令都在本进程执行，常驻进程自己执行请求时也是这条路。

**客户端先在本地解析。** 命令行进程照旧解析参数、跑 `validate()`，用法错误照旧在本地报出、退出码 64，不碰常驻进程。解析通过后，它记下完整参数、工作目录，命令要读标准输入（`type --stdin`、`paste --stdin`、`run` 不给文件或给 `-`）时把标准输入读完一起带上，再交给常驻进程。

**整条命令在常驻进程里执行。** 常驻进程用同一个 `DeviceUseCommandLine` 再解析一遍参数（工作目录与标准输入换成请求带来的），在缓存的会话上执行 `performInput` 或 `RunCommand.execute`，把标准输出、标准错误逐行传回，最后传回退出码。客户端原样写到自己的标准输出、标准错误，以那个退出码退出。`run` 的逐步进度因此照旧一步一行地出现。

**一个用户一个常驻进程，按可执行文件区分。** 常驻进程的身份是版本号、可执行文件路径与其修改时间的散列：换了一个二进制（agent 自己编的、用户装的、重新编过的）就是另一个常驻进程，各管各的，不互相顶掉；旧的那个空闲 10 分钟后自己退出。文件都在 `/tmp/device-use-<uid>/`：`<身份>.sock`、`.pid`、`.lock`、`.log`。

**每台设备一个会话。** 常驻进程里每台设备一个 actor，持有一个 `InputSession`（连接、三种能力、屏幕尺寸），同一台设备的请求排队按到达顺序执行，不同设备可以并行。带 `--device` 的请求按这个参数复用解析过的设备；不带的每次重新挑设备（“唯一一台连着的”会变）。界面方向每条命令都重读（`readsScreenOrientationFreshly`），截图的 `orientation` 也用重读的值。`--settle-duration` 不同的请求用各自的会话，但仍排同一个队、共用失效标记与 `dtuhidd` 的基准读数：同一进程里它们拿到的是 CoreDevice 缓存的同一条连接。排队时请求已被取消（客户端走了、常驻进程在停），轮到时不执行，回“拒收”，客户端在的话自己执行。

**连接失效就换进程。** CoreDevice 把能力实现缓存到进程结束（见前期调研），失效的连接在进程内换不掉，所以常驻进程不重建会话，而是退出、让下一条命令拉起新的：
- 命令因丢连接失败（`coreDeviceFailed`、`deviceNotConnected`、`inputUnavailable`）：照常把失败答给客户端，之后常驻进程退出；
- `dtuhidd` 退出这类静默失效，CoreDevice 不告诉调用方（见前期调研的逆向）：发输入的请求先核对 `dtuhidd` 的进程号（`devicectl device info processes`，约 0.43 秒，距上次核对不到 30 秒时跳过），与会话建立时记下的不同、或核对本身失败，就拒收这条请求（客户端写一行提示后自己执行），常驻进程退出；
- 设备标为失效后，排在后面的同一设备的请求也直接拒收，不再走旧连接；
- 拔插数据线不用处理：隧道迁到网络上，连接照常（见前期调研）。
退出时等别的设备上正在执行的命令做完（最多 10 分钟，`daemon stop` 或 SIGTERM 会提前取消），其余打开的连接照常作答，新请求一律拒收、客户端自己执行。主 socket 一开始就删掉，好让下一条命令拉起新进程；这期间旧进程在 `<摘要>.<进程号>.draining.sock` 上只应答 `status`（标出“正在退出”）与 `stop`。30 秒的核对间隔内 `dtuhidd` 重启察觉不到，那期间的触摸会丢，记作已知限制。

**绝不重复执行。** 常驻进程开始执行一条请求之前先回 `accepted`。客户端在收到它之前失败（连不上、拉不起、写一半断开、常驻进程正在退出而关掉连接、拒收），就退回本进程执行这条命令，并往标准错误写一行 `device-use: the background process is unavailable (<原因>); running this command on its own.`；收到之后常驻进程断开，就报新错误码 `resultUnknown`（退出码 1），说明输入可能已经发出、先截图再决定，绝不自动重发。正在执行的命令被 `daemon stop` 或 SIGTERM 取消时同样报 `resultUnknown`。客户端断开（被杀、Ctrl-C）时，常驻进程取消这条请求的 `Task`，`InputSession` 的失败收尾抬起已按下的手指与按键；已取消的任务再开始一个手势、按键或硬件按钮时，库直接抛 `CancellationError`、什么都不发。

**自动拉起与退出。** 找不到能用的常驻进程时，客户端在 `.lock` 上加 `flock`，再次确认，仍没有就用 `posix_spawn`（`POSIX_SPAWN_SETSID`，标准输入接 `/dev/null`，输出追加到 `.log`）执行自己的 `daemon serve`，最多等 5 秒 socket 出现。拉起的进程工作目录是 `/`（路径都随请求带来），不占住客户端所在的卷。常驻进程在最后一条请求结束 10 分钟后退出，执行中的请求不计入空闲；收到 SIGTERM 或 `daemon stop` 时取消正在执行的请求、等收尾后退出。连接上的写有 10 秒发送超时，挂起的客户端（Ctrl-Z）卡不住常驻进程；描述符只在连接关闭、读源结束两件事都发生后才关，写不会落到复用了这个号的文件或连接上。残留的 socket、pid 文件在拉起前清掉；退出时只删 pid 文件仍指向自己的那些。

**两个管理命令。** `device-use daemon status` 列出本用户正在运行的常驻进程：进程号、版本、可执行文件、运行多久、空闲多久、各设备的会话；`--json` 给结构化结果。`device-use daemon stop` 停掉这个可执行文件的常驻进程，`--all` 停掉全部；停止请求发出 5 秒后进程仍在（命令不响应取消，例如 `devicectl` 安装）就强行结束（SIGKILL），输出里注明。问状态最多等 2 秒，不应答的（被 SIGSTOP、卡死）不列出。`daemon serve` 是隐藏的子命令，只供拉起用。

**文档。** skill 加「常驻进程」一节（自动的、不用管；`DEVICE_USE_NO_DAEMON`；`daemon status|stop`；`resultUnknown` 该怎么办；重启 `dtuhidd` 或设备后先 `daemon stop`），更新耗时说明与错误表；版本升到 0.11.0，skill 的最低版本随之提高。

### 非目标

- **不给库加常驻进程**：库的调用方本来就能复用一个 `InputSession`，常驻进程是命令行一次一个进程才有的问题。
- **不自动结束 `dtuhidd`、不加清零命令**：它也会结束 Xcode Device Hub 的会话；有了常驻进程泄漏增长很慢，清零仍按 skill 的步骤手动做。
- **不用 launchd agent、不用 XPC 服务**：前者要安装与卸载，后者要 bundle；自动拉起的子进程不需要任何安装。
- **不预热 Vision**：常驻进程里识别模型可能因此保持加载，算附带收益，不为它设计；冷启动是系统级的，另议。
- **不支持经 Wi‑Fi 连接的设备、不支持模拟器**：与现状一致，没测过。

## 改动地图

| 文件 / 类型 | 动作 | 改什么 | 为什么 | 步骤 |
|---|---|---|---|---|
| `Sources/DeviceUseCommand/Daemon/DaemonFiles.swift` · `DaemonFiles`、`DaemonIdentity` | 新增 | `/tmp/device-use-<uid>/` 目录的创建与校验（拒收符号链接与别人的属主、0700）；身份散列；socket、pid、lock、log 路径 | 路径短于 104 字节；多个二进制互不干扰 | 2 |
| `Sources/DeviceUseCommand/Daemon/DaemonProtocol.swift` · `DaemonRequest`、`DaemonEvent` | 新增 | 一行一个 JSON 的请求与事件：执行命令、问状态、停止；接手（`accepted`）、输出行、结束、拒收、状态 | 客户端与常驻进程之间的线路格式；`accepted` 区分“没执行”与“结果未知” | 2 |
| `Sources/DeviceUseCommand/Daemon/DaemonSocket.swift` · `DaemonChannel`、`DaemonListener` | 新增 | POSIX Unix socket：监听与接受连接，按行读（`DispatchSource`，可取消的 `nextLine()`、`waitUntilClosed()`），整行写（`SO_NOSIGPIPE`、10 秒发送超时，失败一次后不再写）；描述符在关闭与读源结束之后才关；关闭时只删仍属于自己的 socket 文件 | 常驻进程与客户端共用的收发 | 2 |
| `Sources/DeviceUseCommand/Daemon/DaemonServer.swift` · `DaemonServer`、`DaemonRunHandling`、`DaemonRunResult`、`DaemonTimeSource`、`DaemonConnection` | 新增 | 每个连接读一个请求、分派、逐个写回事件；请求与“对端断开”谁先结束就取消另一个；`status`、`stop`；进程号文件；空闲计时（打开的连接算活动，时间源可注入）与退出、SIGTERM（步骤 5）；命令要求重启时答完即退出、等别的设备上的命令做完（步骤 6）；执行前回 `accepted`；客户端一侧的单次连接 | 常驻进程本体 | 2、5、6 |
| `Sources/DeviceUseCommand/Logging.swift`、`Package.swift` | 新增、修改 | 命令行目标依赖 FrameworkToolbox 的 `FoundationToolbox`，日志与库同一个子系统 | 常驻进程要打日志 | 2 |
| `Sources/DeviceUseCommand/CommandEnvironment.swift` · `CommandEnvironment`、`CommandFailureRecorder` | 新增 | `@TaskLocal` 的工作目录、标准输入与失败记录；`resolvedURL(forPath:)`、`standardInputText()`、`recordFailure(_:)` | 常驻进程不能为每个请求 `chdir`，路径与标准输入都要按请求解析；命令自己写出失败后，会话池仍要知道错误码 | 3 |
| `Sources/DeviceUseCommand/ScreenshotDestination.swift`、`Script/ScriptRunner.swift`、`Commands/RunCommand.swift`、`Commands/ApplicationCommands.swift`、`Options.swift` | 修改 | 路径经 `CommandEnvironment.resolvedURL(forPath:)`，标准输入经 `CommandEnvironment.standardInputText()` | 同上；本进程执行时结果不变 | 3 |
| `Sources/DeviceUseCommand/Daemon/DaemonRequestRunner.swift` · `DaemonRequestRunner` | 新增 | 在请求的环境里解析参数，取设备会话，执行 `performInput` / `RunCommand.execute`，经转发的 `OutputStreams` 写回，换算退出码 | 整条命令在常驻进程里执行 | 3 |
| `Sources/DeviceUseCommand/Daemon/DeviceSessionPool.swift` · `DeviceSessionPool`、`DeviceSessionSlot`、`PooledCommandOutcome`、`InputServiceCheck` | 新增 | 每台设备一个 actor：按会话设置缓存 `InputSession`、所有请求排一个队；轮到时已取消的不执行；丢连接或 `dtuhidd` 变了就把设备标成失效、要求进程重启 | 共用连接的核心；同设备串行 | 3、6 |
| `Sources/DeviceUseCommand/InputStep.swift` · `performInput`、`Commands/RunCommand.swift` · `execute` | 修改 | 失败时经 `CommandEnvironment.recordFailure(_:)` 记下错误（`run` 记步骤底层的错误）；会话照旧经 `startSession` 取 | 会话池据此判断连接是否丢了 | 3 |
| `Sources/DeviceUseCommand/Commands/ScreenshotCommand.swift` | 修改 | `readsScreenOrientationFreshly` 为真时 `--json` 的 `orientation` 重读 | 同上 | 3 |
| `Sources/DeviceUseCommand/Daemon/DaemonClient.swift` · `DaemonClient`、`FileLock` | 新增 | 找常驻进程、`flock`、`posix_spawn` 拉起（新会话、工作目录 `/`、信号恢复默认、只留 0/1/2 三个描述符）、等 socket、发请求、转写事件、`accepted` 之后断开才报 `resultUnknown` | 命令行这一端 | 4 |
| `Sources/DeviceUseCommand/CommandRouting.swift` · `CommandRouting`、`DeviceUseCommandLine.runInDaemon`、`runInProcess` | 新增 | 哪些命令走常驻进程、`DEVICE_USE_NO_DAEMON`、要不要先读标准输入、退回本进程时的提示行 | 入口分流 | 4 |
| `Sources/DeviceUseCommand/DeviceUseCommandLine.swift` · `DeviceUseCommandLine` | 修改 | `main()` 解析后分流：走常驻进程或本进程；子命令加 `DaemonCommand`；说明里的“每条命令自己连接”改写；版本 0.11.0 | 入口 | 4、7、8 |
| `Sources/DeviceUseCommand/Commands/DaemonCommand.swift` · `DaemonCommand`、`DaemonStatusCommand`、`DaemonStopCommand`、`DaemonServeCommand` | 新增 | 隐藏的 `daemon serve`（步骤 4），`--idle-timeout`（步骤 5）；`daemon status [--json]`、`daemon stop [--all] [--json]`（步骤 7，`daemon` 组从此在帮助里显示） | 管理与拉起 | 4、5、7 |
| `Sources/DeviceUseCommand/Daemon/DaemonManagement.swift` · `DaemonManagement` | 新增 | 列出文件夹里的套接字、逐个问状态（2 秒内不应答的跳过）；`stop` 先发停止请求，按进程号等它退出，5 秒后仍在就 SIGKILL；状态行的人话格式 | `daemon status` / `stop` 的实现，可在临时文件夹里测 | 7 |
| `Sources/DeviceUseCommand/CommandOutput.swift` | 修改 | JSON 输出的日期用 ISO 8601；被取消的命令报 `resultUnknown` | `daemon status --json` 是第一个带日期的输出，默认编码是 2001 年起算的秒数；只有常驻进程会取消命令，取消时输入可能已发出一部分 | 7 |
| `Sources/DeviceUse/Transport/CapabilityLookupSettling.swift` · `waitAfterLookup`；`CoreDeviceInputTransport.swift` · `lookUpImplementation` | 修改 | 取能力后的 0.5 秒等待结束时查取消；取能力因取消失败不报成 `inputUnavailable` | 等待期间被取消的请求否则照样发出第一个事件 | 审查 |
| `Sources/DeviceUse/InputSession.swift` · 触摸、按键、硬件按钮的发送入口 | 修改 | 已取消的任务开始发送前就抛 `CancellationError` | 否则先落下第一个事件、收尾再抬起，等于真按了一下（排队中、脚本两步之间、粘贴的子步骤之间被取消时） | 审查 |
| `Tests/DeviceUseCommandTests/AgentPluginTests.swift` | 修改 | “skill 与 README 列全子命令”只要求帮助里显示的子命令 | 隐藏的 `daemon serve` 不该写进文档 | 4 |
| `Sources/DeviceUse/DeviceUseError.swift` · `DeviceUseError.Code.resultUnknown` | 修改 | 新增错误码 | 请求写出后常驻进程断开；错误表测试从这里读码 | 4 |
| `Sources/DeviceUse/Devicectl/DevicectlClient.swift` · `processIdentifier(ofExecutableNamed:ofDevice:)` | 新增 | 读 `device info processes` 里 `dtuhidd` 的进程号 | CoreDevice 不报告连接失效 | 6 |
| `Tests/DeviceUseCommandTests/Daemon*Tests.swift` | 新增 | `/tmp` 下临时目录里的真 socket：协议、执行、输出转写、退出码、路径与标准输入、排队、失效重建、断开取消、空闲退出、`resultUnknown`、退回本进程、身份；替身 `TemporaryDaemonFolder`、`ScriptedRunHandler`、`RunningDaemonServer` 也在这里 | 不连设备地覆盖常驻进程；`TestingSupport` 不能依赖可执行目标 | 2–7 |
| `AgentPlugins/device-use/skills/device-use-cli/SKILL.md`、`references/troubleshooting.md`、两份 `plugin.json` | 修改 | 常驻进程一节、耗时、错误表 `resultUnknown`、最低版本 0.11.0；排障加“常驻进程”几条 | skill 与命令行同批 | 8 |
| `Documentations/Guides/CommandLineUsage.md`、`Documentations/Internal/CoreDeviceBinding.md`、`Documentations/Glossary.md`、`README.md`、`Documentations/README.md` | 修改 | 使用、实现取舍、术语“常驻进程”、耗时 | 文档与代码同批 | 8 |

## 架构图

改了什么（模块与依赖）：

```text
DeviceUseCommand (executable)
├── DeviceUseCommandLine.main()        ~ parse locally, then route
│   ├── in-process path                  (devices, daemon, help, DEVICE_USE_NO_DAEMON, fallback)
│   └── + DaemonClient                   find / flock / posix_spawn / request / relay events
├── + Daemon/
│   ├── + DaemonFiles, DaemonIdentity    /tmp/device-use-<uid>/<identity>.{sock,pid,lock,log}
│   ├── + DaemonProtocol                 DaemonRequest, DaemonEvent (one JSON object per line)
│   ├── + DaemonSocket, DaemonServer     POSIX Unix socket, accepted event, idle timer, draining socket, SIGTERM
│   ├── + DaemonRequestRunner            parse in request environment, run step, relay streams
│   ├── + DeviceSessionPool              actor per device: cached InputSessions, one queue, stale -> process exits
│   └── + DaemonManagement               status / stop of every background process of this user
├── + CommandEnvironment                 @TaskLocal workingDirectory, standardInput
├── + Commands/DaemonCommand             daemon status | stop | serve (hidden)
└── InputStep.performInput, RunCommand   unchanged shape; session comes from the pool in the daemon

DeviceUse (library)
├── DeviceUseError.Code                  + resultUnknown
├── Devicectl/DevicectlClient            + processIdentifier(ofExecutableNamed:ofDevice:)   reads dtuhidd's pid
├── InputSession                         ~ sends nothing from a cancelled task
└── Transport/CapabilityLookupSettling   ~ waitAfterLookup: checks cancelling after the 0.5 s wait
```

一条命令的路径（之前与之后）：

```text
before:  device-use tap 509 818
           -> InputSession(device:)        devicectl list (0.19 s) + displays (0.28 s) + connect
           -> touch capability lookup      new dtuhidd session, leaks one connection, waits 0.5 s
           -> tap, barrier, settle, exit   dtuhidd session ends

after:   device-use tap 509 818            (client)
           -> parse + validate locally     usage errors exit 64 here
           -> DaemonClient.connect         /tmp/device-use-<uid>/<identity>.sock (spawn if missing)
           -> DaemonRequest.run(arguments, workingDirectory, standardInput)
                                           (daemon)
           -> DaemonRequestRunner          parse again in the request's environment
           -> DeviceSessionPool[device]    cached InputSession; dtuhidd pid check before input (every 30 s)
                                           stale: rejected (client runs it itself), then the daemon exits
           -> performInput                 orientation read fresh (0.28 s), tap, barrier, settle
           <- DaemonEvent.accepted, DaemonEvent.output(line) ... DaemonEvent.finished(exitCode)
           -> client writes lines, exits with exitCode
```

## 界面原型图

无：命令行工具，没有界面；用户看到的只有输出文字，见详细设计。

## 详细设计

线路格式（每行一个 JSON 对象，UTF-8，`\n` 结尾）：

```swift
/// What a client asks of the background process.
enum DaemonRequest: Codable, Sendable, Equatable {
    case run(DaemonRunRequest)
    /// Answers with `DaemonEvent.status`.
    case status
    /// Cancels what is running and exits.
    case stop
}

/// One command line to run as if it were typed in `workingDirectory`.
struct DaemonRunRequest: Codable, Sendable, Equatable {
    var arguments: [String]
    var workingDirectory: String
    /// The client's standard input, read in full, for a command that reads it.
    var standardInput: Data?
    /// The `DaemonIdentity.digest` of the client's executable; another one is rejected.
    var clientDigest: String
}

/// What the background process sends back, in order; `finished` or `rejected` is always last.
enum DaemonEvent: Codable, Sendable, Equatable {
    /// The command starts running: from now on its input may reach the device. A connection that ends
    /// before it leaves the command to the client; one that ends after it is `resultUnknown`.
    case accepted
    case output(stream: DaemonOutputStream, line: String)
    case finished(exitCode: Int32)
    case rejected(reason: String)
    case status(DaemonStatus)
}

enum DaemonOutputStream: String, Codable, Sendable {
    case standardOutput
    case standardError
}

/// Fields added later decode with a default when missing, so other versions' processes are still listed.
struct DaemonStatus: Codable, Sendable, Equatable {
    var processIdentifier: Int32
    /// Exiting: only finishes the commands it runs, answering at its draining socket.
    var stopping: Bool
    var version: String
    var executablePath: String
    var startDate: Date
    var lastRequestEndDate: Date?
    var runningRequestCount: Int
    var devices: [String]
}

/// Runs the command lines the background process receives; step 3 implements it on the session pool.
protocol DaemonRunHandling: Sendable {
    /// Returns how the command ended; see `DaemonRunResult` below.
    func run(_ request: DaemonRunRequest, emit: @escaping @Sendable (DaemonEvent) -> Void) async -> DaemonRunResult
    func deviceNames() async -> [String]
}
```

身份与路径：

```swift
struct DaemonIdentity: Hashable, Sendable {
    /// The first 16 hexadecimal digits of the SHA-256 of "<version>|<executable path>|<modification time>".
    var digest: String { get }
    /// The running executable, its symbolic links resolved.
    static func current(version: String) throws -> DaemonIdentity
}

struct DaemonFiles: Sendable {
    /// `/tmp/device-use-<uid>`, created 0700; refuses a symbolic link or another owner.
    static func preparedFolder(atPath path: String = defaultFolderPath, owner: uid_t = getuid()) throws -> URL
    init(folder: URL, identity: DaemonIdentity)
    var socketURL: URL { get }   // <digest>.sock
    var processIdentifierURL: URL { get }   // <digest>.pid
    var lockURL: URL { get }   // <digest>.lock
    var logURL: URL { get }   // <digest>.log
    /// A process finishing its commands before it exits answers status and stop here.
    func drainingSocketURL(processIdentifier: Int32) -> URL   // <digest>.<pid>.draining.sock
}
```

请求的环境：

```swift
enum CommandEnvironment {
    /// The directory relative paths are resolved against; the process's own outside the background process.
    @TaskLocal static var workingDirectory: URL? = nil
    /// The standard input a request brought along; `nil` reads the process's own.
    @TaskLocal static var standardInput: Data? = nil

    static func resolvedURL(forPath path: String) -> URL
    static func standardInputText() throws -> String
}
```

会话池与重启：

```swift
/// What became of a command line the background process was asked to run.
enum DaemonRunResult: Equatable, Sendable {
    case finished(exitCode: Int32)
    /// Answered, then the process exits: a device connection can no longer be trusted.
    case finishedNeedingRestart(exitCode: Int32)
    /// Not run (the client runs it itself), then the process exits: a device connection went stale.
    case declinedNeedingRestart(reason: String)
    /// Not run (the client runs it itself), because the process is stopping.
    case declined(reason: String)
}

enum PooledCommandOutcome<Result: Sendable>: Sendable {
    case ran(Result, connectionLost: Bool)
    case connectionStale(reason: String)
    /// The request was cancelled while it waited for the device.
    case cancelledBeforeRunning
}

actor DeviceSessionPool {
    typealias DeviceResolution = @Sendable (_ deviceArgument: String?) async throws -> DeviceDescription
    typealias SessionStart = @Sendable (_ device: DeviceDescription, _ configuration: InputSession.Configuration) async throws -> InputSession

    /// coreDeviceFailed, deviceNotConnected, inputUnavailable: the device is marked stale after them.
    static let connectionLossCodes: Set<DeviceUseError.Code>

    init(resolveDevice: @escaping DeviceResolution, startSession: @escaping SessionStart, inputServiceCheck: InputServiceCheck? = nil)
    static func live() -> DeviceSessionPool

    /// Waits for the requests before it on that device, whatever their session configuration; returns
    /// `cancelledBeforeRunning` when cancelled meanwhile; for a command that sends input, checks the
    /// connection first and returns `connectionStale` without running `body` when it went stale. `body`
    /// gets the session through a closure the command calls when it starts, so a failure to find the
    /// device or to connect is reported like any other.
    nonisolated func withSession<Result: Sendable>(
        device deviceArgument: String?,
        configuration: InputSession.Configuration,
        sendsInput: Bool,
        failureRecorder: CommandFailureRecorder,
        _ body: (_ startSession: @escaping @Sendable () async throws -> InputSession) async throws -> Result
    ) async throws -> PooledCommandOutcome<Result>

    func deviceNames() async -> [String]
}

/// CoreDevice does not report a dead connection, so the pool compares dtuhidd's process identifier with
/// the one read when the session started, at most every `recheckInterval`; a different one, or a reading
/// that fails, marks the device stale.
struct InputServiceCheck: Sendable {
    var processIdentifier: @Sendable (_ coreDeviceIdentifier: String) async throws -> Int32?
    var recheckInterval: Duration = .seconds(30)
}
```

客户端的判断顺序：

1. `DEVICE_USE_NO_DAEMON=1`，或命令不在“走常驻进程”的那几类里 → 本进程执行。
2. 连 `<digest>.sock`：连上就发请求。
3. 连不上：`flock(<digest>.lock)`，再连一次；仍连不上就清掉残留文件、`posix_spawn` 自己的 `daemon serve`（socket 路径由身份推出），每 50 ms 试连一次，最多 5 秒；解锁。
4. 第 2、3 步失败，或请求没写完就断开 → 标准错误写一行提示，本进程执行。
5. 请求写完后读事件：`accepted` 记下常驻进程已接手；`output` 原样写到对应的流；`finished` 以它的退出码退出；`rejected`（身份不符、正在退出、连接失效）→ 本进程执行；连接在 `accepted` 之前断开或回了读不懂的内容 → 本进程执行；在 `accepted` 之后、`finished` 之前断开 → `resultUnknown`。

新错误码的说明文字：`The background process stopped while running the command, so the input may or may not have been sent. Take a screenshot before sending it again; device-use daemon status shows whether it is running.`

输出示例：

```text
$ device-use daemon status
pid 48211, device-use 0.11.0 at /Users/JH/.local/bin/device-use, running 23 minutes, idle 2 minutes; sessions: JH's Test iPhone
$ device-use daemon stop
Stopped the background process 48211.
$ device-use daemon stop     # a command that ignored cancelling for 5 seconds
Killed the background process 48211: it had not ended 5 seconds after it was asked to stop.
```

## 影响

### 源码兼容性（source compatibility）

纯新增：库只多一个错误码 `DeviceUseError.Code.resultUnknown`（`Code` 的文档写明会新增种类）。命令行的子命令、选项、输出与退出码不变；新增 `daemon` 子命令、错误码 `resultUnknown`，常驻进程拉不起时标准错误多一行提示。

### 下游影响

- 本仓库：`DeviceUseCommand` 的入口与路径、标准输入的读法；测试多出一组用真 socket 的套件。
- 使用 agent 插件的项目（如 FormMaster 的验收会话）：命令变快，`dtuhidd` 不再随命令数恶化；要知道 `resultUnknown` 与 `daemon stop`，由 skill 0.11.0 告诉它们。

### 文档与示例

release note 一句：device-use now keeps one connection per device in a background process, so commands are faster and the device's input service no longer degrades after hundreds of commands; set `DEVICE_USE_NO_DAEMON=1` to opt out.

## 落地步骤

1. **小实验与逆向：拔插数据线、连接失效信号、取消时的收尾**（已完成） —— 前期调研、详细设计里的 `InputServiceCheck`
   - 依赖：无
   - 行为：无代码；结论写进前期调研
   - 验收：用户拔插一次测试机的数据线，`run` 脚本在拔线前后各点一次“搜索” → 记下拔线后 `send` 是抛错、静默丢还是恢复，`RemoteDevice` 是否换了实例；逆向 `HIDXPCService` / `Mercury.XPCPeerConnection` 找失效状态 → 找到就写出接口与验证命令，找不到写明查过哪里
   - 证据：`device-use run unplug.script` 退出码 0，拔线 13 秒后第二张截图是搜索界面，设备日志里 `dtuhidd` 两个会话 15:09:57 / 15:10:01 开始、15:15:23 进程退出时才结束；`HIDXPCService` 只有 `_connection`、`_featureIdentifier`（dump UUID 与本机一致），`RemoteXPCPeerConnection` 只有 `setEventHandler(_:)`；取消时的收尾见 `InputSession.swift:979,1006`
2. **协议、文件与服务端骨架**（已完成） —— `DaemonFiles`、`DaemonIdentity`、`DaemonProtocol`、`DaemonSocket`、`DaemonServer`（status、stop）、测试替身
   - 依赖：无
   - 行为：`theDaemonFolderIsCreatedForItsOwnerOnly`；`theDaemonFolderRefusesASymbolicLinkAndAnotherOwner`；`theIdentityChangesWithTheExecutableOrItsVersion`；`filesAreNamedAfterTheDigest`；`aRequestAndItsEventsRoundTripAsOneJSONObjectPerLine`；`aRunStreamsItsOutputAndEndsWithTheExitCode`；`aRequestFromAnotherExecutableIsRejected`；`statusAnswersWithTheProcessAndItsSessions`；`stopEndsTheServerAndRemovesItsOwnFiles`；`aClientThatGoesAwayCancelsItsRequest`；`stoppingCancelsARunningCommand`
   - 验收：`swift test --filter Daemon` 在临时目录里起真 socket → 全部通过
   - 证据：`queued-build swift test --scratch-path … --filter Daemon` 退出码 0：`Test run with 11 tests in 3 suites passed after 0.024 seconds.`
3. **在常驻进程里执行整条命令**（已完成） —— `CommandEnvironment` 与各路径、标准输入调用点、`DaemonRequestRunner`、`DeviceSessionPool`（缓存与排队）、`performInput` 与 `ScreenshotCommand` 的方向
   - 依赖：步骤 2
   - 行为：`relativePathsResolveAgainstTheRequestsWorkingDirectory`；`standardInputComesFromTheRequest`；`outputLinesArriveInOrderAndTheExitCodeLast`；`runReportsEachStepAsItFinishes`；`twoRequestsForOneDeviceRunOneAfterTheOther`；`requestsForTwoDevicesRunTogether`；`aCachedSessionReadsTheOrientationFresh`；`anOrdinaryFailureKeepsTheSession`（丢连接的情形第 6 步改为重启进程，见 `aLostConnectionAsksForARestartAfterAnswering`）
   - 验收：同上，测试用 `InputSession.recording` 与记录的 devicectl → 全部通过，本进程执行的既有测试不变
   - 证据：`queued-build swift test --scratch-path …` 退出码 0：`Test run with 231 tests in 20 suites passed`、`172 tests in 20 suites passed`（含新增的 8 个与第 2 步的 11 个）
4. **客户端：拉起、转发、退回本进程、结果未知**（已完成） —— `DaemonClient`、`CommandRouting`、`DeviceUseCommandLine.main()` 分流、`resultUnknown`、隐藏的 `daemon serve`
   - 依赖：步骤 3
   - 行为：`usageErrorsStayLocalWithExitStatus64`；`theFirstCommandStartsTheDaemonAndTheSecondReusesIt`；`twoClientsStartingAtOnceStartOneDaemon`；`anUnreachableDaemonIsReportedUnavailable`；`aConnectionLostAfterTheRequestReportsResultUnknownAndIsNotRetried`；`noDaemonEnvironmentVariableRunsInProcess`；`aDifferentExecutableGetsItsOwnDaemon`；`inputAndScreenCommandsUseTheDaemon`；`standardInputIsReadOnlyWhenTheCommandTakesIt`；`clientFailuresFollowJSON`
   - 验收：编出的 `device-use` 在没有设备时跑 `screenshot /tmp/x.png --device 不存在的名字` 两次 → 两次都 `deviceNotFound`、退出码 1，`/tmp/device-use-<uid>/` 里有一个常驻进程的 socket 与 pid 文件、pid 对应的进程在跑（`daemon status` 第 7 步才有）；`DEVICE_USE_NO_DAEMON=1` 时照样报错、常驻进程不变
   - 证据：两次退出码 1、`Error: No physical device matches "不存在的名字".`，耗时 0.29 秒（含拉起）与 0.22 秒；目录里一组 `.sock/.pid/.lock/.log`，`ps` 显示 `device-use daemon serve`；`DEVICE_USE_NO_DAEMON=1 … --json` 输出 `{"error":{"code":"deviceNotFound",…},"ok":false}`、退出码 1；全部测试 `241 tests in 22 suites passed`
5. **生命周期：空闲退出、SIGTERM、残留文件**（已完成） —— `DaemonServer` 的计时、`DaemonServeCommand` 的 `--idle-timeout` 与信号
   - 依赖：步骤 4
   - 行为：`theDaemonExitsAfterTheIdleTimeoutSinceTheLastRequest`；`aRunningRequestKeepsTheDaemonAlive`；`anOpenConnectionKeepsTheDaemonAlive`；`noIdleTimeoutKeepsTheDaemonRunning`；`staleSocketAndProcessFilesAreClearedBeforeStarting`；`anExitingDaemonLeavesItsSuccessorsFilesAlone`；SIGTERM 与 SIGINT 经 `DaemonServer.stop()` 有序退出（停止时取消正在执行的请求，见第 2 步的 `stoppingCancelsARunningCommand`）
   - 验收：`daemon serve --idle-timeout 2` 起一个常驻进程，3 秒后 `daemon status` → 没有常驻进程，目录里没有它的文件
   - 证据：0.5 秒时目录里有 `.pid`、`.sock`，3 秒时都没了、`pgrep` 找不到进程，`serve exit 0`；另拉起一个后 `kill -TERM` → 0.5 秒内退出，`.sock`、`.pid` 删除（`.lock`、`.log` 照设计保留）；全部测试 `246 tests in 23 suites passed`

6. **连接失效与客户端断开**（已完成） —— `InputServiceCheck`、`DevicectlClient.processIdentifier(ofExecutableNamed:ofDevice:)`、`DaemonRunResult` 与重启、客户端断开时取消
   - 依赖：步骤 1、3
   - 行为：`findsAProcessByItsExecutableName`；`aChangedInputServiceProcessDeclinesTheRequestBeforeAnyInput`；`theInputServiceIsRecheckedAtMostEveryThirtySeconds`；`aFailedInputServiceCheckDropsTheSession`；`requestsThatSendNoInputSkipTheCheck`；`aLostConnectionAsksForARestartAfterAnswering`；`aCommandThatLostTheConnectionIsAnsweredThenTheServerStops`；`aDeclinedCommandIsRejectedThenTheServerStops`；`aClientThatGoesAwayCancelsItsRequestAndLiftsTheFinger`
   - 验收：经用户同意，在真机上先 `device-use tap`（拉起常驻进程），用 `devicectl device process signal` 结束 `dtuhidd`，再 `device-use tap … --screenshot …` → 截图是搜索界面
   - 证据：常驻进程里按 Home 0.26 秒、点“搜索”截图是搜索界面；结束 `dtuhidd` 并等过 30 秒的核对间隔后，点按输出 `device-use: the background process is unavailable (The remote input service on JH's Test iPhone restarted (dtuhidd 782 → not running); …)` 后自己执行，截图是搜索界面，旧常驻进程已退出，下一条命令拉起新的；全部测试 `255 tests in 24 suites passed`

7. **`daemon status` 与 `daemon stop`**（已完成） —— `DaemonCommand` 及子命令、`DaemonManagement`
   - 依赖：步骤 5
   - 行为：`statusListsEveryRunningDaemonOfThisUser`；`statusJSONHasTheProcessVersionAndSessions`；`stopStopsThisExecutablesDaemon`；`stopAllStopsEveryDaemon`；`stopWithNothingRunningSaysSo`
   - 验收：起两个不同路径的二进制各执行一条命令 → `daemon status` 列出两个；`daemon stop --all` 后列出零个
   - 证据：两份复制到 `/tmp/claude/daemon-accept/{a,b}/` 的二进制各执行一次 `screenshot --device "No Such Device"`（拉起常驻进程、不碰真机）→ `daemon status` 列出 `…/a/device-use` 与 `…/b/device-use` 两行；`a` 的 `daemon stop` 只停了 `a` 的；`daemon stop --all` 退出码 0，之后 `No background process is running.`、`pgrep` 无进程；全部测试 `261 tests in 25 suites passed`

C1. **检查点：真机上几百条单独命令不再恶化**（已完成） —— 依赖：步骤 4、5、6、7
   - 验收：经用户同意，在主屏幕第二页空白处连续单独执行 300 次 `device-use tap 414 1200`，再点 Dock 上的 Safari → Safari 打开；同期设备日志里 `dtuhidd` 的新会话不超过 3 个；单条 `tap` 的耗时比 0.10.1 的 1.34 秒低（记录中位数）
   - 证据：release 版在 iPhone 11（iOS 27.2.1）上 300 条单独的 `tap` 退出码全为 0、标准错误为空，耗时中位数 0.543 秒（最小 0.49、最大 1.45，超过 1 秒的 4 次；前 50 次与后 50 次的中位数都是 0.523）；之后 `tap 318 1660` 截图是 Safari 打开 apple.com.cn；设备日志里同期 `dtuhidd`（pid 784 不变）的 “Began session” 共 2 条

8. **skill、文档与版本**（已完成） —— skill、troubleshooting、两份 `plugin.json`、使用指南、实现说明、术语表、README、索引；版本 0.11.0
   - 依赖：C1
   - 行为：`skillErrorTableListsEveryErrorCode`（含 `resultUnknown`）；`skillAndReadmeListEverySubcommand`（含 `daemon`）；`everyDocumentNamesTheSameMinimumCommandLineVersion`
   - 验收：`swift test` 全部通过；`claude-isolated plugin validate AgentPlugins/device-use` 与 `… .claude-plugin/marketplace.json --strict` → 都通过
   - 证据：版本断言先改成 0.11.0 看它失败（`Expectation failed: … == "0.11.0"`），升版后全部测试 `261 tests in 25 suites passed`；两条 `claude-isolated plugin validate` 退出码 0、`✔ Validation passed`（只有以前就有的缺图标提醒）

## 实测结果

2026-12-17，公司 Mac Studio（macOS 27.2），iPhone 11（iOS 27.2.1）有线，release 版。

- **完整验证**：`swift test` 461 个测试全部通过（282 + 177 + 2），第 1 轮审查修复后连跑三遍无失败；`claude-isolated plugin validate` 插件与市场两条都通过。
- **耗时**：常驻进程拉起后的第一条命令约 2 秒；之后 `button home` 0.26 秒，`tap` 中位数 0.543 秒（300 次，最小 0.49、最大 1.45；超过 1 秒的 4 次是每 30 秒一次的 `dtuhidd` 核对），审查修复后复查 30 次中位数 0.560 秒（0.525–0.601）。0.10.1 单条 `tap` 是 1.34 秒。
- **会话数**：300 条单独的 `tap` 加一次点 Safari，设备上 `dtuhidd` 只开了 2 个会话，进程号不变；前 50 次与后 50 次的耗时中位数相同（0.523 秒），不随命令数变慢。
- **连接失效**：结束 `dtuhidd` 并等过核对间隔后，下一条命令输出 `the background process is unavailable (The remote input service … restarted (dtuhidd 854 → not running); …)`、自己执行并生效，旧常驻进程退出；照恢复步骤结束 `dtuhidd`、等它退出、`daemon stop` 后，新常驻进程建会话时 `dtuhidd` 没在跑，第一次点按后读到新进程号作基准，点按生效。
- **拔线**：持有连接时拔线 13 秒再插回，隧道迁到网络上，点按照常生效（第 1 步）。
- **收尾复查发现**：被 SIGTERM 的 `dtuhidd` 还会再跑 1–3 秒，这期间连上它的点按报成功却没生效（不论是否经常驻进程）；恢复步骤改为先等旧进程号从进程列表里消失，改后复查两次点按都生效。
- **没做的**：iPad、只经 Wi‑Fi 连接的设备、超过 13 秒的拔线；常驻进程里 Vision 识别模型冷启动是否变少没有测。

## 后续项

- **经 Wi‑Fi 连接的设备**：常驻连接在网络断续时的表现没测过，等有需求再做。
- **Vision 预热**：常驻进程里识别模型是否保持加载、冷启动是否消失，C1 没有记到，下次长时间使用时留意；要专门预热另写提案。
- **没测过的设备与连接**：iPad、超过 13 秒的拔线。
- **监听队列满被当成进程已死**：已把队列提到 `SOMAXCONN` 缓解；真遇到再按进程号与可执行文件判断存活（见已裁决清单）。
- **`dtuhidd` 的泄漏本身**：是 Apple 的问题，值得报 Feedback；常驻进程之后每次拉起仍会新增几个会话。

## 决策日志

| 日期 | 变更 | 说明 |
|------|------|------|
| 2026-12-17 | Created as Draft | 0.10.1 用每种输入先等 0.5 秒推迟了 `dtuhidd` 的泄漏；用户要根治：各条命令共用一条到设备的连接。完整档 |
| 2026-12-17 | 可选工序 | 用了带验收、独立方案对比、做小实验 |
| 2026-12-17 | 独立方案对比 | 差异 8 处：问用户 3 处（代理范围、生命周期与默认开启、清零命令；库是否走常驻进程随代理范围定掉），查证吸收 3 处（客户端断开时抬起手指、先拆耗时、拔插后设备对象可能换实例），转小实验 2 处（长连接闲置后的送达、连接失效时的表现） |
| 2026-12-17 | 整条命令交给常驻进程 | 用户选定；省得最多（设备、屏幕尺寸可缓存），代价是路径与标准输入要按请求解析。否了只代理输入事件：命令行契约不动、库也能用，但每条命令仍付约 0.5 秒的 devicectl 查询 |
| 2026-12-17 | 自动拉起、空闲 10 分钟退出、默认开启 | 用户选定；`DEVICE_USE_NO_DAEMON=1` 关掉。否了显式 `daemon start`：agent 忘了就回到泄漏 |
| 2026-12-17 | 拉不起时退回本进程 | 用户选定；标准错误写一行提示。否了直接报错：会卡住 agent |
| 2026-12-17 | 只公开 `daemon status`、`daemon stop` | 用户选定；不加结束 `dtuhidd` 的命令，它会结束 Device Hub 的会话 |
| 2026-12-17 | 一个用户一个常驻进程、按可执行文件区分 | 主会话定：设备列表在进程内就有，一个进程管多台更省；按二进制区分让 agent 自编的与用户装的互不顶掉 |
| 2026-12-17 | 失效检查的兜底 | 用户选定：逆向找不到失效信号时，发输入前核对 `dtuhidd` 进程号，30 秒内不重复核对 |
| 2026-12-17 | 拔线实测 | 用户同意在第 1 步拔插一次数据线 |
| 2026-12-17 | Accepted | 用户批准，开始实现；可选工序：在当前会话里实现（没交给 subagent），照提案跑验收、写证据 |
| 2026-12-17 | 第 1 步：失效检查只用 `dtuhidd` 进程号，拔线不处理 | 逆向确认 CoreDevice 不暴露连接失效，库与桩接口因此不改；拔插数据线时隧道迁到网络、连接照常，不加重连逻辑 |
| 2026-12-17 | Implemented | 用户看过后落地，合进 `main`、编号 0012。配套文档：使用指南加“常驻进程”一节，实现说明加相关取舍，不另写新文档；新术语“常驻进程”已登记进术语表 |
| 2026-12-17 | 收尾复查：恢复步骤加“等旧 `dtuhidd` 退出” | 真机上被 SIGTERM 的 `dtuhidd` 还会再跑 1–3 秒，新常驻进程连上它、记它为基准，点按报成功却丢了；它随后退出，下一条取新能力的命令报 `inputUnavailable` 后常驻进程换新。这与命令是否经常驻进程无关，改文档：skill、排障与使用指南的恢复步骤先等旧进程号消失再 `daemon stop` |
| 2026-12-17 | 实现完成，待用户看过后收尾 | 8 步与检查点 C1 都已验收；整体自审三轮，第 3 轮的修复未再复审 |
| 2026-12-17 | 第 3 轮审查：等 `accepted` 有 10 秒上限；截图只在 `--json` 时读方向；`dtuhidd` 基准不明时在第一次输入后读 | 被挂起或卡死的常驻进程原先让每条命令一直卡住；常驻进程里每张截图原先多 0.3 秒且读方向失败会让存好的截图报错；会话建立时 `dtuhidd` 没在跑（照恢复步骤结束它之后正是如此）或读取失败，原先到下一次核对才把读到的当基准，那之前的重启永远查不出 |
| 2026-12-17 | 第 3 轮审查：收尾 socket 上的连接并行处理且不计入活动；状态里后加的字段缺失时取默认值 | 一条不说话的连接原先能让收尾中的进程退不掉；`daemon status`、`stop --all` 会问别的版本的进程，少一个字段原先就解码失败、当成不应答 |
| 2026-12-17 | 第 2 轮审查：收尾期间经 `.draining.sock` 应答 `status` 与 `stop` | 换进程时主 socket 一开始就删了（让位给新进程），等别的设备上的命令做完的那最多 10 分钟里，`daemon status`、`stop` 都找不到旧进程；保留主 socket 又会让新命令被拒收、全退回本进程执行，所以另开一个只管状态与停止的 socket |
| 2026-12-17 | 第 2 轮审查：取能力后的等待结束时查取消 | 等 0.5 秒期间被取消的请求，原先 `try?` 吞掉取消、照样发出第一个事件再抬起；现在抛 `CancellationError`、不缓存这个能力，下一条请求重新等。取能力本身因取消失败时也不再报成 `inputUnavailable`（那会被当成丢连接、换进程） |
| 2026-12-17 | 第 2 轮审查：拉起前就收到 SIGTERM 时立即退出；拉起的进程在 `/`；监听队列 `SOMAXCONN` | 前者原先会让进程一直开着、拒收一切；工作目录原先继承客户端的，占住外接卷；队列满时连接被拒与进程已死看起来一样，客户端会删掉活进程的 socket 另起一个，16 太小 |
| 2026-12-17 | 审查：执行前先回 `accepted` | 监听端关闭的瞬间，内核队列里的连接被重置，客户端写出了请求却读到断开，原先一律报 `resultUnknown`，可命令根本没执行；有了 `accepted`，在它之前断开就退回本进程执行 |
| 2026-12-17 | 审查：换进程退出时等别的设备上的命令做完 | 原先只等 5 秒就取消，长脚本或冷启动的识别会被打断在半途；改为最多等 10 分钟，`daemon stop` 与 SIGTERM 照旧立即取消 |
| 2026-12-17 | 审查：`daemon stop` 按进程号等退出，5 秒后 SIGKILL | 原设计“3 秒后还在应答就发 SIGTERM”走不到（停止请求一到 socket 就删了），发了也只是再请求一次停止；不响应取消的命令（`devicectl` 安装）会让进程一直在。问状态加 2 秒超时，被 SIGSTOP 的进程不再让 `status`、`stop` 卡住 |
| 2026-12-17 | 审查：被取消的命令报 `resultUnknown`；排队中被取消的不执行 | 原先报 `unexpected` 与 `CancellationError()`，与文档不符；排队的请求在客户端走后仍会发出输入。库里已取消的任务开始手势、按键、按钮时直接抛 `CancellationError`，否则先落下第一个事件、收尾再抬起，等于真按了一下 |
| 2026-12-17 | 审查：同一台设备只排一个队 | 原先按 `--settle-duration` 分队，设置不同的两条请求会同时发输入；`dtuhidd` 重启后用新设置开的会话还会把新进程号记成基准，失效永远查不出 |
| 2026-12-17 | 审查：描述符在关闭与读源结束后才关，写有 10 秒发送超时 | 对端断开时读源就关了描述符，被取消的命令随后的失败输出会写进复用了这个号的文件或别的客户端连接；挂起的客户端（Ctrl-Z）会让写一直阻塞 |
| 2026-12-17 | 第 7 步：命令行 JSON 输出的日期用 ISO 8601 | `daemon status --json` 是第一个带日期的输出，`JSONEncoder` 默认写 2001 年起算的秒数，调用方读不懂；以前的输出都没有日期，不影响它们 |
| 2026-12-17 | 第 6 步：连接失效时换进程，不在进程内重建会话 | 真机验收发现 CoreDevice 把能力实现缓存到进程结束，进程内新建的会话拿回同一条死连接；照 sim-use 处理失效模拟器的办法，答完（或拒收）当前请求后常驻进程退出，下一条命令拉起新的 |
| 2026-12-17 | 第 6 步：打开的连接算空闲计时里的活动 | 原先只看正在执行的请求，客户端恰在到期时连上会丢请求、报 `resultUnknown`；空闲或重启退出时也不取消在途的连接，新请求拒收、客户端自己执行。空闲计时的时间源可注入，测试手动推进；其余测试等待放宽到 30 秒，因为测试进程开头常停顿 5 秒上下（加常驻进程之前就有） |
| 2026-12-17 | 第 4 步：拉起时把信号恢复成默认 | 验收时发现：从忽略 SIGTERM 的环境（agent 的 shell）拉起的常驻进程继承了“忽略”，`kill -TERM` 结束不了它；`posix_spawn` 加 `POSIX_SPAWN_SETSIGDEF` 与空的信号屏蔽后正常 |
| 2026-12-17 | 第 4 步：`daemon` 组先隐藏，插件测试只核对显示的子命令 | `daemon serve` 是拉起用的，不该进文档；`daemon status`、`stop` 在第 7 步加上时 `daemon` 组才显示、才写进 skill 与 README。`resultUnknown` 的错误表行随错误码在这一步加上 |
| 2026-12-17 | 第 3 步：会话以闭包交给命令，失败码经 `CommandEnvironment` 记下 | 找不到设备、连不上这类失败照旧由命令自己写出；命令写出失败后会话池仍要知道错误码。坐标越界这类普通失败不丢会话；不带 `--device` 的请求每次重新挑设备 |
| 2026-12-17 | 第 2 步：socket 用 POSIX 接口自封装，不用 `NWListener` | 只要整行收发、可取消的等待与 `SO_NOSIGPIPE`，几十行就够，也省掉 Network.framework 对 Unix 端点支持程度的不确定；客户端断开时取消请求在这一步就做了 |
