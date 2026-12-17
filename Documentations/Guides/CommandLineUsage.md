# device-use 与 DeviceUse 的使用

> 给有线连接的 iPhone / iPad 发触摸、键盘与硬件按键输入：命令行 `device-use` 与库 `DeviceUse`。
> 所在 target：`DeviceUse`、`DeviceUseCommand`。配套提案：[经 CoreDevice 远程 HID 控制真机输入的库与命令行](../Evolutions/0001-physical-device-input.md)、[`device-input run`：一次连接连续执行多步输入](../Evolutions/0003-run-script.md)、[device-input 补齐截图、转方向、更多手势与 App 控制](../Evolutions/0004-self-contained-device-control.md)、[横屏截图上读的坐标由 device-use 自己换算](../Evolutions/0006-landscape-coordinates.md)、[发完输入顺手截图](../Evolutions/0007-screenshot-after-input.md)、[打开 URL 与卸载 App](../Evolutions/0008-open-url-and-uninstall.md)、[截图找字](../Evolutions/0009-screen-text-recognition.md)、[自动判断界面方向](../Evolutions/0010-automatic-orientation.md)、[真机走查反馈：等画面静止、截图截一块、脚本逐步截图](../Evolutions/0011-stable-screen-regions-and-step-screenshots.md)、[各条命令共用每台设备一条连接的常驻进程](../Evolutions/0012-shared-connection-daemon.md)。

面向调用方，包括驱动设备的 agent。内部怎么实现的见[实现说明](../Internal/CoreDeviceBinding.md)。

## 安装

```sh
brew install mx-iris/tap/device-use      # 升级：brew upgrade device-use
```

要 Apple Silicon 的 Mac，装好 Xcode 27 并打开过一次（它会装上 CoreDevice）。也可以在仓库里双击 `Install device-use.command` 从源码编，它把 `.build/release/device-use` 链接到 `~/.local/bin`；两种只留一种，`PATH` 里排在前面的那个生效。每个版本改了什么见 GitHub 上的 release。

## 快速上手

```sh
device-use devices                      # 看哪台是 ready
device-use tap 509 818                  # 截图像素坐标
device-use button home
device-use paste "你好"
```

```swift
import DeviceUse

let session = try await InputSession(device: "JH's Test iPhone")
try await session.tap(at: .pixels(x: 509, y: 818))
```

## 核心概念

- **[远程 HID](../Glossary.md)**：Xcode 27 的 Device Hub 用鼠标键盘操控真机走的通道；本库发出的每个事件都和 Device Hub 发的一样。
- **一个会话对应一台设备**：`InputSession` 建立时解析设备、读屏幕尺寸、连上 CoreDevice，之后的调用都发给这台设备，按调用顺序依次执行。命令行经常驻进程让各条命令共用每台设备的会话（见下文“常驻进程”），`run` 也整份脚本共用一个会话；命令自己执行（`DEVICE_USE_NO_DAEMON=1`）时每条命令建一个新会话。
- **发输入，也截图、转方向、打开 URL、装卸 App**：`screenshot` 经 `devicectl` 截下全分辨率的 PNG，它的像素就是其他命令默认用的坐标；`orientation`、`open-url`、`install`、`launch`、`terminate`、`uninstall` 也都经 `devicectl`。读不了界面层级，屏幕上有什么、点哪里都只能看截图：Xcode 读界面走的通道不对第三方程序开放（见配套提案的探针结果）。截图上的文字可以用 Mac 的 Vision 框架读出来，按文字找位置、点击、等待，见下文“截图找字”。

## 调用方必须遵守的契约

**坐标按截图上看到的方向量；命令行按界面当前的方向换算，库要调用方给出方向。**
`pixels` 是全分辨率截图（828 × 1792 这类）的像素，`points` 是 UIKit 的 point，`normalized` 是 0–1 的比例，原点都在截图的左上角。截图上怎么看到就怎么读，由 device-use 换算成原生竖屏再发。命令行不写 `--orientation` 时（默认值 `auto`）按设备显示器报告的界面方向换算，横屏截图上读的坐标照原样传即可；只有坐标来自界面转向之前截的旧图时，才写那张图的方向（如 `--orientation landscape-left`）。库里的 `ScreenLocation` 不自动判断，默认 `.portrait`，横屏要写 `orientation: .landscapeLeft`，或先读 `session.screenOrientation` 再传进去。写了与实际不符的方向会点错位置而不报错，见下文“横屏截图上的坐标自动换算”。超出屏幕的坐标会抛 `locationOutOfBounds`，不发任何事件。

**0.9.0 起，横屏时不写方向的坐标按横屏截图解释。**
以前不写 `--orientation` 一律按竖屏解释；现在界面横屏时按横屏解释，竖屏界面下行为不变。照旧传竖屏坐标的脚本（比如照 0.4.0 及以前的说明自己换算过的）要写 `--orientation portrait`。

**`type` 经过设备当前的输入法，`paste` 不经过。**
`type` / `typeText(_:)` 按美式键盘按键：中文、日文输入法下字母会变成待选拼音或假名，美式布局打不出的字符（`é`、汉字、emoji）直接抛 `unsupportedCharacter`，一个键都不发。要原样上屏用 `paste` / `paste(_:)`，代价是**覆盖设备剪贴板**，且需要输入框已获得焦点。两者不会自动互相替代。

要在拼音等输入法下打英文字母，可以临时切到英文键盘：`key space --modifiers control` 和硬件键盘上的 Control-空格一样，切到上一个用过的输入法，再按一次切回来。2026-12-16 在 iOS 27.2.1 的 iPhone 11 上实测：从「简体拼音」切到「English (US)」，屏幕中央闪过输入法列表，空格键角标由「拼」变「A」，紧接着 `type abc` 直接上屏、没有候选；再按一次切回「简体拼音」，紧接着打的 `ni` 进了候选，不用等列表消失。切之前先用 `key escape` 清掉未上屏的组字。它在最近两个输入法之间来回切、不按列表轮流，device-use 又读不到当前是哪个，所以 `type` 不会自动切换；拿不准时看截图上空格键的角标。这个快捷键要 App 处理才生效：2026-12-17 的真机验收里，设置的搜索框能切，FormMaster 输入栏（自定义的 `UITextView`）里按了没反应、角标不变。不生效时改点键盘左下角的地球键，效果相同。这样切不改设置，但当前键盘是用户的，用完切回去。

**粘贴可能先弹出系统的粘贴确认框，带 `--allow-prompt` 就自动点掉。**
`paste` 经 devicectl 写剪贴板，写入方是开发者剪贴板服务 `dtpasteboardd`；iOS 把 Command-V 当作“从别的 App 粘贴”，弹出““<App>”想从“dtpasteboardd”粘贴”的确认框，点“允许粘贴”后文字才上屏。**确认框每次粘贴都会弹，不只第一次**：文字每次都经 `dtpasteboardd` 写入，对 App 来说每次都是从别的 App 粘贴（2026-12-16 一次走查里六次 `paste` 次次都弹）。确认框弹出期间键盘会收起，点掉后再升起，跟随键盘的界面在这期间会被打乱，要在粘贴之后再检查。默认行为不变，确认框留给调用方；带 `--allow-prompt`（库里 `paste(_:options: .allowingPrompt)`）时，Command-V 之后等 0.5 秒截图识别，有一行含 `dtpasteboardd` 就认为确认框在（粘贴的文字本身含这个词时，还要看到“允许粘贴”那一行；屏幕上碰巧另有这个词时会被当成确认框，带恢复时就不恢复剪贴板），再点整行等于“允许粘贴”的那一行（认得英、简中、繁中、日、韩五种写法；按整行匹配，所以不会点到包含它的“不允许粘贴”）。输出说明遇没遇到、点没点掉：`Pasted 2 characters and allowed the paste prompt` 或 `Pasted 2 characters without a paste prompt`，`--json` 的 `data` 多一个 `pasteOutcome: {promptAppeared, promptAllowed}`。

横屏和 iPad 倒置时也能点掉：确认框在、要点“允许粘贴”时，总先读一次显示器报告的界面方向（约 0.3 秒），按它换算“允许粘贴”的位置——倒置时截图仍是竖的，光看截图横竖分不出来；截图与方向横竖对不上（界面正在转）就等 1 秒重截、重读一次。没有确认框时不读方向，不多花时间。

确认框在、却点不了时报错且什么都不点：认不出按钮文字报 `textNotFound`，多行都是按钮文字报 `multipleTextsMatched`，界面转向中、1 秒后截图仍与方向对不上报 `locationOutOfBounds`。这几种错误的说明都以 `The text was written to the pasteboard and Command-V was sent` 开头：文字已经发出，**不要重复粘贴**，自己截图点“允许粘贴”即可。

要彻底不弹，由用户在设备上把该 App 的这项设为允许：设置 › App（在设置列表靠下的位置）› <App 名> › 从其他 App 粘贴 › 允许（英文界面是 Settings › Apps › <App> › Paste from Other Apps › Allow；默认是“询问”）。2026-12-16 在 iOS 27.2.1 的 iPhone 11 上核对过这条路径。这是用户的设置，agent 只建议、不替用户改。

**要保住设备剪贴板就带 `--restore-pasteboard`。**
写入之前先用 `devicectl device pasteboard transfer from --data-policy all-resolved` 把设备剪贴板的全部项目与类型存到 Mac 上一个专用名字的剪贴板（`com.mxiris.device-use.saved-pasteboard.<UUID>`，不碰 Mac 自己的剪贴板）；粘贴后照 `--allow-prompt` 的办法认确认框，第一次没看到就再等 0.5 秒读第二次（框晚一点弹出时，写回的旧内容会在点“允许”后被粘进去），两次都没有才算没有框：没有框，或框已经被点掉，就等 0.3 秒（让 App 先读到粘贴的文字）再 `transfer to` 写回，输出加上 `and restored the pasteboard`、`pasteOutcome` 多一个 `pasteboardRestored`；最后不论成败都释放那个 Mac 剪贴板。**框还在（没写 `--allow-prompt`）就不恢复**：App 还没读剪贴板，这时写回会让它粘进旧内容。输出是 `Pasted 2 characters and left the paste prompt waiting without restoring the pasteboard`，设备剪贴板里留着粘贴的文字。两个选项一起用最省事：`paste "你好" --allow-prompt --restore-pasteboard`。写入剪贴板或发 Command-V 失败时文字没有粘出去，会先把存档写回再报错（错误码不变，说明写“Nothing was pasted, and the device pasteboard was restored”；写回也失败时说明剪贴板里可能是要粘贴的文字）。存档、读屏、写回任何一步失败，说明里都写明粘贴做到哪一步、剪贴板此刻是什么。

