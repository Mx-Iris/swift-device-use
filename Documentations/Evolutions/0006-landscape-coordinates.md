# 0006 - 横屏截图上读的坐标由 device-use 自己换算

- **状态**: Implemented
- **作者**: JH
- **创建日期**: 2026-12-15
- **最后更新**: 2026-12-15
- **所属愿景**: 无
- **关联提案**: [0004 device-input 补齐截图、转方向、更多手势与 App 控制](0004-self-contained-device-control.md)（留下的后续项）；同批起草的 [动作后顺手截图](0007-screenshot-after-input.md)、[打开 URL 与卸载 App](0008-open-url-and-uninstall.md)、[截图找字](0009-screen-text-recognition.md)（依赖本提案的 `ScreenOrientation`）；[0010 自动判断界面方向](0010-automatic-orientation.md)（把本提案的显式参数改为默认自动）
- **实现分支 / PR**: `feature/landscape-coordinates`
- **配套文档**: [使用指南](../Guides/CommandLineUsage.md)“截图”一节的“横屏截图上的坐标带 `--orientation`”、[实现说明](../Internal/CoreDeviceBinding.md)、[术语表](../Glossary.md)“normalized coordinates”
- **网页版**: 同目录同名的 `.html`

## 摘要

带坐标的命令（`tap`、`double-tap`、`long-press`、`swipe`、`drag`、`pinch`、`rotate`、`touch`）加一个 `--orientation`，说明坐标是从哪个方向的截图上读的；device-use 自己把它换算成原生竖屏坐标，agent 不再对照换算表手算。库的 `ScreenLocation` 同步加方向参数。`screenshot` 截到横屏图时，输出里提示要带 `--orientation`。换算表第一次在真机上逐个方向核实。

## 动机

- **现在横屏只能手算，算错了不报错。** 坐标一律按原生竖屏解释（`Sources/DeviceUse/ScreenLocation.swift` 的 `normalizedPoint(for:)` 只认竖屏），而前台 App 横屏时截图也是横的（iPhone 11 上 1792 × 828）。调用方要先按使用指南“横屏截图的坐标换算”一节的表把 (X, Y) 换成 (W − Y, X) 之类再传。换错了点会落在别处，不报任何错误——实现说明“已知降级”第一条就是它。
- **换算表没有完整核实。** 表由屏幕几何推出；2026-11-30 只有一次试探点击确认过 (W − Y, X)，而且没记下设备朝哪边（使用指南、skill 的 Landscape 一节都写着“no row is fully verified yet”）。skill 因此要求 agent 横屏下先点一个无害的位置试探，每次横屏操作都多一轮截图。
- **0004 与实现说明都把它列为后续项**：“横屏坐标换算（需先核实 `rot90` / `rot270` 与触摸坐标的关系）”。

## 前期调研

- **现状代码**
  - `Sources/DeviceUse/ScreenLocation.swift`：`ScreenLocation` 只有 `normalized` / `pixels` / `points` 三种存储，`ScreenGeometry.normalizedPoint(for:)` 按竖屏尺寸归一化并检查越界。
  - `Sources/DeviceUse/ScreenGeometry.swift`：会话启动时从 `devicectl device info displays` 读到 `currentOrientation`（`rot0` 之类），存进 `rotationFromNativeOrientation`，但没有任何地方用它。
  - `Sources/DeviceUseCommand/Options.swift`：`LocationArguments`（`tap`、`double-tap`、`long-press`、`pinch`、`rotate`）带 `--space`；`swipe`、`drag`、`touch` 各自声明 `--space`（`Sources/DeviceUseCommand/Commands/TouchCommands.swift`）。
  - `Sources/DeviceUseCommand/Commands/OrientationCommand.swift`：命令行的方向写法 `portrait`、`portrait-upside-down`、`landscape-left`、`landscape-right`、`face-up`、`face-down`，对应 `DeviceOrientation`。
