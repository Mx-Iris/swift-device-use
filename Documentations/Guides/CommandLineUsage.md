# device-input 与 DeviceInput 的使用

> 给有线连接的 iPhone / iPad 发触摸、键盘与硬件按键输入：命令行 `device-input` 与库 `DeviceInput`。
> 所在 target：`DeviceInput`、`DeviceInputCommand`。配套提案：[经 CoreDevice 远程 HID 控制真机输入的库与命令行](../Evolutions/draft-physical-device-input.md)。

面向调用方，包括驱动设备的 agent。内部怎么实现的见[实现说明](../Internal/CoreDeviceBinding.md)。

## 快速上手

```sh
device-input devices                      # 看哪台是 ready
device-input tap 509 818                  # 截图像素坐标
device-input button home
device-input paste "你好"
```

```swift
import DeviceInput

let session = try await InputSession(device: "JH's Test iPhone")
try await session.tap(at: .pixels(x: 509, y: 818))
```

## 核心概念

- **[远程 HID](../Glossary.md)**：Xcode 27 的 Device Hub 用鼠标键盘操控真机走的通道；本库发出的每个事件都和 Device Hub 发的一样。
- **一个会话对应一台设备**：`InputSession` 建立时解析设备、读屏幕尺寸、连上 CoreDevice，之后的调用都发给这台设备，按调用顺序依次执行。命令行每条命令建一个新会话。
- **只管输入**：截图用 `xcrun devicectl device capture screenshot` 或 `sim-use ios-device screenshot`，读界面用 `sim-use ios-device ui`。

## 调用方必须遵守的契约

**坐标按设备的原生竖屏方向计算。**
`pixels` 是全分辨率截图（828 × 1792 这类）的像素，`points` 是 UIKit 的 point，`normalized` 是 0–1 的比例，原点都在竖屏左上角。设备横屏时第一版不做换算：横屏截图里的坐标直接传进来会点错位置。超出屏幕的坐标会抛 `locationOutOfBounds`，不发任何事件。

**`type` 经过设备当前的输入法，`paste` 不经过。**
`type` / `typeText(_:)` 按美式键盘按键：中文、日文输入法下字母会变成待选拼音或假名，美式布局打不出的字符（`é`、汉字、emoji）直接抛 `unsupportedCharacter`，一个键都不发。要原样上屏用 `paste` / `paste(_:)`，代价是**覆盖设备剪贴板**，且需要输入框已获得焦点。两者不会自动互相替代。

**粘贴可能先弹出系统的粘贴确认框。**
`paste` 经 devicectl 写剪贴板，写入方是开发者剪贴板服务 `dtpasteboardd`；iOS 把 Command-V 当作“从别的 App 粘贴”，可能弹出““<App>”想从“dtpasteboardd”粘贴”的确认框，点“允许粘贴”后文字才上屏。agent 应在 `paste` 之后截图，见到确认框就用 `tap` 点“允许粘贴”（iPhone 11 上约在像素 (266, 1004)，以截图为准）；也可以在设置里把该 App 的“从其他 App 粘贴”设为允许。

**输入法正在组字时，组合键可能只确认组字。**
中文、日文输入法下打出带下划线的待选文字后，`key a --modifiers command` 这类组合键先把待选文字确认上屏，不会全选。先确认组字（或改用 `paste`），再发组合键。

**调用返回时事件已经送达，但 App 的反应未必完成。**
每个动作最后发一个 barrier（让设备先处理完之前的事件）再等 `settleDuration`（默认 100 ms），所以命令行进程发完立刻退出也不会丢输入。但页面切换动画、网络加载需要的时间不在其中：连续操作之间按需要自己等，或截图确认。