**原来为空的剪贴板写回成“空”。** 设备剪贴板为空时，`transfer from` 打印 “Device pasteboard is empty.”、结果里 `itemCount` 为 0，Mac 那边的专用剪贴板什么也没写；`transfer to` 遇到空的 Mac 剪贴板只打印 “Host pasteboard is empty.”、退出码 0，什么都不做，设备上留着粘贴的文字。0.10.0 照样报 `restored the pasteboard`，是 2026-12-17 真机验收发现的。现在存档时记下 `itemCount` 为 0，写回改为经 `devicectl device pasteboard copy` 写入空内容：devicectl 删不掉全部项目，剪贴板里留下一个 0 字节的文字项，粘贴出来什么都没有。输出改说 `emptied the pasteboard again`，并补一句 `It was empty before; it now holds one empty text item, the closest to empty devicectl can leave it.`，`pasteOutcome` 多一个 `pasteboardWasEmpty: true`（库里是 `PasteOutcome.pasteboardWasEmpty`）；失败时先写回的说明相应写 “emptied again, as it was before”。

**写回的内容在 App 看来仍来自 `dtpasteboardd`。** 2026-12-17 真机验收：恢复之后在设置的搜索框里手动 Command-V，照样弹出““设置”想从“dtpasteboardd”粘贴”。

**输入法正在组字时，组合键可能只确认组字。**
中文、日文输入法下打出带下划线的待选文字后，`key a --modifiers command` 这类组合键先把待选文字确认上屏，不会全选。先确认组字（或改用 `paste`），再发组合键。

**调用返回时事件已经送达，但 App 的反应未必完成。**
每个动作最后发一个 barrier（让设备先处理完之前的事件）再等 `settleDuration`（默认 100 ms），所以命令行进程发完立刻退出也不会丢输入。但页面切换动画、网络加载需要的时间不在其中：连续操作之间按需要自己等，或截图确认（命令带 `--screenshot` 就在送达后等一会儿再截，见下文“发完输入顺手截图”）。

**设备必须真正可用。**
有线连接、已配对、已解锁、开发者模式开启、开发者磁盘镜像已挂载。连不上时会话建立就失败（`deviceNotConnected`）；连上了但没有远程 HID 能力（通常是锁屏或镜像没挂载）时，第一个动作报 `inputUnavailable`。`device-use devices` 标出 `ready`、`connected, no remote input`、`not connected (last via cable)`、`not connected (last via network)`。CoreDevice 会关掉空闲的连接，所以插着线的设备也常显示 not connected，输入命令会自动重连；括号里是 CoreDevice 上次连它走的方式，不代表现在有没有插线（插着线也可能走局域网）。不带 `--device` 时，在已连接或上次经数据线连接的真机里挑唯一一台，挑不到或挑出多台就报错。

**手势中途出错也会抬起手指与按键。**
某个事件发送失败时，库会补发抬起（触摸的 `end`、已按下的键与修饰键的 up），再抛出错误；屏幕上不会留下按住不放的手指或修饰键。

## 截图

```sh
device-use screenshot /tmp/screen.png --device "Lab iPhone"
# Saved the screenshot (828 × 1792 pixels) to /tmp/screen.png on Lab iPhone.
```

```swift
let screenshot = try await session.screenshot()
try screenshot.pngRepresentation.write(to: URL(filePath: "/tmp/screen.png"))
```

**路径必填，所在文件夹必须已经存在。**
已有的文件会被覆盖；文件夹不存在，或路径为空、本身是文件夹、以 `/` 结尾，都是用法错误（退出码 64），在连接设备之前就报出，脚本里也一样。截图不发任何输入，经 `devicectl device capture screenshot` 完成，在 iPhone 11 上约 0.8 秒（命令自己建会话时再加约 1 秒，见下文“常驻进程”）。

**截图的像素就是默认坐标。**
竖屏下，PNG 里的点 (x, y) 直接交给 `tap x y`。

**`--region <x>,<y>,<width>,<height>` 只存一块。**
想细看局部时，不要把整张图缩小（在缩略图上估坐标点偏过约 100 像素），也不要用 `sips` 裁：macOS 27.2 上 `sips -c <高> <宽> --cropOffset <上> <左>` 在“起点加高度正好等于图高”时不报错、输出整张图。`screenshot --region` 截一张全分辨率图，只把这块按原始像素存下来，读图也省 token：

```sh
device-use screenshot /tmp/bottom.png --region 0,992,828,800 --device "Lab iPhone"
# Saved the region 0,992,828,800 of the screenshot (828 × 800 pixels) to /tmp/bottom.png on Lab iPhone. A pixel (x, y) in it is (x + 0, y + 992) on the screen.
```

- 四个数是截图上的整数像素：左上角的 x、y 与宽、高，x、y 不小于 0，宽高大于 0，每个数都不超过 100000；写错是用法错误（退出码 64），在连接之前报出。横屏时按横屏截图的像素给。
- 从存下的图上读到的点要加上 x、y 才是屏幕上的像素，输出里写明了怎么加；加完照常交给坐标命令（横屏照常自动换算）。
- 区域超出截图报 `locationOutOfBounds`，什么都不写；截到图才知道横竖，所以这一条在截图之后检查。
- `--json` 的结果多一个 `region: {x, y, width, height}`；横屏时照旧带横屏提示。脚本里的 `screenshot` 行同样能写。
- 库不提供公开的裁剪：裁过的图不再满足“像素就是坐标”。

**横屏截图上的坐标自动换算。**
前台 App 横屏时，截图也是横的（iPhone 11 上 1792 × 828，按用户看到的方向摆正）。从这张图上照原样读坐标、照原样传：不写 `--orientation` 时（默认 `auto`），device-use 按设备显示器报告的界面方向把它换算成原生竖屏。

```sh
device-use orientation landscape-left                  # 前台 App 转成横屏
device-use screenshot /tmp/screen.png                  # 1792 × 828，带横屏提示
device-use tap 896 66                                  # Tapped pixel (896.0, 66.0) in landscape-left
```

```swift
let orientation = try await session.screenOrientation  // .landscapeLeft
try await session.tap(at: .pixels(x: 896, y: 66, orientation: orientation))
```

屏幕原生是竖屏、截到的图却宽大于高时，`screenshot` 在结果后面加一句 `The screenshot is landscape: coordinates read off it are converted to portrait on their own; pass --orientation landscape-left or landscape-right only when the interface has turned since.`，`--json` 的结果里 `landscape` 为 `true`（竖屏为 `false`；其他命令只有带 `--screenshot` 时才有这个键），另有 `orientation`，是界面的方向（`portrait`、`landscape-left` 这类名字，只有单条 `screenshot` 命令给出）：常驻进程里截图之后读一次（约 0.3 秒，只在 `--json` 时读，读失败就不给这个键、截图照样成功）；命令自己执行时是命令开始（连接设备）时读到的，不另花时间，截图在它之后才截。转屏后约 1 秒内两者可能对不上：刚转过屏时以截图的横竖和 `landscape` 为准。带 `--screenshot` 的命令截到横屏图时同样加这句；`run` 脚本里的 `screenshot` 行和带 `--screenshot` 的行都不加。

- 方向从哪来：`devicectl device info displays` 里主显示器的 `currentOrientation`（`rot0`、`rot90`、`rot180`、`rot270`），它跟着界面转，而不是跟着设备转：不随设备转的 App 与 iPhone 桌面在设备横放时仍是 `rot0`，截图也是竖的，坐标照竖屏解释，不用管设的是什么方向。iPad 倒置且 App 跟着转时截图看起来是竖的、坐标却转了半圈，`rot180` 也会照 `portrait-upside-down` 换算（按几何推得，没有在 iPad 上核实）。
- 单条坐标命令在常驻进程里执行前读一次方向（约 0.3 秒；会话跨命令保留，建立时读到的可能已经过时），自己执行时用会话建立时读到的方向、不多花时间。`run` 脚本里每个用自动方向的坐标步骤执行前都重读一次（约 0.3 秒），脚本中途转屏（启动横屏 App、播放视频）也按当时的方向换算，见下文 `run`。
- **什么时候写具体方向**：坐标来自界面转向之前截的旧图（比如截完图后界面又转回竖屏），写那张图的方向：`portrait`、`portrait-upside-down`、`landscape-left`（顶边朝左）、`landscape-right`（顶边朝右），与 `orientation` 子命令的名字相同；写了就以写的为准、不读显示器。要传原生竖屏坐标时写 `--orientation portrait`。带坐标的八个命令（`tap`、`double-tap`、`long-press`、`swipe`、`drag`、`pinch`、`rotate`、`touch`）都有这个选项，`run` 脚本里的这些行也能写。
- `face-up`、`face-down` 说明不了屏幕朝哪边，写了是用法错误（退出码 64），在连接设备之前报出。
- 库里是 `ScreenLocation` 三个工厂方法的 `orientation:` 参数，类型 `ScreenOrientation`，默认 `.portrait`，不自动判断（它是纯值，构造时没有会话）。要按界面方向换算时读 `session.screenOrientation`（每次都问设备，约 0.3 秒）或 `session.screenOrientationAtStart`（会话建立时的值，不耗时）再传进去。
- 越界按截图那个方向的尺寸判断，横屏时 iPhone 11 上 x 到 1792、y 到 828，错误里写明方向：`pixel (2000.0, 100.0) in landscape-left is outside the 1792 × 828 pixel screen as turned in landscape-left.` `--space points` 时 point 也在转过的屏幕里量；`--space normalized` 时取横屏截图上的比例。
- 输出在非竖屏时带上方向，方向来自自动判断时也一样：`Tapped pixel (896.0, 66.0) in landscape-left`。
- 写了具体方向却写错一侧（`landscape-left` 与 `landscape-right` 互换）会点到关于屏幕中心对称的位置，不报错。