- **命名的坑**：`DeviceOrientation` 照 `UIDeviceOrientation` 命名。UIKit 的界面方向正好反过来：`UIOrientation.h:45` 写着 `UIInterfaceOrientationLandscapeLeft = UIDeviceOrientationLandscapeRight`（iPhoneOS 27.2 SDK）。所以新参数必须沿用设备方向的名字和 `orientation` 子命令的写法，文档里写明不是界面方向。
- **devicectl 报告的方向字段**（2026-12-15，iOS 27.2.1 的 iPhone 11 平放在桌上、竖屏界面，`devicectl device info displays`）：显示器 `currentOrientation` 为 `rot0`、`nativeOrientation` 为 `rot0`；`orientation.currentDeviceOrientation` 为 `faceUp`，`orientation.currentDeviceNonFlatOrientation` 为 `portrait`。横屏时这两个字段怎么变，见 C1 的证据：显示器的 `currentOrientation` 跟着界面转，设备方向字段跟着设备转。
- **换算公式**（由屏幕几何推出，与使用指南的表一致，与 XCTest 换算横屏坐标的方式一致，见 0004 前期调研）：设截图上的点在截图自身尺寸里的比例为 (u, v)，原生竖屏的比例为
  - `portrait`：(u, v)
  - `landscape-left`（顶边在左）：(1 − v, u)
  - `landscape-right`（顶边在右）：(v, 1 − u)
  - `portrait-upside-down`：(1 − u, 1 − v)
- **真机核实**：`landscape-left`、`landscape-right` 两行在 C1 核实通过；`portrait-upside-down` 只在 iPad 上有意义，没有可用的 iPad，未核实。

## 提议方案

### 命令行

- 带坐标的八个命令都加 `--orientation <portrait|landscape-left|landscape-right|portrait-upside-down>`，默认 `portrait`，含义是“这些坐标是从设备处于这个方向时截的图上读的”。取值与 `orientation` 子命令相同，用设备方向的名字（`landscape-left` 是顶边朝左）。
- 坐标先在截图自身的尺寸里检查越界（横屏时宽是竖屏的高），再按上面的公式换成原生竖屏坐标，之后的流程不变。`--space points` 时截图尺寸按 point 计，`--space normalized` 时就是截图上的比例。
- `face-up`、`face-down` 说明不了屏幕朝哪边，写了是用法错误（退出码 64），在连接设备之前报出，提示改写成横屏或竖屏之一。
- `run` 脚本的每一行都能写 `--orientation`，与子命令相同。
- 输出里的位置描述在非竖屏时带上方向，例如 `Tapped pixel (900.0, 400.0) in landscape-left`。
- `screenshot` 截到的图宽大于高、而屏幕原生是竖屏时，人读输出在原来那句后面加一句提示：`The screenshot is landscape: pass --orientation landscape-left or landscape-right with coordinates read off it.`；`--json` 的结果多一个 `landscape`（横屏 `true`、竖屏 `false`，其他命令没有这个键）。`run` 脚本里的 `screenshot` 行不加提示。

### 库

- 新增 `ScreenOrientation`：只有四个能说明屏幕朝向的值，名字与 `DeviceOrientation` 相同；提供从 `DeviceOrientation` 转换的可失败构造器（`faceUp`、`faceDown` 得 `nil`）。用新类型而不是复用 `DeviceOrientation`，是为了让“平放”这种说不清朝向的值根本传不进来。
- `ScreenLocation` 的三个工厂方法加 `orientation:` 参数，默认 `.portrait`，已有调用不用改。
- 越界错误的说明里写明是按哪个方向的尺寸判断的。

### 非目标

- **不自动判断方向**：调用方显式传（用户决定）。devicectl 的两个方向字段横屏时是否可靠，在 C1 记录结果，留给后续提案。
- **不改 `orientation` 子命令**：它仍然只是让设备报告一个方向，不改变坐标系。
- **不支持 `face-up` / `face-down` 作为坐标方向**：它们不说明屏幕朝向。
- **不改截图本身**：PNG 仍是按用户看到的方向摆正的样子，不旋转成竖屏。

## 改动地图