**设备必须真正可用。**
有线连接、已配对、已解锁、开发者模式开启、开发者磁盘镜像已挂载。连不上时会话建立就失败（`deviceNotConnected`）；连上了但没有远程 HID 能力（通常是锁屏或镜像没挂载）时，第一个动作报 `inputUnavailable`。`device-input devices` 标出 `ready`、`connected, no remote input`、`not connected (last via cable)`、`not connected (last via network)`。CoreDevice 会关掉空闲的连接，所以插着线的设备也常显示 not connected，输入命令会自动重连；括号里是 CoreDevice 上次连它走的方式，不代表现在有没有插线（插着线也可能走局域网）。不带 `--device` 时，在已连接或上次经数据线连接的真机里挑唯一一台，挑不到或挑出多台就报错。

**手势中途出错也会抬起手指与按键。**
某个事件发送失败时，库会补发抬起（触摸的 `end`、已按下的键与修饰键的 up），再抛出错误；屏幕上不会留下按住不放的手指或修饰键。

## 深入

- `InputSession.Configuration`：`settleDuration`（送达后的等待）、`frameInterval`（移动中的手指多久报一次位置，默认 16 ms）。
- 时长：点击按住 80 ms；长按、滑动、按键、双指手势的时长都可传；时长为零或负数是编程错误（`precondition`）。命令行里非正的 `--duration`、`--scale` 是用法错误，退出码 64。
- 双指手势：捏合时两指在过中心的水平线上；旋转时两指在中心两侧、按正角度在屏幕上顺时针转。中心离屏幕边缘太近会抛 `locationOutOfBounds`。
- 硬件按键：`home`、`lock`、`siri`、`play-pause`、`volume-up`、`volume-down`，其他按键用 `HardwareButton(consumerUsage:)` 传 HID Consumer 页用法码。
- 键盘：`KeyboardKey` 的具名键照 `XCUIKeyboardKey` 命名；`KeyModifierFlags` 有 `command`、`shift`、`option`、`control`（没有 Caps Lock，它是切换键）。
- 耗时：每条命令约 1 秒，几乎都花在建立会话（解析设备、读屏幕尺寸、连接）上；库里复用同一个 `InputSession` 时只有动作本身的时间。
- `--json`：成功 `{"ok": true, "data": {...}}`，失败 `{"ok": false, "error": {"code": "...", "message": "..."}}`，`code` 与 `DeviceInputError.Code` 同名。

## 已知限制

- 只支持真机，模拟器不在范围内（模拟器继续用 sim-use）。
- 只验证了有线连接；经 Wi‑Fi 连接的设备没有测过。
- 横屏坐标不换算，见上文契约。
- 没有 iPad 指针（触控板）、Digital Crown、iPhone Duo 铰链这类输入。
- 不带 `--device` 时，任何此刻与 CoreDevice 有连接的真机（包括经 Wi‑Fi 临时连上的另一台）都算候选，可能因此报 `multipleDevicesMatched`；脚本里最好总是写 `--device`。
- 建立会话偶尔在 devicectl 里失败，报 “The tunnel connection failed …” 或 “The device disconnected immediately after connecting”（2026-11-20 收尾验证时 9 次会话里出现 2 次，未能复现原因）。命令以 `devicectlFailed` 退出，重跑一次通常就好。
- 依赖 Xcode 安装的私有框架 CoreDevice，Xcode 升级可能让它失效，见[实现说明](../Internal/CoreDeviceBinding.md)。

## 如何验证的

- 单元测试在 `Tests/DeviceInputTests`、`Tests/DeviceInputCommandTests`：坐标换算、设备匹配、手势与按键的事件序列和时间、粘贴顺序、命令行解析与输出。用 `RecordingInputTransport` 记录事件、`ImmediateClock` 让时间立即推进，不连设备。
- 真机测试 `Tests/DeviceInputTests/OnDeviceTests.swift`：设置 `DEVICE_INPUT_TEST_DEVICE` 才运行，目前只建会话与列设备，不发输入。
- 探针在 iOS 27.2.1 的 iPhone 11 上验证过点击、滑动、Home 键与键盘输入（见配套提案的前期调研）。

## 延伸阅读

- [配套提案](../Evolutions/draft-physical-device-input.md)：为什么做、否掉了哪些方案
- [实现说明](../Internal/CoreDeviceBinding.md)：桩 XCFramework 与 CoreDevice 调用
- [术语表](../Glossary.md)