换算的原理：设竖屏尺寸为 W × H（iPhone 11 是 828 × 1792），横屏截图上的点 (X, Y) 对应的原生竖屏坐标是

| 设备方向 | 竖屏坐标 | 真机核实 |
|---|---|---|
| `landscape-left`（顶边在左、底边在右） | (W − Y, X) | 已核实 |
| `landscape-right`（顶边在右、底边在左） | (Y, H − X) | 已核实 |
| `portrait-upside-down`（iPad） | (W − X, H − Y) | 未核实：没有可用的 iPad |

这张表由屏幕几何推出，与 XCTest 换算横屏坐标的方式一致（见 0004 提案的前期调研）。2026-12-15 在 iOS 27.2.1 的 iPhone 11 上用 Safari 逐个方向核实：设 `landscape-left` 后截图为 1792 × 828 并打印横屏提示，`tap 896 66 --orientation landscape-left` 点中地址栏（进入编辑、弹出键盘）；`landscape-right` 下同样点中地址栏。改成默认自动之后，不写方向的 `tap 896 68` 在 `landscape-left` 下同样点中地址栏，见文末“如何验证的”。

显示器方向与设备方向的对应：`rot0` → `portrait`，`rot90` → `landscape-right`，`rot270` → `landscape-left`（真机核实），`rot180` → `portrait-upside-down`（推测）。

## 发完输入顺手截图：`--screenshot`

```sh
device-use tap 509 818 --device "Lab iPhone" --screenshot /tmp/screen.png
# Tapped pixel (509.0, 818.0) on Lab iPhone. Saved the screenshot (828 × 1792 pixels) to /tmp/screen.png.
device-use launch com.apple.Maps --screenshot /tmp/maps.png --screenshot-delay 2
```

**除 `devices`、`screenshot`、`run`、`find-text`、`wait-for-text`、`wait-for-stable-screen` 以外的命令都有这两个选项。**
`find-text` 只有 `--screenshot`，意思是存下它读的那张图（没有等待）；`wait-for-stable-screen` 也只有 `--screenshot`，存下最后那张已经静止的图；`wait-for-text` 两个都没有。其余的 `tap`、`double-tap`、`long-press`、`swipe`、`drag`、`pinch`、`rotate`、`touch`、`button`、`type`、`key`、`paste`、`install`、`launch`、`terminate`、`uninstall`、`open-url`、`orientation`：动作照常执行并送达后，等 `--screenshot-delay` 秒（默认 0.5），在同一个会话上截一张全分辨率 PNG 写到 `--screenshot` 给的路径，再打印结果。“操作 → 再截图”从两条命令变成一条，调用方也不用在两条之间自己 `sleep`。`launch` 的 `--` 之后都交给 App，这两个选项要写在 `--` 前面。

**路径规则与 `screenshot <path>` 相同。**
所在文件夹必须已经存在，不存在是用法错误（退出码 64），在连接设备之前就报出；路径为空、本身是文件夹或以 `/` 结尾，也是用法错误；已有的文件被覆盖。只写 `--screenshot-delay` 不写 `--screenshot`、等待时间为负数或不是有限数，也都是用法错误。`--screenshot-delay 0` 表示送达后立即截图。

**默认等 0.5 秒，加载类页面要加大。**
每个动作返回时输入已经送达，但 App 的反应未必完成（见上文契约）。0.5 秒按 UIKit 导航推入、键盘弹出这类动画的时长定；启动 App、搜索、网页加载这类要等网络或磁盘的，不要猜秒数：知道结果里会出现哪段字就用 `wait-for-text`，不知道就用 `wait-for-stable-screen` 等画面静止（见下文“等画面静止”）。`--screenshot` 本身不会等界面静止再截。

**输出在原来那句后面接一句。**
人读输出见上面的例子；截到横屏图时同样追加横屏提示（见上文“横屏截图上的坐标自动换算”）。`--json` 的 `data` 多一个 `screenshot: {path, pixelHeight, pixelWidth}` 和顶层的 `landscape`；没要截图时这两个键都不出现，输出与以前一字不差。

**动作成功、截图失败时，明说输入已经送达。**
退出码 1，标准错误上先说动作做了什么：`Error: Tapped pixel (509.0, 818.0), but the screenshot failed: <原因>`；`--json` 的错误对象多一个 `inputDelivered: true`，`code` 取截图那一步的错误码（通常是 `devicectlFailed`）。调用方据此**不要重做这个动作**，单独 `screenshot` 一次再接着走。动作本身失败时不截图，输出与不带 `--screenshot` 时相同，没有 `inputDelivered`。

**脚本里同样能写。**
`run` 的每一行都能带这两个选项，见下文“一次连接执行多步：`run`”。

**省下的主要是一轮工具调用。**
2026-12-15 在 iPhone 11 上实测：`orientation --screenshot` 一条 2.35–2.49 秒（含默认 0.5 秒等待，`--screenshot-delay 0` 时 1.81–1.89 秒），分开跑 `orientation` 与 `screenshot` 两条共 2.5–2.6 秒。对 agent 来说，少一轮“读上下文、发下一条命令”比这几百毫秒更值钱。

库没有变化：在同一个 `InputSession` 上做完动作后接着调 `screenshot()`，本来就不用再建会话。

## 截图找字

```sh
device-use find-text                               # 列出屏幕上的每一行文字与位置
# "设置"  pixel (126, 1117)  52 × 28  confidence 1.00
# Found 31 lines of text on Lab iPhone.
device-use find-text 设置 --json                    # 只列读作“设置”的行
device-use tap --text 通用                          # Tapped "通用" at pixel (190.0, 1297.0) on Lab iPhone.
device-use wait-for-text 关于本机 --timeout 5        # Found "关于本机" at pixel (…) after 1.85 seconds on Lab iPhone.
device-use wait-for-text 正在加载 --gone
```

```swift
let general = try await session.locateText("通用")
try await session.tap(at: general.location())
let about = try await session.waitForText("关于本机", timeout: .seconds(5))
try await session.waitForTextToDisappear("正在加载")
let lines = try await session.screenshot().recognizedText()   // [RecognizedText]
```

**截一张新图，用 Vision 在 Mac 上按行识别，不发任何输入。**
识别用 `.accurate` 级别，默认语言顺序 `zh-Hans`、`zh-Hant`、`ja-JP`、`ko-KR`、`en-US`；`--language <code>` 可以重复，写了就替换整个列表（排在前面的优先；Vision 不支持的代码不报错、被悄悄忽略，退回英文识别），库里是 `languages:` 参数、默认 `TextRecognitionLanguages.standard`。每行给出文字、置信度和截图上的像素矩形，按从上到下、从左到右排序；位置取整到整数像素。识别在 Mac 上做，设备上什么都不装。

**匹配：去空白、不分大小写与全半角，整行优先。**
比较前两边都去掉空白、折叠大小写与全半角（变音符不折叠）。有整行等于要找的文字的行时只取这些行；一行都没有时，取包含它的行。所以找“照片”会命中整行“照片”，而不会同时命中“处理完成后，照片将”。库里是 `Collection<RecognizedText>.matching(_:)`。

**`find-text [<text>]` 只读不点。**
不写文字时列出所有行，写了就只列命中的行（一行都没有时退出码 1、`textNotFound`；命中多行全部列出、退出码 0）。每行一条：文字、行中心的截图像素、尺寸、置信度；`--json` 时是 `texts` 数组，每项有 `text`、`centerX`、`centerY`、`width`、`height`、`confidence`。`--screenshot <path>` 同时存下所读的那张图。用途：查识别读成了什么、拿坐标给 `swipe` 之类用、点文字旁边没有字的东西（主屏幕名字上方的图标、行尾的开关）。

**`tap`、`double-tap`、`long-press` 的 `--text <text>` 点在那一行的中心。**
截图、识别、唯一命中后才发输入；`<x> <y>` 与 `--text` 二选一，都写或都不写是用法错误（退出码 64），`--text` 也不能配非像素的 `--space`，`--language` 只能配 `--text`。一行都没命中报 `textNotFound`，命中多行报 `multipleTextsMatched`，说明里逐个列出文字与坐标，两种情况都什么都不点；这时改用更长的文字，或用说明里的坐标。输出写识别到的那一行原文，如 `Tapped "通用" at pixel (190.0, 1297.0)`，只靠“包含”命中时也看得出点的是哪一行。

**`wait-for-text <text>` 等文字出现，`--gone` 等它消失。**
每隔 0.25 秒“截图 → 识别”一次，默认最多 10 秒（`--timeout <seconds>`，0 表示只读一次）。等到时输出用了多久，出现时还给出位置；超时报 `textNotFound`（`--gone` 时说明文字仍在）。出现时命中多行立刻报 `multipleTextsMatched`，再等也不会变成唯一；`--gone` 时多行命中算作仍在。**不论超时多短都至少完整读一次**，所以识别模型的冷启动不会让它还没读就超时。它是脚本步骤，`run` 里用它代替猜 `wait` 的秒数。

**横屏：`tap --text`、`find-text` 自动换算。**
文字的位置是截图上的像素，按界面方向换算成原生竖屏。这两个命令自己截图，不写 `--orientation` 时（单条命令和脚本里都一样）截图之后读一次显示器报告的方向（约 0.3 秒），与截图的横竖对照：对得上就按它换算；对不上（界面正在转，截图比方向字段晚约 1 秒跟上）就等 1 秒重新截图、重读一次，仍对不上报 `locationOutOfBounds`：`The interface is turning (the screenshot is 1792 × 828 but the display reports portrait); try again.`，什么都不点，稍后重试即可。`find-text` 在截图不是竖屏时每行多一个原生竖屏的像素（人读输出里是 `portrait pixel (702, 1665)`，`--json` 里是 `portraitCenterX`、`portraitCenterY`），不再附横屏提示。