| 文件 / 类型 | 动作 | 改什么 | 为什么 | 步骤 |
|---|---|---|---|---|
| `Sources/DeviceUse/ScreenOrientation.swift` · `ScreenOrientation` | 新增 | 四个 case，`init?(_: DeviceOrientation)`，`description` 用命令行写法 | 只收能说明朝向的值 | 1 |
| `Sources/DeviceUse/ScreenLocation.swift` · `ScreenLocation` | 修改 | 存储加上 `orientation`；三个工厂方法加 `orientation:` 参数；`description` 在非竖屏时带方向 | 记下坐标所在的截图方向 | 1 |
| `Sources/DeviceUse/ScreenLocation.swift` · `ScreenGeometry.normalizedPoint(for:)` | 修改 | 先按截图方向的尺寸归一化与检查越界，再换成原生竖屏比例 | 换算的唯一位置 | 1 |
| `Sources/DeviceUse/Screenshot.swift` · `Screenshot` | 修改 | 文档注释改为指向 `orientation:` 参数 | 不再让读者查换算表 | 1 |
| `Sources/DeviceUse/ScreenGeometry.swift` · `rotationFromNativeOrientation` | 修改 | 文档注释不再说“位置一律按原生方向解释” | 那句话在本提案之后不成立 | 1 |
| `Tests/DeviceUseTests/ScreenLocationTests.swift` | 修改 | 四个方向、三种单位的换算与越界用例 | 换算的回归保护 | 1 |
| `Sources/DeviceUseCommand/Options.swift` · `CoordinateSpace`、`LocationArguments`、`TouchKeyframeArgument` | 修改 | 新增 `CoordinateFrameOptions`（`--space` 加 `--orientation`），`LocationArguments` 改用它；`OrientationName` 拒收 `face-up` / `face-down` 的校验放这里 | 八个命令共用一处 | 2 |
| `Sources/DeviceUseCommand/Commands/TouchCommands.swift` · `SwipeCommand`、`DragCommand`、`TouchCommand` | 修改 | 自带的 `--space` 换成 `CoordinateFrameOptions` | 同上 | 2 |
| `Tests/DeviceUseCommandTests/CommandLineParsingTests.swift`、`InputScriptParsingTests.swift` | 修改 | `--orientation` 的解析、拒收平放、脚本行里可用 | 命令行回归保护 | 2 |
| `Sources/DeviceUseCommand/Commands/ScreenshotCommand.swift` · `ScreenshotCommand` | 修改 | 横屏图的提示与 JSON 的 `landscape` | 让 agent 知道要带 `--orientation` | 3 |
| `Sources/DeviceUseCommand/InputStep.swift`、`CommandOutput.swift` · `InputReport`、`InputStep.report(on:)`、`performInput`、`ActionResult` | 新增 / 修改 | 一步的结果除那句说明外可带附加提示与 `landscape`；`performInput` 可注入会话 | 让 `screenshot` 加提示而不改其他命令；测试不连设备 | 3 |
| `Tests/DeviceUseCommandTests/ScreenshotCommandTests.swift`、`RecordedStreams.swift` | 新增 | 横屏、竖屏截图的输出；共用的输出记录器 | 提示的回归保护 | 3 |
| `Documentations/Guides/CommandLineUsage.md` | 修改 | “横屏截图的坐标换算”改写为 `--orientation` 用法，换算表移作原理说明并注明核实结果；已知限制删掉对应条目 | 文档与代码同批 | 4 |
| `Documentations/Internal/CoreDeviceBinding.md` | 修改 | “已知降级”“后续工作”去掉横屏一条，记 C1 测到的 devicectl 方向字段 | 同上 | 4 |
| `README.md` | 修改 | 命令概览的坐标说明加 `--orientation` | 同上 | 4 |
| `AgentPlugins/device-use/skills/device-use-cli/SKILL.md`、`references/troubleshooting.md` | 修改 | Landscape 一节改为带 `--orientation`，去掉“先试探点击”；preflight 的最低版本提到新版本 | agent 用法改变 | 4 |
| `AgentPlugins/device-use/.claude-plugin/plugin.json`、`.codex-plugin/plugin.json` | 修改 | 两份 `version` 同时升 | skill 改了 | 4 |
| `Documentations/Glossary.md` | 修改 | “normalized coordinates”注明横屏下 `--space normalized` 是横屏截图上的比例 | 不改会写错 | 4 |
| `Tests/DeviceUseCommandTests/AgentPluginTests.swift` | 新增 | 两份 `plugin.json` 版本相同；各文档写的最低版本一致且不新于命令行 | 防止以后升版本时漏改一处 | 4 |
| `Sources/DeviceUseCommand/DeviceUseCommandLine.swift` | 修改 | 根帮助里的坐标说明改为“按截图所见的方向量、横屏带 `--orientation`”（步骤 2）；`version` 升一个次版本（落地时以 `main` 上的版本为准，步骤 4） | 原说明与新选项矛盾；skill 要用新选项 | 2、4 |
| `Sources/DeviceUseCommand/Commands/OrientationCommand.swift` · `OrientationCommand` | 修改 | 帮助里“Coordinates stay in the native portrait orientation either way.”改为指向 `--orientation` | 原句会让人以为坐标永远按竖屏算 | 4 |