写了具体方向就以写的为准、不读显示器；方向与截图横竖不一致时两者都报 `locationOutOfBounds`：`The screenshot is portrait (828 × 1792 pixels), but --orientation landscape-left is a landscape orientation; leave --orientation out, or pass the orientation the interface is in.`。例外是 `find-text --orientation portrait` 配横屏截图：照截图像素列出、不报错。`wait-for-text` 只报告不点击，没有 `--orientation`，位置是截图像素。

**主屏幕上的 App 名字点了没反应。**
主屏幕图标下面的名字只是标签，不是可点的控件：`tap --text 设置` 点中了“设置”二字，设置却没有打开。主屏幕上用 `launch <bundle-id>` 打开 App，或用 `find-text` 读出名字的位置后点它上方的图标。App 里的按钮、列表行、标签页、链接上的文字都能点。

**通常半秒一次，但识别模型冷启动时要半分钟左右。**
iPhone 11（828 × 1792）的一张截图识别约 0.5 秒，加上截图约 0.8 秒；命令自己建会话时再加约 1 秒。系统要重新加载识别模型时，一次识别要 27–30 秒（实验里最长约一分钟）：不只是开机后的第一次，**闲置一阵之后也会再来一次**。命令并没有卡死，给足时间等它结束。`wait-for-text` 的“至少读一次”保证超时不会被冷启动吃掉，但这一条命令会突然变慢。

**截图短边小于 1000 像素时先放大 2 倍再识别。**
@2x 机型（iPhone 11 这类）的截图上，Vision 会认错或不太确定一些短的中文标签，放大后都认对了；位置照样按原图像素给出，调用方看不出区别。@3x 机型还没有实测过是否也需要放大。

**只认文字。**
图标、颜色、图片里的内容都找不到，没有文字的目标仍要看图估坐标。很短或不常见的标签可能认错，拿不准时对照截图或先 `find-text` 看读成了什么。

## 等画面静止：`wait-for-stable-screen`

```sh
device-use tap --text "发送" --device "Lab iPhone"
device-use wait-for-stable-screen --timeout 30 --device "Lab iPhone" --screenshot /tmp/screen.png
# The screen held still for 1.0 seconds after 6.42 seconds on Lab iPhone. Saved the screenshot (828 × 1792 pixels) to /tmp/screen.png.
```

```swift
let stillScreenshot = try await session.waitForStableScreen(for: .seconds(1), timeout: .seconds(30))
```

**结果里会出现什么字事先不知道时，等[画面静止](../Glossary.md)。**
等 AI 回答、搜索结果、图片加载这类结果，`wait-for-text` 无字可等，猜一个 `wait` 秒数又不是截到加载中就是白等。`wait-for-stable-screen` 连续截图，画面连续 `--for` 秒（默认 1）没有变化就返回，说明静止了多久、总共等了多久。知道会出现哪段字时仍优先用 `wait-for-text`，它更准。不发任何输入。

**怎样算“没变”。**
每张截图都和“静止期的第一张”比，而不是和上一张比，所以缓慢的渐变也会累积成变化。比较时两张图都转成 8 位 sRGB：某个像素任一通道差超过 2 个色阶，这个像素才算变了；变了的像素超过整张截图的 0.03%（iPhone 11 上约 445 个）才算画面在变。依据是 2026-12-16 在 iPhone 11 上量到的：闪烁的光标每次变 4 × 44 像素（约 0.012%），状态栏时钟跳一位数字约 0.013%，毛玻璃区域帧与帧之间的渲染噪声不到一个色阶；这些都不算变化，新出现的一行字、转圈的加载图标都算。门槛固定，不开放成选项。

**时间。**
真机上每张截图 0.55 到 0.9 秒（看设备与 Mac 当时有多忙），两张之间至少隔 0.25 秒（截图更快时才多等）。时间都按截图开始拍的时刻算：静止期从它第一张截图开始拍时算起，某张晚 `--for` 秒以上开始拍的截图仍与第一张相同，就算静止够了，所以静止的画面要拍三张，release 版本约 1.7 到 2.7 秒返回（另加建会话约 0.6 秒）；debug 版本逐像素比较慢得多，要 3 到 5 秒，安装脚本编的是 release。`--timeout`（默认 10 秒）从命令开始算，必须不小于 `--for`，否则是用法错误；超时之前开始拍的那张截图仍会看完，所以命令最多比 `--timeout` 多一张截图的时间；两者都要是正数，最多一天。

**一直在动的无关内容用 `--region` 避开。**
视频、计时器、轮播图、动画横幅永远不会静止。`--region <x>,<y>,<width>,<height>`（截图上的像素，写法与 `screenshot --region` 相同）只比较这块区域；门槛仍按整张截图的像素数算，所以区域里的光标也不算变化。区域超出截图报 `locationOutOfBounds`。

**等不到就报 `screenNotStable`。**
超时时退出码 1，说明最后一次变化落在哪块像素里，写法与 `--region` 相同，可以直接拿来判断要避开哪里：`The screen of Lab iPhone kept changing for 3.0 seconds; the last change was inside pixels 427,357,369,714 (x, y, width, height). Watch only the region that matters, or wait longer.` 失败时不存截图。截图的尺寸变了（界面转向）也算变化，静止期重新开始。

**`--screenshot <path>` 存下最后那张已经静止的图**，规则同 `screenshot <path>`，省掉紧接着的一次截图；`--json` 的结果多一个 `screenshot` 记录。脚本里可以作为一步，失败就让脚本停下。

**它骗得过的情形。**
加载图标停了而内容还没到、或者内容在一次长于 `--for` 的停顿之后才出现时，它会早早返回。要紧的结果还是看截图核对，有字可等时用 `wait-for-text`。

## 设备方向

```sh
device-use orientation                    # The orientation is face up on Lab iPhone.
device-use orientation landscape-left     # 让设备报告横屏
device-use orientation portrait           # 用完改回竖屏
```

```swift
let current = try await session.orientation
try await session.setOrientation(.landscapeLeft)
```

**设置的是设备报告的方向，不是坐标系。**
`orientation <value>` 经 `devicectl device orientation set` 让设备报告这个方向，跟随设备方向的 App 会转过去；之后读到的都是设置的值，直到再次设置。iPhone 的桌面本身不转横屏，所以在桌面上设置横屏，屏幕和截图都不变。坐标怎么换算看的是界面的方向（显示器报告的 `currentOrientation`），不是这里设置的设备方向：App 跟着转了，坐标就按横屏换算；桌面这类不转的界面仍按竖屏，见上文“横屏截图上的坐标自动换算”。

**取值用连字符**：`portrait`、`portrait-upside-down`、`landscape-left`、`landscape-right`、`face-up`、`face-down`；库里是 `DeviceOrientation` 的同名 case（`landscapeLeft` 等），与 `devicectl` 的写法相同。不带参数时只读不改。

**用完改回去。**
设备会一直报告设置的方向，用完请设回 `portrait`，别给设备的主人留下一个“转不回来”的设备。读、写方向在 iPhone 11 上各约 0.3 秒，都不发触摸或按键。

## 安装、启动、结束、卸载 App

```sh
device-use install Build/Products/Debug-iphoneos/MyApp.app
device-use launch com.example.MyApp --terminate-existing --environment DEBUG_MODE=1 -- --reset-state
device-use terminate com.example.MyApp
device-use uninstall com.example.MyApp
```

```swift
let bundleIdentifier = try await session.installApplication(at: URL(filePath: "Build/Products/Debug-iphoneos/MyApp.app"))
let processIdentifier = try await session.launchApplication(
    bundleIdentifier: bundleIdentifier, arguments: ["--reset-state"], environment: ["DEBUG_MODE": "1"], terminatingExisting: true)
let wasRunning = try await session.terminateApplication(bundleIdentifier: bundleIdentifier)
try await session.uninstallApplication(bundleIdentifier: bundleIdentifier)
```

**`install` 只装已经构建好的 `.app`，不编译。**
给出为这台设备构建、签过名的 `.app` 文件夹（例如 Xcode 的 `Debug-iphoneos` 产物）。返回的 bundle ID 读自这个文件夹里的 `Info.plist`；路径不存在、不以 `.app` 结尾、`Info.plist` 里没有 `CFBundleIdentifier`，命令行在连接设备之前就报用法错误（退出码 64），库抛 `applicationNotFound`。设备上已有同一个 App 时会被替换。

**`launch` 默认把 App 调到前台，`--` 之后的词都交给 App。**
`--device` 等 `device-use` 自己的选项要写在 `--` 前面。App 已经在运行时，不加 `--terminate-existing` 只是把它调到前台，启动参数和环境变量不会生效；要让它们生效，加上 `--terminate-existing` 先结束再启动。`--environment name=value` 可以重复，同名的以后一个为准；等号左边为空是用法错误。设备上没有这个 App 时报 `applicationNotFound`；其他启动失败（比如设备锁屏）原样报 `devicectlFailed`。

**`terminate` 对 App 的进程发 SIGTERM，没在运行不算错。**
它按 App 安装位置找出所有可执行文件在这个 App 包里的进程（包括 App 的扩展），逐个结束；一个都没有就输出 “was not running”、退出码 0，所以重复执行不会失败。设备上没有这个 App 时报 `applicationNotFound`。

**`uninstall` 连同数据删掉 App，没有确认步骤。**
先用与 `terminate` 相同的查询确认装了这个 App，没装报 `applicationNotFound`；装了就经 `devicectl device uninstall app` 删除，输出 `Uninstalled <bundle-id>`。App 的数据随之删除、无法找回，命令不会先问一句，所以确认由调用方负责：agent 只在用户要求时卸载（比如要测首次启动的引导页、权限弹窗），不要拿它处理“App 表现不对”。bundle ID 为空或只有空白是用法错误（退出码 64），在连接设备之前报出。