## 架构图

```text
CLI option parsing (DeviceUseCommand)
  TapCommand / DoubleTapCommand / LongPressCommand / PinchCommand / RotateCommand
    LocationArguments
-     --space
+     CoordinateFrameOptions { --space, --orientation }
  SwipeCommand / DragCommand / TouchCommand
-   --space
+   CoordinateFrameOptions { --space, --orientation }
  ScreenshotCommand
+   landscape hint (pixelWidth > pixelHeight on a portrait-native screen)

Library (DeviceUse)
+ ScreenOrientation { portrait, portraitUpsideDown, landscapeLeft, landscapeRight }
  ScreenLocation
    Storage { normalized | pixels | points }
+   orientation: ScreenOrientation
  ScreenGeometry.normalizedPoint(for:)
~   bounds check in the screenshot's frame, then rotate to native portrait
```

```text
device-use tap 900 400 --orientation landscape-left
  -> CoordinateFrameOptions.location(x: 900, y: 400)
       = ScreenLocation.pixels(x: 900, y: 400, orientation: .landscapeLeft)
  -> InputSession.tap(at:)
       -> ScreenGeometry.normalizedPoint(for:)
            frame = 1792 x 828 (portrait 828 x 1792 turned)
            (u, v) = (900 / 1792, 400 / 828)        // bounds checked here
            native = (1 - v, u)                      // landscape-left row
       -> GesturePlanner.tap(at: native) -> transport (unchanged)
```

## 界面原型图

无：命令行工具，没有界面布局。

## 详细设计

```swift
/// The orientation a screenshot was taken in, which is the frame coordinates read off it are measured in.
///
/// The names follow ``DeviceOrientation`` (UIKit's `UIDeviceOrientation`): `landscapeLeft` is the device
/// turned so its top edge is on the left. UIKit's `UIInterfaceOrientation` names the same pose
/// `landscapeRight`.
public enum ScreenOrientation: String, Hashable, Sendable, CaseIterable {
    case portrait
    case portraitUpsideDown
    case landscapeLeft
    case landscapeRight

    /// The screen orientation of a device held in `deviceOrientation`; `nil` for `faceUp` and `faceDown`,
    /// which do not say which way the screen is turned.
    public init?(_ deviceOrientation: DeviceOrientation)
}

extension ScreenLocation {
    /// A location in the pixels of a full-resolution screenshot taken in `orientation`.
    public static func pixels(x: Double, y: Double, orientation: ScreenOrientation = .portrait) -> ScreenLocation
    /// A location in points, measured in the screen as it is turned in `orientation`.
    public static func points(x: Double, y: Double, orientation: ScreenOrientation = .portrait) -> ScreenLocation
    /// A location as fractions of a screenshot taken in `orientation`, from 0 to 1.
    public static func normalized(x: Double, y: Double, orientation: ScreenOrientation = .portrait) -> ScreenLocation
}
```

`ScreenLocation` 的存储改为 `(storage: Storage, orientation: ScreenOrientation)`；`Hashable` 照旧合成。

换算（`ScreenGeometry` 内部）：

```swift
extension ScreenGeometry {
    /// Width and height in pixels of the screen as `orientation` presents it: swapped for landscape.
    private func pixelFrameSize(in orientation: ScreenOrientation) -> (width: Double, height: Double)

    package func normalizedPoint(for location: ScreenLocation) throws -> NormalizedPoint {
        // 1. (u, v) = location in its own frame: pixels divided by pixelFrameSize(in: location.orientation),
        //    points multiplied by pointScale first, normalized taken as is
        // 2. guard 0...1 contains u and v, else .locationOutOfBounds naming the frame size and orientation
        // 3. switch location.orientation:
        //      .portrait           -> (u, v)
        //      .landscapeLeft      -> (1 - v, u)
        //      .landscapeRight     -> (v, 1 - u)
        //      .portraitUpsideDown -> (1 - u, 1 - v)
    }
}
```

命令行：

```swift
/// `--space` and `--orientation`: the unit of the coordinates and the screenshot orientation they were read in.
struct CoordinateFrameOptions: ParsableArguments {
    @Option(help: "The unit of the coordinates.")
    var space: CoordinateSpace = .pixels

    @Option(help: "The device orientation the screenshot the coordinates come from was taken in (the names of the orientation subcommand). Coordinates are converted to the native portrait orientation.")
    var orientation: OrientationName = .portrait   // help and completion list only the four usable values

    func validate() throws  // face-up / face-down -> ValidationError, exit 64
    func location(x: Double, y: Double) throws -> ScreenLocation   // throws the same ValidationError
}
```

越界错误举例：`pixel (2000.0, 100.0) in landscape-left is outside the 1792 × 828 pixel screen as turned in landscape-left.`

## 影响

### 源码兼容性（source compatibility）

纯新增：`ScreenLocation` 的三个工厂方法加的是带默认值的参数，现有调用（`.pixels(x:y:)`）照常编译；命令行的 `--orientation` 默认 `portrait`，现有命令行为不变。

### 下游影响

- 本仓库：`DeviceUse`、`DeviceUseCommand` 及其测试。
- agent 插件：skill 的 Landscape 一节改写，已安装插件的会话要更新插件；装着旧版命令行的机器上 skill 会在 preflight 停下要求升级。
- 已知下游仓库：无。

## 落地步骤

1. **库：`ScreenOrientation` 与 `ScreenLocation` 的方向换算**（已完成） —— 改动地图第 1–6 行
   - 依赖：无
   - 行为：
     - `portraitLocationIsUnchanged`
     - `landscapeLeftPixelMapsToWidthMinusYAndX`
     - `landscapeRightPixelMapsToYAndHeightMinusX`
     - `upsideDownPixelMapsToWidthMinusXAndHeightMinusY`
     - `landscapeBoundsAreCheckedInTheLandscapeFrame`
     - `pointsAndNormalizedFollowTheSameRows`
     - `faceUpAndFaceDownHaveNoScreenOrientation`
   - 验收：`queued-build swift test --filter ScreenLocationTests` → 退出码 0，新用例全部通过（只有单元测试）
   - 证据：`queued-build swift test --filter ScreenLocationTests` → 退出码 0，`Test run with 11 tests in 2 suites passed`；写实现前同一批测试编译失败（`cannot find 'ScreenOrientation' in scope`）。

2. **命令行：八个坐标命令与脚本行的 `--orientation`**（已完成） —— 第 7–9 行
   - 依赖：步骤 1
   - 行为：
     - `everyCoordinateCommandAcceptsOrientation`
     - `orientationDefaultsToPortrait`
     - `faceUpOrientationIsAUsageError`
     - `scriptLineAcceptsOrientation`
     - `touchKeyframesUseTheGivenOrientation`
   - 验收：`device-use tap 100 100 --orientation face-up` → 退出码 64，连接设备之前报错；`printf 'tap 900 400 --orientation landscape-left\n' | device-use run --device nonexistent` → 退出码 1，报 `deviceNotFound`（说明这一行通过了解析）
   - 证据：`device-use tap 100 100 --orientation face-up` → 退出码 64，`Error: --orientation face-up does not say which way the screen is turned; …`；`printf 'tap 900 400 --orientation landscape-left\n' | device-use run --device nonexistent` → 退出码 1，`No physical device matches "nonexistent".`；全部测试退出码 0。