四个命令都经 `devicectl`，不发触摸或按键，都能写进 `run` 脚本。

## 打开 URL

```sh
device-use open-url https://www.apple.com/cn/ --screenshot /tmp/screen.png --screenshot-delay 2
device-use open-url maps://
device-use open-url myapp://orders/42
```

```swift
try await session.open(URL(string: "myapp://orders/42")!)
```

**用默认处理这个 URL 的 App 打开，并把它带到前台。**
网页在默认浏览器里打开，自定义 scheme 与 universal link 在注册了它的 App 里打开。经 `devicectl device process openURL`，不发触摸或按键，成功输出 `Opened <url>`。要到网页或 App 里的某个深层页面时，App 支持深链（deep link，用 URL 直接打开 App 内某个页面）就用它，一条命令就到，不必从首页逐级“截图 → 算坐标 → 点”。

**URL 必须带 scheme。**
`device-use open-url apple.com` 是用法错误（退出码 64），在连接设备之前报出：`Error: "apple.com" has no scheme; write the full URL, such as https://apple.com.` 脚本里同样在检查阶段报出。

**没有 App 处理这个 URL 时报 `devicectlFailed`。**
说明里带上 devicectl 的原文，例如 iPhone 11 上 `open-url nosuchscheme://x` 报 `Unable to determine the default application for the specified URL.`（CoreDeviceError 10007）。设备锁屏等其他失败也原样报 `devicectlFailed`。这类失败重试没有用，先检查 scheme 写得对不对、对应的 App 装了没有。

**命令返回时 App 未必已经加载好页面。**
命令在 `devicectl` 报告打开成功后就返回，不等页面加载完；网页、要联网的页面要多等一会儿，带 `--screenshot` 时加大 `--screenshot-delay`。

不支持 `devicectl` 的 `--no-activate`、`--terminate-existing`、`--display`：打开 URL 就是为了看到它。

## 双击、拖动与关键帧触摸

```sh
device-use double-tap 414 896                               # 例如放大地图
device-use drag 700 600 700 1200 --hold 0.5 --duration 1    # 列表重排、拖放
device-use touch 300,900+528,900 0.5 380,900+448,900 0.2    # 两指任意轨迹
```

```swift
try await session.doubleTap(at: .pixels(x: 414, y: 896))
try await session.press(at: .pixels(x: 700, y: 600), forDuration: .milliseconds(500), thenDragTo: .pixels(x: 700, y: 1200))
try await session.touch(through: [
    TouchKeyframe(.pixels(x: 300, y: 900), .pixels(x: 528, y: 900), duration: .milliseconds(500)),
    TouchKeyframe(.pixels(x: 380, y: 900), .pixels(x: 448, y: 900), duration: .milliseconds(200)),
])
```

**双击是两次各按住 50 ms 的触摸，两次按下相隔 150 ms。**
时间与 Xcode 的设备交互相同。用两条 `tap` 代替不可靠：分成两条命令时两次点按之间隔着一整条命令（常驻进程里约 0.5 秒，自己建会话时约 1.5 秒），写进 `run` 时两步之间隔着 barrier 和稳定时间。

**`drag` 先按住不动，再不抬手地移到终点。**
按住期间（`--hold`，默认 0.5 秒）手指不动，让 App 先把它识别为长按、拿起列表行或图标；按住结束时在起点报告一次位置，然后在 `--duration`（默认 1 秒）内逐帧移到终点再抬起。默认值与 Xcode 相同。只想滚动就用 `swipe`，它一落下就开始移动。

**`touch` 的[关键帧](../Glossary.md)与时长交替出现，每帧的手指数相同，最多两根。**
关键帧写成 `x,y`（一指）或 `x,y+x,y`（两指），中间不留空格；每个关键帧后面的秒数，是手指移到下一帧所用的时间，最后一帧后面的秒数是抬起前停留的时间，可以为 0（时长为 0 的段直接跳到下一帧）。手指在相邻两帧之间走直线，每 16 ms 报告一次位置。参数格式不对、手指数不一致都是用法错误（退出码 64），在连接设备之前就报出；库里的 `touch(through:)` 把它们当作编程错误（`precondition`）。远程 HID 一次只能报告两根手指，所以不支持三指以上，也不支持在一段触摸里中途增减手指。

## 一次连接执行多步：`run`

事先知道的固定几步（点输入框 → 打字 → 回车 → 等跳转 → 翻页）写成一份[输入脚本](../Glossary.md)交给 `device-use run`：整份脚本先检查再发送，在一个会话上连着执行，哪一步失败就停在哪一步。单独执行的命令经常驻进程也共用连接（见“常驻进程”），`run` 省下的是每步一次经 shell 的往返：

```sh
device-use run --device "Lab iPhone" <<'EOF'
# Search for a city in Maps
tap 414 120
type "San Francisco"
key return
wait 1.5
swipe 414 1500 414 600      # scroll the results
EOF
```

```text
line 2: Tapped pixel (414.0, 120.0)
line 3: Typed 13 characters
line 4: Pressed key return
line 5: Waited 1.5 seconds
line 6: Swiped from pixel (414.0, 1500.0) to pixel (414.0, 600.0)
Ran 5 steps on Lab iPhone.
```

脚本从文件读（`device-use run steps.txt`），不给路径或写 `-` 时从标准输入读。

**等界面用 `wait-for-text`，点有字的目标用 `tap --text`。**
上面的 `wait 1.5` 是猜的：网络慢时不够，快时白等。下一屏有已知的文字时，让脚本等到它出现再走，出不来就在那一行停下（退出码 1、`textNotFound`）：

```sh
device-use run --device "Lab iPhone" <<'EOF'
launch com.apple.Preferences --terminate-existing
wait-for-text 通用 --timeout 5
tap --text 通用
wait-for-text 关于本机 --timeout 5
button home
EOF
```

这五行在 iPhone 11 上 6.9 秒跑完，输出里有 `Tapped "通用" at pixel (190.0, 1297.0)` 与 `Found "关于本机" at pixel (…) after 1.85 seconds`。

**每行的写法与同名子命令完全相同，只是不写 `device-use`。**
除 `devices`、`run` 以外的子命令都能作步骤：`tap`、`double-tap`、`long-press`、`swipe`、`drag`、`pinch`、`rotate`、`touch`、`button`、`type`、`key`、`paste`、`screenshot`、`install`、`launch`、`terminate`、`uninstall`、`open-url`、`orientation`、`find-text`、`wait-for-text`，参数、选项与默认值都与子命令一致（包括 `--screenshot` 与 `--screenshot-delay`）；另有只在脚本里有的 `wait <seconds>`，暂停给定秒数、不发输入，用来等没有文字可等的动画或加载。

**拆词照 shell，但不做任何展开。**
空格与制表符分词；带空格的文字用引号括起来。单引号里原样保留；双引号里只有 `\"` 与 `\\` 是转义，`\n` 不是换行（与在 shell 里给 `device-use type` 传参一样），要换行用 `key return`。引号外的反斜杠让下一个字符成为普通字符。不在引号里、位于词首的 `#` 起到行尾是注释。没有变量、通配符、命令替换和续行。

**`--device`、`--json` 写在 `run` 上，对整份脚本生效。**
脚本行里不能写 `--device`、`--json`，也不能用 `--stdin`（标准输入可能正是脚本本身）；`devices`、`run`、`help` 不是步骤。写了会作为用法错误报出。

**先检查整份脚本，再连接。**
任何一行有错（引号没闭合、未知步骤、参数不对、`--screenshot` 的文件夹不存在、上一条里禁止的写法），或脚本里没有步骤、文件读不到，都以退出码 64 报出 `line N: …`，此时还没连设备，一个输入都没发。

**遇到第一个失败的步骤就停下。**
后面的步骤不再发送，退出码 1。不带 `--json` 时，标准输出上已经打印了完成的那几步，标准错误上是 `Error: line N: <message> (M of K steps ran.)`。失败的手势照样会抬起手指与按键（见上文契约）。连接本身失败时，输出与单条命令完全相同。

**每一步返回时输入已经送达，但界面未必已经变好。**
和单条命令一样，每步以 barrier 加稳定时间结束，下一步开始时上一步已经送达；页面切换、网络加载要自己等，有文字可等时用 `wait-for-text`，否则写 `wait`。脚本没有条件判断：`wait-for-text`、`tap --text` 能等界面、点屏幕上有的字，但某一步失败整份脚本就停。要看结果才能决定下一步时（可能弹也可能不弹的对话框、事先不知道内容的列表），把脚本分成几段，每段最后一行带 `--screenshot`。脚本里的 `paste` 带上 `--allow-prompt`；不带时放在最后一行。

**脚本中途转屏，坐标按当时的方向换算。**
整份脚本共用一个会话，界面可能在两步之间转向（`orientation landscape-left`、启动横屏 App、播放视频）。所以每个不写 `--orientation` 的坐标步骤执行前都重读一次显示器的方向，每步多约 0.3 秒；写了具体方向的行、不带坐标的步骤（`key`、`wait`、`launch`、`screenshot` 等）不读。`tap --text`、`find-text` 与单条命令一样在截图后读方向。要省这 0.3 秒，就在确定方向的行上写具体方向。

```sh
device-use run --device "Lab iPhone" <<'EOF'
orientation landscape-left
tap 896 68                  # landscape-left, read before this line
orientation portrait
tap 411 1680                # portrait again
EOF
```

**`--json` 在结束时输出一个信封。**
成功：`{"data": {"device": …, "steps": [{"action", "detail", "line"}, …]}, "ok": true}`，带了 `--screenshot` 的步骤多一个 `screenshot: {path, pixelHeight, pixelWidth}`，人读输出那一行也接上 `Saved the screenshot …`（脚本里不加横屏提示，也没有 `landscape`）。某一步失败：`{"error": {"code", "completedSteps", "line", "message"}, "ok": false}`，`line` 是失败的那一行，`completedSteps` 是之前完成的步数。连接失败时没有这两个键，与单条命令相同。

**脚本里只有截图失败时，那一行的输入已经送达。**
与“遇到第一个失败的步骤就停”一致，这一行不计入 `completedSteps`，但说明里写 `<动作>, but the screenshot failed: …`，`--json` 的错误对象带 `inputDelivered: true`。重新开始时从下一行接着走，不要重发这一行。

**`--screenshot-each <folder>` 在每一步之后留一张截图。**
脚本中途界面变了，后面的步骤会接着错，事后也看不出是哪一步：一次走查里，按钮从 ✓ 变成了返回键，照坐标点下去弹出了“放弃编辑”，而这一步本身是成功的。带上这个选项，除 `wait` 以外的每一步结束后都在文件夹里存一张 `line-<N>.png`，N 是脚本行号，按最后一个步骤行号的位数补零（14 行的脚本写 `line-03.png`），按名字排就是执行顺序；同名文件被覆盖。那一行自己存了整张截图的（发输入的步骤带的 `--screenshot`、不带 `--region` 的 `screenshot`、带 `--screenshot` 的 `find-text` 与 `wait-for-stable-screen`），把那张复制过去，不再截第二次；其余发输入的步骤等 0.5 秒（同 `--screenshot-delay` 的默认值）再截，只读屏幕的步骤（`screenshot`、`find-text`、`wait-for-text`、`wait-for-stable-screen`）立刻截。每步多约 0.55 秒截图，发输入的步骤再多 0.5 秒。人读输出那一行末尾多一句 `Saved the step screenshot to …/line-03.png`，`--json` 的每个步骤多一个 `stepScreenshot` 记录。逐步截图本身失败时，按那一步失败处理：退出码 1，说明里写那一步已经做了什么（`…, but the screenshot failed: …`），不计入 `completedSteps`；那一步发过输入的带 `inputDelivered: true`，只读屏幕的步骤不带。文件夹必须已经存在，否则是用法错误，在连接之前报出。

**`--screenshot-on-failure <path>` 在失败时补拍一张。**
某一步失败时立刻截一张存到这个路径（规则同 `screenshot <path>`）。只给了 `--screenshot-each` 时，失败截图写进同一个文件夹，名为 `line-<N>-failed.png`；两个都给时只写 `--screenshot-on-failure` 的路径。失败信息末尾多一句 `Saved a screenshot taken after the failure to <path>.`，`--json` 的错误对象多一个 `failureScreenshot` 记录；失败截图本身也失败时改成一句 `The screenshot after the failure failed too: <原因>`，错误码和退出码仍是那一步的。连接设备就失败的，不截图。

**只在某个界面上才对的坐标点击，前面加一行检查。**
坐标点在哪里就点哪里，界面变了也照点，脚本还会接着走。在这类点击前加一行 `wait-for-text "<能证明界面没变的字>" --timeout 0`（截图上看到的标题或标签）：它只读一次屏幕，字不在就以 `textNotFound` 停下脚本。能用 `tap --text` 的地方本身就有这个效果。

## 常驻进程

0.11.0 起，除 `devices`、`daemon` 以外的命令都交给一个[常驻进程](../Glossary.md)执行：第一条这样的命令把它拉起来，它为每台设备保持一条连接，后面的命令不再各自建会话。

**为什么**：建会话约 1 秒（查设备列表、读屏幕尺寸、连 CoreDevice），每种输入第一次用时还要先等 0.5 秒；设备上的 `dtuhidd` 又每个会话漏一条连接，命令一多触控就失效（见下文“触控报成功却没反应”）。共用连接后，单条 `tap` 的耗时中位数从 1.34 秒降到 0.54 秒，300 条单独的命令只开了 2 个会话（2026-12-17，iPhone 11，iOS 27.2.1）。

**调用方看到的**：

- 输出、退出码和写出的文件与命令自己执行时一样。相对路径按执行命令的 shell 的当前目录解析；`--stdin` 与 `run -` 读的是这条命令的标准输入，客户端读完后一并发过去。
- 第一条命令约 2 秒（拉起、连接、第一种输入前的 0.5 秒）。之后不读屏幕的命令约 0.25 秒（`button home` 实测 0.26 秒）；坐标命令不写 `--orientation` 时每次读一次界面方向（约 0.3 秒；会话跨命令保留，建立时读到的方向可能已经过时），所以 `tap` 约 0.5 秒。发输入的命令最多每 30 秒多花约 0.4 秒核对 `dtuhidd`。
- 同一台设备上的命令按到达顺序一条一条执行（`--settle-duration` 不同也一样），不同设备上的可以同时执行。
- 拉不起来、连不上，或 10 秒内没有接手（被 SIGSTOP、卡死）时，命令在自己的进程里照旧执行，并在标准错误上写一行 `device-use: the background process is unavailable (<原因>); running this command on its own.`。环境变量 `DEVICE_USE_NO_DAEMON` 设为非空且不是 `0` 时，每条命令都自己执行。
- 常驻进程在执行中途退出（崩溃、被 `daemon stop` 或 `kill`）时，命令报 `resultUnknown`、退出码 1：不知道输入有没有送到，先截图再决定，不要盲目重发。还没开始执行的命令（在排队，或常驻进程正在退出）不会这样，由客户端自己执行；常驻进程开始执行前会先告诉客户端，两种情况由此区分。命令自己执行时不会有这个错误。

**生命周期**：

- 每个 `device-use` 可执行文件（按版本、解析符号链接后的路径与修改时间区分）各有一个。重新编译或安装后，下一条命令拉起新的，旧的空闲 10 分钟后自己退出。
- 最后一条命令结束 10 分钟后退出；正在执行的命令和打开着的连接都算活动。
- 连接失效时退出：命令因丢连接失败（`coreDeviceFailed`、`deviceNotConnected`、`inputUnavailable`）时，照常答完这一条再退出；发输入之前发现 `dtuhidd` 的进程号变了（最多每 30 秒核对一次），这一条拒收、由客户端自己执行，常驻进程等别的设备上正在执行的命令做完（最多 10 分钟）后退出；这期间它的主 socket 已经让给下一个常驻进程，`daemon status` 照样列出它并注明 `exiting once its commands end`，`daemon stop` 也照样能停它。之后同一台设备的请求也拒收，下一条命令拉起新的常驻进程。CoreDevice 把每种能力的连接缓存到进程结束，失效的连接在进程里换不掉，见实现说明。
- 拔插数据线不用处理：隧道迁到网络上，连接照常可用（实测拔线 13 秒）。
- 常驻进程的工作目录是 `/`，不占住执行第一条命令时所在的卷。
- 文件放在 `/tmp/device-use-<uid>/`（权限 0700）：`<摘要>.sock`、`.pid`、`.lock`、`.log`，正在收尾的旧进程另有 `<摘要>.<进程号>.draining.sock`。这个目录是符号链接或属于别的用户时拒绝使用，命令自己执行。

**管理命令**：

- `device-use daemon status [--json]` 列出本用户正在运行的常驻进程，每个一行：进程号、版本、可执行文件、运行多久、空闲多久或正在执行几条命令、持有连接的设备。没有时输出 `No background process is running.`。`--json` 给 `processes` 数组，日期是 ISO 8601。2 秒内不应答的（被 SIGSTOP、卡死）不列出。
- `device-use daemon stop [--all] [--json]` 停掉这个可执行文件的常驻进程（`--all`：全部），正在执行的命令被取消（报 `resultUnknown`）。输出 `Stopped the background process <pid>.`；5 秒后进程仍在（命令不响应取消，例如 `devicectl` 安装）就强行结束，输出 `Killed the background process <pid>: it had not ended 5 seconds after it was asked to stop.`；没有时同样是 `No background process is running.`。`--json` 给 `stopped` 数组，每项有 `processIdentifier` 与 `killed`。

自己结束过 `dtuhidd` 或重启过设备，下一条命令之前先 `device-use daemon stop`：常驻进程要到下一次核对（最多 30 秒后）才发现，在那之前发的触摸会被丢掉、不报错。

## 深入