3. **`screenshot` 的横屏提示**（已完成） —— 第 10–12 行
   - 依赖：步骤 2
   - 行为：
     - `landscapeScreenshotPrintsOrientationHint`
     - `portraitScreenshotPrintsNoHint`
     - `jsonReportsLandscape`
   - 验收：单元测试用记录用的 devicectl 替身返回 1792 × 828 的截图 → 输出含提示，JSON 含 `"landscape":true`（只有单元测试；真机见 C1）
   - 证据：`queued-build swift test` → 退出码 0，`Suite "screenshot" passed`（四个用例：横屏提示、竖屏无提示、JSON 的 `landscape`、其他命令没有这个键）；写实现前编译失败（会话还不能注入）。

C1. **检查点：真机上逐个方向核实换算**（已完成） —— 依赖：步骤 1–3。**要往真机发输入，实现时先征得用户同意。**
   - 验收：在测试 iPhone 上，对 `landscape-left`、`landscape-right` 各做一遍：`device-use orientation <方向>` → `launch` 一个会转横屏的 App（如 Safari）→ `screenshot` 看到横屏提示 → 从截图读一个无害位置（空白处）的坐标，`tap … --orientation <方向>` → 再截图，触摸位置与读的位置一致；同时记下 `devicectl device info displays` 的 `currentOrientation` 与 `currentDeviceNonFlatOrientation`。最后 `orientation portrait`。`portrait-upside-down` 只在 iPad 上有意义，没有可用的 iPad 时写明未核实。
   - 证据：iPhone 11、iOS 27.2.1、Safari：`orientation landscape-left` 后 `screenshot` 得 1792 × 828 并打印横屏提示，`tap 896 66 --orientation landscape-left` 点中地址栏（进入编辑、弹出键盘）；`landscape-right` 同样点中。`currentOrientation`：Safari 在 landscape-left 时 `rot270`、landscape-right 时 `rot90`，设回竖屏 `rot0`；主屏幕上设 landscape-left 时仍是 `rot0`、截图竖屏。`portrait-upside-down` 没有可用的 iPad，未核实。

4. **文档、skill 与版本**（已完成） —— 第 13–21 行
   - 依赖：C1（文档要写核实结果）
   - 行为：
     - 使用指南、实现说明、README、skill 不再要求手算换算表
     - 两份 `plugin.json` 的 `version` 相同且都升了
     - skill 的 preflight 版本等于 `device-use --version`
   - 验收：`claude-isolated plugin validate AgentPlugins/device-use` 与 `claude-isolated plugin validate .claude-plugin/marketplace.json --strict` 都通过；skill 里每条用到的命令对照 `device-use <subcommand> --help` 核对过
   - 证据：`claude-isolated plugin validate AgentPlugins/device-use` 与 `… .claude-plugin/marketplace.json --strict` → 退出码 0，`✔ Validation passed`；`device-use --version` → 0.5.0，两份 `plugin.json` 都是 0.5.0；新增的 `AgentPluginTests` 检查两份版本相同、各文档写的最低版本一致且不新于命令行，全部测试退出码 0。

## 实测结果

- 最终验证：`queued-build swift test` → 退出码 0（163 个测试）；`claude-isolated plugin validate` 两条都通过。
- 真机（iPhone 11，iOS 27.2.1，Safari）：`landscape-left`、`landscape-right` 下按横屏截图读的地址栏坐标都点中了，见 C1。`portrait-upside-down` 没有 iPad，未核实。
- 耗时：换算只是几次乘除，单条命令的耗时没有变化，没有单独测。
- 与预期不符：显示器的 `currentOrientation` 跟着界面转（写提案时以为自动判断会算错），见后续项。

## 后续项

- **`run` 脚本出错时的用法提示**：显示的是 `Usage: device-use <subcommand>`，不是 `run` 的用法；本提案之前就如此，与横屏无关。
- **自动判断方向**：C1 证实显示器的 `currentOrientation` 跟着界面转（Safari 横屏 `rot270` / `rot90`，不转屏的主屏幕保持 `rot0`）。本提案按用户决定只做显式传参；自动判断已由 [0010 自动判断界面方向](0010-automatic-orientation.md) 实现，命令行不写 `--orientation` 时默认按界面当前方向换算。

## 决策日志

| 日期 | 变更 | 说明 |
|------|------|------|
| 2026-12-15 | Created as Draft | 易用性评估时列出的改进之一：横屏只能手算换算表、算错不报错，表也没核实过 |
| 2026-12-15 | 可选工序：用了带验收、做小实验，没用独立方案对比 | 小实验只针对截图找字提案；本提案没有需要实验的技术未知 |
| 2026-12-15 | 方向由调用方显式传，不自动判断（用户决定） | 设备平放时设备方向是 `face up`，App 不随设备转时设备方向与界面不一致，自动判断会算错 |
| 2026-12-15 | 参数取值沿用设备方向的名字 | 与 `orientation` 子命令一致；UIKit 的界面方向名字与之相反，混用会把左右弄反 |
| 2026-12-15 | 新增 `ScreenOrientation`，不复用 `DeviceOrientation` | 让 `faceUp` / `faceDown` 在类型上就传不进来 |
| 2026-12-15 | 用户批准，开始实现 | 状态改为 Accepted；可选工序（实现）：每步交给 subagent，照提案跑验收；真机验收已获授权发输入、改剪贴板，卸载哪个 App 到时再问 |
| 2026-12-15 | 越界检查用私有的 `pixelFrameSize(in:)`，不用详细设计里的 `frameSize(in:unitsPerPixel:)` | 只需要像素尺寸，point 先乘 `pointScale` 再除，结果相同、少一个参数；详细设计已改 |
| 2026-12-15 | `CoordinateFrameOptions.location(x:y:)` 会抛错；`--orientation` 的帮助与补全只列四个可用值 | 不依赖 ArgumentParser 先校验哪一层，平放方向在任何路径上都报用法错误；不把用不了的 `face-up` 列给用户 |
| 2026-12-15 | 根帮助的坐标说明随步骤 2 一起改 | 原文“从竖屏左上角量起”与 `--orientation` 矛盾 |
| 2026-12-15 | 竖屏截图的 JSON 也带 `landscape: false`；`run` 里的 `screenshot` 行不提示 | 截图结果的字段总是齐的；脚本不读输出做判断，提示只对单条命令有用 |
| 2026-12-15 | C1 发现显示器的 `currentOrientation` 跟着界面转 | 推翻了写提案时“自动判断会算错”的顾虑：设备方向字段会错，显示器字段不会；仍按用户决定只做显式参数，自动判断列进后续项，在汇报里请用户定 |
| 2026-12-15 | 新增 `AgentPluginTests`，只检查长期成立的版本约束 | 两份清单相同、文档里的最低版本一致且不新于命令行；不要求 skill 版本等于命令行版本，因为命令行只发修复版时 skill 可以不动 |
| 2026-12-15 | 自审第 1 轮：补 `InputSession` 两处过时的文档注释；skill 与使用指南写明 iPad 倒置是“竖图也要带 `--orientation`”的例外；补配套文档与实测结果 | 审查发现；文档注释与说明文字没有可执行的复现，改后用 `rg` 确认旧说法不再出现 |
| 2026-12-15 | 分步提交照常快进进 `main`，不压成一个提交 | 审查指出代码与 skill、文档不在同一个提交；收尾流程禁止 squash，`main` 一直是线性历史，沿用 0003、0004 的做法，裁决记在 `Documentations/Internal/ReviewRulings.md`，请用户定以后是否改 |
| 2026-12-15 | 自审两轮，第 2 轮 clean | 第 1 轮 4 条（修 3 条、1 条改为沿用既有做法），第 2 轮只有一条措辞建议，记为不修 |
| 2026-12-15 | 实现完成，待用户看过后收尾 | 文档判断：使用指南、实现说明、术语表、README、skill 已随实现更新；没有新术语 |
| 2026-12-15 | Implemented | 用户试用后决定收尾；编号 0006，与 0007–0010 一起推送到 `main`。配套文档与术语表已随实现更新，落地时不用再补；“自动判断方向”这条后续项已由 0010 实现 |