- `InputSession.Configuration`：`settleDuration`（送达后的等待）、`frameInterval`（移动中的手指多久报一次位置，默认 16 ms）。
- 时长：点击按住 80 ms，双击每次按住 50 ms；长按、滑动、拖动、关键帧、按键、双指手势的时长都可传；时长为零或负数是编程错误（`precondition`）。命令行里非正的 `--duration`、`--scale` 是用法错误，退出码 64；各处秒数（`--duration`、`--hold`、`--screenshot-delay`、`wait`、关键帧时长）超过 86400（一天）也是用法错误，在连接设备之前报出。数值选项后面紧跟的负数按这个选项的值读：`rotate --radians -0.5` 逆时针转，`--duration -1` 报 `--duration must be a positive number of seconds …`。0.10.0 把负数当成另一个选项，报 `Missing value for '--radians <radians>'`，逆时针只能写成 `--radians=-0.5`。
- 双指手势：捏合时两指在过中心的水平线上；旋转时两指在中心两侧、按正角度在屏幕上顺时针转。中心离屏幕边缘太近会抛 `locationOutOfBounds`。
- 硬件按键：`home`、`lock`、`siri`、`play-pause`、`volume-up`、`volume-down`，其他按键用 `HardwareButton(consumerUsage:)` 传 HID Consumer 页用法码。
- 键盘：`KeyboardKey` 的具名键照 `XCUIKeyboardKey` 命名；`KeyModifierFlags` 有 `command`、`shift`、`option`、`control`（没有 Caps Lock，它是切换键）。
- 耗时：建立会话（解析设备、读屏幕尺寸、连接）约 1 秒；会话里第一次用到触摸、键盘、硬件按键中的每一种时，再先等 0.5 秒（下一条）。常驻进程里的会话跨命令保留，这些只在第一条命令付一次，之后的耗时见“常驻进程”；命令自己执行时每条都付，单条发输入的命令约 1.5 秒。`run` 与库里复用同一个 `InputSession` 时，每种输入只等一次，之后每步只有动作本身加 100 ms 稳定时间。
- 每种输入第一次用时先等 0.5 秒：设备上的远程 HID 服务 `dtuhidd` 每建一个能力连接就新建一组虚拟 HID 服务，要等系统接管后才把事件送出去，连接先断就丢掉排队的事件、不报错；接管还会随着连接次数变慢（见下文“触控报成功却没反应”）。0.10.0 只在第二种、第三种输入时等，第一种不等。调用方不用做任何事。
- `--json`：成功 `{"ok": true, "data": {...}}`，失败 `{"ok": false, "error": {"code": "...", "message": "..."}}`，`code` 与 `DeviceUseError.Code` 同名。用法错误不论有没有 `--json` 都是标准错误上的一段文字，退出码 64。
- 第一个词不是子命令时（拼错了，或 PATH 上是缺这个子命令的旧版），报 `Unknown subcommand '<词>'; the subcommands are …`，退出码 64。没有这条检查时 ArgumentParser 只报后面第一个不认识的选项（`Unknown option '--device'`），容易误以为是参数写错了。`device-use --version` 看装的是哪一版。
- 读界面方向的耗时：每次 `devicectl device info displays` 约 0.3 秒。单条坐标命令在常驻进程里每次读一次（会话跨命令保留，建立时的值可能已经过时），自己执行时用会话建立时读到的值、不多花；`run` 里每个自动方向的坐标步骤、`tap --text` 与 `find-text`（不写方向时）各读一次，转屏中重试时再加 1 秒等待和一次截图、一次读取；`paste --allow-prompt` 只在看到确认框、要点“允许”时读一次（竖的截图也读，这样 iPad 倒置也能点对），没有确认框时不读。
- 截图找字的耗时：每读一次屏约 0.5 秒识别加约 0.8 秒截图，冷启动时 27–30 秒，见上文“截图找字”。`paste --allow-prompt` 多读一次屏，带 `--restore-pasteboard` 时没看到确认框还要隔 0.5 秒再读一次；`--restore-pasteboard` 另调两次 `devicectl`（存档与写回）。
- 耗时：`install`、`launch`、`open-url` 各调一次 `devicectl`；`terminate` 调两次查询（App 列表约 0.7 秒、进程列表约 0.4 秒）再逐个结束进程；`uninstall` 先查一次 App 列表再卸载。

## 触控报成功却没反应

**症状**：`tap`、`swipe`、`drag`、`touch` 都报成功（`--json` 是 `"ok": true`，退出码 0），画面却不变；`button home`、截图、读方向照常。换 App、换新连接、双指触摸都一样，拔插数据线无效。失效前的一段时间里，点击偶尔要点第二下才生效。2026-12-17 的真机验收（iPhone 11，iOS 27.2.1，device-use 0.10.0）一天里遇到两次，每次都在几百条命令之后。

**原因**：设备上的远程 HID 服务 `dtuhidd` 每建一次会话，就向系统的事件服务 `backboardd` 开一条管理连接，会话结束时不关（设备日志里重启后新增 113 条、移除 0 条）。`backboardd` 每加一个服务都要通知所有这些连接，所以新会话的虚拟触控屏被接管得越来越慢：`dtuhidd` 刚启动时约 36 ms，约 110 次会话后约 152 ms，每多一条约 1 ms。接管之前发的事件在 `dtuhidd` 里排队，会话先结束就被丢弃。单条点按命令的会话约 145 ms，延迟一超过它，每次点按都丢。每次会话按固定顺序建五个服务（按键、`avpCustom`、键盘、触控屏、手势），触控屏排第四，所以触摸先失效、键盘随后、按键最晚。

**device-use 的做法**：0.10.1 起，每种输入第一次用时先等 0.5 秒再发，延迟在约 450 次会话之内不影响送达和手势的节奏；超过之后事件仍会排队，等接管后一次送出，手势会走样，再往后又会丢。泄漏本身改不了，会话越多越慢。0.11.0 起各条命令经[常驻进程](#常驻进程)共用每台设备一条连接，整个工作过程只开两三个会话（300 条单独的 `tap` 开了 2 个），泄漏不再随命令数累积；命令自己执行（`DEVICE_USE_NO_DAEMON=1`）和库里每次新建 `InputSession` 时仍各开一个。

**恢复**：不用重启设备。结束 `dtuhidd`，设备在下一次连接时自动重新拉起它，泄漏随之清零（2026-12-17 实测：结束后第一次点按就打开了 Safari）。它也会结束 Xcode Device Hub 与这台设备的会话：

```bash
devicectl_path=/Library/Developer/PrivateFrameworks/CoreDevice.framework/Versions/A/Resources/bin/devicectl
"$devicectl_path" device info processes --device <udid> | grep dtuhidd   # 路径前面的数字是 pid
"$devicectl_path" device process signal --device <udid> --pid <pid> --signal SIGTERM
while "$devicectl_path" device info processes --device <udid> | grep -q "^<pid> .*dtuhidd"; do sleep 1; done   # 等旧进程退出
```

旧的 `dtuhidd` 收到 SIGTERM 后还会再跑一两秒，这期间连上它的命令照样报成功、输入却丢了（2026-12-17 实测：SIGTERM 后约 3 秒的一次点按没生效），所以先等它的进程号从列表里消失。之后执行 `device-use daemon stop`：常驻进程的连接随旧的 `dtuhidd` 一起失效，它最多 30 秒才核对一次。重启设备同样有效，之后同样先 `daemon stop`。

## 已知限制

- 只支持真机，模拟器不在范围内（模拟器继续用 sim-use）。
- 只验证了有线连接；经 Wi‑Fi 连接的设备没有测过。常驻进程里拔线 13 秒后连接迁到网络上照常可用，更久的断开没测过。
- 常驻进程最多每 30 秒核对一次 `dtuhidd`：两次核对之间 `dtuhidd` 重启（被结束、设备重启）后发的触摸会被丢掉、不报错。
- 命令行按显示器报告的界面方向换算坐标；坐标来自界面转向之前的旧截图时，要调用方自己写那张图的方向，写错不报错。库的 `ScreenLocation` 不自动判断。`portrait-upside-down` 的换算与 `rot180` 的对应都没有在 iPad 上核实。
- 转屏后约 1 秒内，截图可能还没跟上显示器的方向：`tap --text`、`find-text`、`paste --allow-prompt` 会等 1 秒重试一次，仍对不上就报 `locationOutOfBounds`；坐标命令不截图、不对照，界面刚转完就用旧截图上的坐标会按新方向换算。
- `install` 还没有在真机上装过 App 来核实；`uninstall` 也还没有在真机上卸载过 App，删除这一步是按 `devicectl` 的帮助写的（没装时报 `applicationNotFound` 已在真机上核实）；对已在运行的 App 再 `launch`（不带 `--terminate-existing`）的表现也没核实，是按 `devicectl` 的帮助写的。
- 没有 iPad 指针（触控板）、Digital Crown、iPhone Duo 铰链这类输入。
- 截图找字只认文字，找不到图标；主屏幕图标下的 App 名字点了没反应，要用 `launch` 或点图标。多处命中时没有按序号挑选的选项，改用更长的文字或坐标。
- 识别模型冷启动（开机后第一次，以及闲置一阵之后）时一次识别要 27–30 秒，单条命令会突然变慢。
- 识别只在 @2x 的 iPhone 11 上实测过；@3x 机型是否也要放大没有核实。
- `paste --restore-pasteboard` 只在真机上用文字内容核实过：图片等非文字内容、多个项目、机密类型（密码）能否完整存档并写回，都没有核实。写回的内容来源会变成 `dtpasteboardd`，用户之后再粘贴时会再弹确认框；原来为空的剪贴板写回后留着一个空的文字项，不是真正的空。
- `paste --restore-pasteboard` 不带 `--allow-prompt` 时，确认框还在就不恢复，设备剪贴板里留着粘贴的文字。
- `paste --allow-prompt` 在 Command-V 之后 0.5 秒读屏；带 `--restore-pasteboard` 时第一次没看到框，再隔 0.5 秒读第二次。只带 `--allow-prompt` 时，比第一次读屏更晚弹出的框会被当作没有；带 `--restore-pasteboard` 时，晚于第二次读屏（Command-V 之后约 1 秒加两次读屏的耗时）才弹出的框仍会漏判，这时剪贴板已经写回，用户点“允许”会粘进原来的内容。
- 不带 `--device` 时，任何此刻与 CoreDevice 有连接的真机（包括经 Wi‑Fi 临时连上的另一台）都算候选，可能因此报 `multipleDevicesMatched`；脚本里最好总是写 `--device`。
- 建立会话偶尔在 devicectl 里失败，报 “The tunnel connection failed …” 或 “The device disconnected immediately after connecting”（2026-11-20 收尾验证时 9 次会话里出现 2 次，未能复现原因）。命令以 `devicectlFailed` 退出，重跑一次通常就好。
- 依赖 Xcode 安装的私有框架 CoreDevice，Xcode 升级可能让它失效，见[实现说明](../Internal/CoreDeviceBinding.md)。
- `wait-for-stable-screen` 看不出“加载完了”，只看得出“一段时间没变”：加载图标停了而内容未到、或内容在一次长于 `--for` 的停顿后才出现时会早早返回；小于整屏 0.03% 的变化（比如要等的地方只多出一两个字）也看不出来。两道门槛只在 @2x 的 iPhone 11 上量过。
- 粘贴确认框每次粘贴都弹，只有用户在设置里把该 App 的“从其他 App 粘贴”设为允许才不弹。
- Control-空格切换输入法只在 iPhone 11（iOS 27.2.1，简体拼音与 English (US)）上试过；装了三种以上输入法时切到哪一个，没有核实。有的 App 的自定义文本视图不响应这个快捷键，只能点地球键。
- 远程 HID 服务 `dtuhidd` 的泄漏是系统的问题，device-use 只能推迟它：每次会话的每种输入都留下一条连接，累计几百次后触摸又会丢，要重启 `dtuhidd` 或设备，见下文“触控报成功却没反应”。

## 如何验证的

- 单元测试在 `Tests/DeviceUseTests`、`Tests/DeviceUseCommandTests`：坐标换算（含四个方向、三种单位的横屏换算与越界）、`--orientation` 的解析与拒收平放、横屏截图的提示、设备匹配、手势（含双击、拖动、关键帧）与按键的事件序列和时间、`touch` 参数的解析与报错、粘贴顺序、命令行解析与输出，以及 `run` 的拆词、解析、按序执行、失败即停与两种输出。用 `RecordingInputTransport` 记录事件、`ImmediateClock` 让时间立即推进，不连设备。
- 真机测试 `Tests/DeviceUseTests/OnDeviceTests.swift`：设置 `DEVICE_USE_TEST_DEVICE` 才运行，建会话、列设备、截图（核对尺寸等于屏幕尺寸）、读方向，都不发输入。
- 方向在 iPhone 11 上用 `devicectl` 设过横屏再改回竖屏，读回的值与设置的一致。
- 横屏坐标在 iPhone 11 的 Safari 里核实了 `landscape-left` 与 `landscape-right`：从横屏截图读的坐标带 `--orientation` 点中地址栏（见上文换算的原理）。
- 自动判断界面方向：`ScreenLocationTests`、`InputSessionScreenTests` 核对四个角度与方向的对应、其他角度没有方向、会话建立时的值不调 `devicectl`、每次读取都问 `devicectl`；`CommandLineParsingTests`、`InputStepTests` 核对 `--orientation` 默认 `auto`、具体方向优先、平放仍是用法错误，会话报 `rot270` 时 `tap 896 66` 落在原生竖屏 (762, 896)；`ScriptRunnerTests` 核对脚本在两步之间把角度从 0 改成 270 时第二步按横屏换算，写了具体方向的行与 `key`、`wait` 不读；`TextCommandTests`、`InputSessionPasteTests`、`ScreenshotCommandTests` 核对横屏下 `tap --text`、`find-text` 自动换算，横竖对不上时等 1 秒重试一次再报错，横屏确认框读方向后被点掉，新横屏提示与 JSON 的 `orientation`；`ScriptRunnerTests` 的 `scriptScreenshotStepReadsNoOrientation` 核对脚本里的 `screenshot` 行不读方向；`InputSessionPasteTests` 的 `upsideDownPastePromptIsAllowed` 核对竖的截图、显示器报 `rot180` 时“允许”点在转了半圈的位置，`noPromptReadsNoOrientation` 核对没有确认框时不读方向。
- 2026-12-15 在 iOS 27.2.1 的 iPhone 11 上用 Safari 核实自动方向：`landscape-left` 下不写方向的 `tap 896 68` 输出 `Tapped pixel (896.0, 68.0) in landscape-left`，地址栏进入编辑；一份 16 步的脚本里切到 `landscape-right` 后 `tap 896 68` 与 `tap --text apple.com.cn` 都点中，切回 `portrait` 后 `tap 411 1680` 点中（三张截图里都出现完整网址），整份脚本 19.7 秒；最后设回竖屏、回到主屏幕。地址栏进入编辑后按 Esc 退不出来，要结束 Safari。
- 提案前期的小实验（同一台 iPhone 11）：`devicectl device orientation set` 返回后约 0.6 秒的第一次读取，显示器的 `currentOrientation` 已是目标值（`landscapeLeft` → `rot270`、`landscapeRight` → `rot90`、`portrait` → `rot0`）；截图比它慢，切回竖屏后立刻截的图仍是 1792 × 828，约 1 秒时截的都已跟上。每读一次约 0.3 秒。
- 新手势与 App 控制在同一台 iPhone 11 的地图 App 里逐步截图确认：`launch` 打开地图并返回 pid，`double-tap` 放大，两指 `touch` 缩小，`drag` 拖动地图，`terminate` 结束地图回到桌面（见配套提案的“真机输入验证”）。
- `open-url` 在 iOS 27.2.1 的 iPhone 11 上核实：`open-url https://www.apple.com/cn/` 带 `--screenshot --screenshot-delay 2`，截图里 Safari 打开了 apple.com.cn；`open-url maps://` 把地图带到前台；`open-url nosuchscheme://x` 退出码 1、报 `devicectlFailed` 并带上 devicectl 的原文。`uninstall com.example.not-installed` 退出码 1、报 `applicationNotFound`。单元测试覆盖两者传给 `devicectl` 的参数、没装、失败透传、URL 的 scheme 校验与脚本步骤。
- 探针在 iOS 27.2.1 的 iPhone 11 上验证过点击、滑动、Home 键与键盘输入（见配套提案的前期调研）。
- `--screenshot` 的单元测试在 `InputStepTests`、`RunCommandTests`、`CommandLineParsingTests`：截图在等待之后、文件写对、文件夹缺失在连接前报出、JSON 只在要了截图时多键、截图失败时带 `inputDelivered`、脚本步骤带截图，以及十八个命令都有这个选项。真机（iPhone 11，只读方向、不发触摸）上 `orientation --screenshot` 存下 828 × 1792 的 PNG，两行带 `--screenshot` 的脚本加 `--json` 两步各带 `screenshot`。
- 截图找字：`TextRecognitionTests` 用 CoreText 现画的中英文图片核对识别、像素坐标、放大后换回原图、排序与匹配规则（不提交真机截图）；`InputSessionTextTests` 用识别器替身核对唯一命中、未找到、多处命中、等出现与消失、零超时也读一次；`TextCommandTests` 核对 `find-text`、`tap --text`、`wait-for-text` 的输出、二选一校验、横屏换算与拒收、脚本步骤。2026-12-15 在 iOS 27.2.1 的 iPhone 11 上：主屏幕 `find-text` 读出 31 行、18 个 App 名字都在；设置 App 里五行脚本 `launch` → `wait-for-text 通用` → `tap --text 通用` → `wait-for-text 关于本机` → `button home` 退出码 0。`tap --text 设置`（主屏幕上的名字）没有打开设置，见已知限制。
- 粘贴的两个选项：`InputSessionPasteTests`、`InputSessionPasteboardRestoreTests` 核对五种语言的按钮、只点整行“允许粘贴”、认不出按钮时说明文字已发出、存档在任何输入之前、写回在点允许之后、框还在时不写回、确认框在第二次读屏才出现时照样认出、写入或 Command-V 失败时先写回再报错、各种失败下都释放 Mac 剪贴板。真机（iPhone 11、Safari 地址栏）上先用 `devicectl` 放入标记文字，`paste "你好" --allow-prompt --restore-pasteboard` 遇到并点掉确认框、地址栏是“你好”，之后读回标记文字、类型不变；只写 `--restore-pasteboard` 时输出说明没有恢复、剪贴板里是粘贴的文字。
- `run` 在同一台 iPhone 11 上验证过：只用触摸的五步脚本 3.0 秒（分五条命令 5.6 秒）；Home、Esc 之后的滑动，滑动之后的 Home，闲置 30 秒后的滑动都送达（见 `run` 提案的决策日志）。
- 截一块、等画面静止与逐步截图：`ScreenshotPixelsTests` 用代码现画的 16 位 PNG 核对两道门槛、区域、变化范围、裁剪（含起点加高度正好等于图高）与越界；`InputSessionStableScreenTests` 用按顺序返回截图的替身核对静止、先变后静、光标大小的变化、24 与 25 个像素的门槛、慢渐变、超时报错、区域与转向；`WaitForStableScreenCommandTests`、`ScreenshotCommandTests`、`RunCommandTests` 核对参数、输出、JSON、逐步截图的命名、复制与延迟、失败截图。2026-12-16 在 iOS 27.2.1 的 iPhone 11 上：`screenshot --region 0,992,828,800` 存下 828 × 800 的 16 位 PNG；静止的主屏幕上 `wait-for-stable-screen` 拍三张后返回（当时每张截图 0.85–0.92 秒，共 2.73 秒），Safari 地址栏光标闪烁时 1.96 秒返回；时钟 App 秒表走着时 `--timeout 3` 报 `screenNotStable`，范围 `419,357,378,714` 框住跳动的数字，加 `--region` 避开后 1.87 秒返回；打开网页后 4.84 秒返回、截图是渲染完的页面；四行脚本带 `--screenshot-each` 留下 `line-1.png` 到 `line-4.png`，失败的脚本带 `--screenshot-on-failure` 存下失败截图。

## 延伸阅读

- [配套提案](../Evolutions/0001-physical-device-input.md)：为什么做、否掉了哪些方案
- [`run` 的提案](../Evolutions/0003-run-script.md)：为什么先做批处理而不是常驻进程、脚本格式怎么定的
- [横屏坐标的提案](../Evolutions/0006-landscape-coordinates.md)：换算怎么定的，以及当初为什么先让调用方显式给出方向
- [自动判断界面方向的提案](../Evolutions/0010-automatic-orientation.md)：为什么方向取显示器的 `currentOrientation` 而不是设备方向、脚本里为什么每步重读、转屏中为什么等 1 秒重试、库为什么仍要显式方向
- [顺手截图的提案](../Evolutions/0007-screenshot-after-input.md)：为什么默认等 0.5 秒、截图失败为什么要说输入已送达
- [打开 URL 与卸载的提案](../Evolutions/0008-open-url-and-uninstall.md)：为什么包装 `devicectl` 的现成命令、为什么卸载不加确认
- [截图找字的提案](../Evolutions/0009-screen-text-recognition.md)：为什么用 Vision、默认语言顺序与放大怎么定的、多处命中为什么报错、恢复剪贴板为什么走 `devicectl` 而不是私有接口
- [等画面静止、截一块、逐步截图的提案](../Evolutions/0011-stable-screen-regions-and-step-screenshots.md)：一次真机走查的六条反馈、两道门槛怎么量出来的、为什么拼音输入法只写文档
- [实现说明](../Internal/CoreDeviceBinding.md)：桩 XCFramework 与 CoreDevice 调用
- [术语表](../Glossary.md)
