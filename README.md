# swift-device-use

Send touch, keyboard and hardware-button input to a physical iPhone or iPad from a Mac, take its screenshots and read the text on them, set its orientation, open URLs on it and install, launch, end or remove its apps — from Swift with the `DeviceUse` library, or from a shell with the `device-use` command.

Input travels over CoreDevice's remote HID channel, the same one Xcode 27's Device Hub uses when you drive a connected device with the mouse and keyboard. Nothing is installed on the device and no entitlements are needed.

```sh
device-use tap 509 818                         # pixel coordinates from a screenshot
device-use tap --text "General"                # or the text on screen
device-use swipe 700 900 100 900               # page sideways
device-use button home
device-use paste "こんにちは" --allow-prompt     # exact text, whatever the input method
device-use wait-for-text "Done" --timeout 5    # until the screen shows it
device-use key v --modifiers command           # a keyboard shortcut
```

`device-use screenshot <path>` saves a full-resolution PNG whose pixels are the coordinates the input commands take. Any input command can save one right after its input, over the same connection: `device-use tap 509 818 --screenshot /tmp/screen.png`.

## Requirements

- An Apple silicon Mac with Xcode 27 installed and launched once. Xcode installs the private CoreDevice framework this package uses at `/Library/Developer/PrivateFrameworks/CoreDevice.framework`.
- An iPhone or iPad connected by cable, paired with the Mac, unlocked, with Developer Mode on and the developer disk image mounted (Xcode or Device Hub mounts it when the device connects). Tested with iOS 27.2.1.

`device-use devices` shows whether each device is ready.

## Install

With [Homebrew](https://brew.sh):

```sh
brew install mx-iris/tap/device-use
```

Upgrade with `brew upgrade device-use`. Each [release](https://github.com/Mx-Iris/swift-device-use/releases) lists what changed.

To build from source instead, double-click `Install device-use.command`. It builds a release binary and links it into `~/.local/bin`. To do the same by hand:

```sh
swift build -c release
ln -sf "$PWD/.build/release/device-use" ~/.local/bin/device-use
```

The link points at the build in this checkout, so pulling new code changes nothing until you build again: run the installer again after every pull. Keep one of the two installations: whichever comes first on your `PATH` runs. `device-use --version` shows which version is installed; the agent plugin needs 0.11.0 or later.

Up to 0.3.0 the package was `swift-device-input` and the command `device-input`. After switching, delete the old link with `rm ~/.local/bin/device-input`.

## Command line

```text
device-use devices [--json]
device-use tap (<x> <y> | --text <text>) [--space pixels|points|normalized] [--orientation auto|portrait|portrait-upside-down|landscape-left|landscape-right]
device-use double-tap (<x> <y> | --text <text>)
device-use long-press (<x> <y> | --text <text>) [--duration <seconds>]
device-use swipe <from-x> <from-y> <to-x> <to-y> [--duration <seconds>]
device-use drag <from-x> <from-y> <to-x> <to-y> [--hold <seconds>] [--duration <seconds>]
device-use pinch <x> <y> --scale <factor> [--duration <seconds>]
device-use rotate <x> <y> --radians <angle> [--duration <seconds>]
device-use touch <keyframe> <seconds> [<keyframe> <seconds> ...]
device-use button home|lock|siri|play-pause|volume-up|volume-down [--duration <seconds>]
device-use type <text> | --stdin
device-use key <key> [--modifiers command,shift,option,control]
device-use paste (<text> | --stdin) [--allow-prompt] [--restore-pasteboard]
device-use screenshot <path> [--region <x,y,width,height>]
device-use orientation [portrait|portrait-upside-down|landscape-left|landscape-right|face-up|face-down]
device-use install <app-bundle>
device-use launch <bundle-id> [--terminate-existing] [--environment <name=value> ...] [-- <argument> ...]
device-use terminate <bundle-id>
device-use uninstall <bundle-id>
device-use open-url <url>
device-use find-text [<text>] [--orientation <orientation>] [--language <code> ...] [--screenshot <path>]
device-use wait-for-text <text> [--timeout <seconds>] [--gone] [--language <code> ...]
device-use wait-for-stable-screen [--for <seconds>] [--timeout <seconds>] [--region <x,y,width,height>] [--screenshot <path>]
device-use daemon status [--json] | stop [--all] [--json]
device-use run [<script> | -] [--device <id>] [--json] [--screenshot-each <folder>] [--screenshot-on-failure <path>]
```

Every input command also takes `--device <name|UDID|ECID|serial|identifier>` (optional when exactly one device is connected) and `--json`. Every one except `devices`, `screenshot`, `find-text`, `wait-for-text`, `wait-for-stable-screen` and `run` also takes `--screenshot <path> [--screenshot-delay <seconds>]`.

- **Coordinates** are pixels of a full-resolution screenshot by default, measured from the top-left corner of the screen as the screenshot shows it. `--space points` takes UIKit points; `--space normalized` takes fractions from 0 to 1. While an app is in landscape its screenshot is landscape too, and coordinates read off it are passed as they are: by default (`--orientation auto`) they are converted to the native portrait orientation in the orientation the device's display reports for the interface. In a `run` script, each coordinate step reads that orientation again just before it acts (about 0.3 seconds), so a script that turns the interface midway stays right. Name an orientation, such as `--orientation landscape-left`, only for coordinates read off an older screenshot taken before the interface turned. Since 0.9.0, coordinates without `--orientation` follow a landscape interface; pass `--orientation portrait` to keep giving native portrait coordinates.
- **`drag` holds before it moves**, 0.5 seconds by default, so an app picks the item up (reordering a list, moving an icon); `swipe` starts moving at once.
- **`touch` moves one or two fingers through keyframes**: `x,y` or `x,y+x,y`, each followed by the seconds until the next keyframe, or for the last one until the fingers lift. `touch 300,900+528,900 0.5 380,900+448,900 0` pinches two fingers in over half a second. Every keyframe places the same number of fingers.
- **`orientation <value>`** makes the device report that orientation, so apps that follow it rotate; without a value it prints the current one. Set it back to `portrait` when done. Coordinates follow the interface, not this setting: once the foreground app has turned, they are read in landscape; on the iPhone home screen, which does not turn, they stay portrait.
- **`install`** takes a `.app` built and signed for the device; it does not build. **`launch`** brings a running app to the foreground; add `--terminate-existing` for a fresh start with new arguments or environment. **`terminate`** ends the app's processes and succeeds when it was not running. **`uninstall`** removes an installed app together with its data, without asking for confirmation.
- **`open-url`** opens a URL with the app registered for its scheme and brings that app to the foreground: a web page, a custom-scheme deep link such as `myapp://orders/42`, or a universal link. Write the URL with its scheme; `open-url apple.com` is a usage error. A deep link reaches a screen inside an app in one command instead of a tap per level.
- **Text on the screen** is read off a new screenshot with the Mac's Vision framework (Chinese, Japanese, Korean and English by default; `--language` changes the list). `find-text` lists each line with the pixel at its middle and sends no input; `tap --text "Settings"` (also `double-tap`, `long-press`) touches the middle of the one line that reads it; `wait-for-text` waits until a text appears, or with `--gone` until it goes away, 10 seconds by default. Whitespace, letter case and character width are ignored, and a line equal to the text wins over lines that only contain it. No match fails with `textNotFound`, several with `multipleTextsMatched`, and nothing is touched. A reading takes about half a second, but up to about a minute when macOS loads its recognition model: after the Mac starts, and again after a while without recognition. App names under home screen icons do not respond to taps; use `launch` there.
- **`wait-for-stable-screen` waits until the screen stops changing**: until it has held still for `--for` seconds (1 by default), within `--timeout` (10). Use it for results whose text you cannot know in advance, such as an answer loading. A change counts when more than 0.03% of the screenshot's pixels change, so a blinking text cursor, the status bar clock and the shimmer of translucent materials do not; `--region <x,y,width,height>` watches only part of the screen, to ignore a video or a timer. A screen that keeps changing fails with `screenNotStable`, naming where it last changed.
- **`screenshot <path> --region <x,y,width,height>`** saves one part of the screenshot at full resolution, in the screenshot's pixels; add x and y to a pixel read off it to get the pixel on the screen. A region reaching past the screenshot fails with `locationOutOfBounds`.
- **`type` presses keys of a US keyboard.** The device runs them through its active input method, so with a Chinese or Japanese keyboard active the letters become candidates; `key space --modifiers control` switches to the previous input method (for example English) and back, as Control-Space does on a hardware keyboard. Use `paste` for exact text or for characters a US keyboard cannot type. `paste` replaces the device's pasteboard, and an app asks, on every paste, whether it may paste from “dtpasteboardd” unless the user allowed pasting from other apps in Settings › Apps › the app: `--allow-prompt` reads the screen after pasting and taps Allow Paste when that prompt is there, and `--restore-pasteboard` saves the device's pasteboard to a private Mac pasteboard first and writes it back once the paste went through (not while the prompt still waits for Allow). Restoring has been checked with text only.
- **Each command returns once the device has the input**, so commands can be chained in a script without sleeps for delivery (the app may still need time to animate; `wait-for-text` waits for it).
- **`--screenshot <path>` looks at the result in the same command.** After the input was delivered, the command waits `--screenshot-delay` seconds (0.5 by default; raise it for screens that load) and saves a full-resolution screenshot under the rules of `screenshot <path>`: the folder must exist, checked before connecting, and an existing file is replaced. If only the screenshot fails, the command exits with status 1 and says the input was delivered (`"inputDelivered": true` with `--json`), so do not send it again. `run` script lines take the option too.
- With `--json`, output is `{"ok": true, "data": {...}}` or `{"ok": false, "error": {"code": "...", "message": "..."}}`. Exit status is 0 on success, 64 for usage errors and 1 for every other failure.

### The background process

Every command but `devices` and `daemon` runs in a background process that the first of them starts, and that keeps one connection to each device open between commands. Connecting takes about a second and the device's remote input service keeps a little state from every connection it served, so sharing one keeps commands fast (a `tap` takes about half a second) and the device from slowing down over a long session. The process exits ten minutes after its last command, and when a device connection goes bad; the next command starts a new one. Each `device-use` executable has its own, so a rebuilt binary does not talk to an old process.

Output, exit status, relative paths and standard input are the same as when a command runs on its own. When no background process can be used, the command runs in its own process and says so on standard error; `DEVICE_USE_NO_DAEMON=1` makes every command do that. `device-use daemon status` lists the running ones and `device-use daemon stop` stops this executable's one (`--all`: every one). If a background process ends in the middle of a command, the command fails with `resultUnknown`: whether its input arrived is not known.

### Several steps over one connection

`run` reads a script, one step per line written like a subcommand without the `device-use` prefix, and sends it all over one connection, back to back. `wait-for-text` waits for a screen to show up; `wait <seconds>` pauses for a fixed time.

```sh
device-use run --device "My iPhone" <<'EOF'
launch com.apple.Preferences --terminate-existing
wait-for-text General --timeout 5
tap --text General
wait-for-text About --timeout 5
tap 414 120              # coordinates still work for anything without text
EOF
```

The whole script is checked before anything is sent, and the run stops at the first step that fails, naming its line. Words split like a shell without expansions, and `#` starts a comment. `--screenshot-each <folder>` saves a screenshot after every step but `wait` as `line-<N>.png`, and `--screenshot-on-failure <path>` saves one right after a step that fails, so a run can be checked afterwards.

## Library

```swift
import DeviceUse

let session = try await InputSession(device: "My iPhone")
try await session.press(.home)
try await session.tap(at: .pixels(x: 509, y: 818))
try await session.swipe(from: .normalized(x: 0.85, y: 0.5), to: .normalized(x: 0.15, y: 0.5))
try await session.doubleTap(at: .pixels(x: 414, y: 896))
try await session.press(at: .pixels(x: 700, y: 600), forDuration: .milliseconds(500), thenDragTo: .pixels(x: 700, y: 1200))
try await session.typeKey(.return)
let screenshot = try await session.screenshot()   // screenshot.pngRepresentation is the PNG

// Locations default to portrait; for a landscape screenshot, give the orientation the interface is in
let orientation = try await session.screenOrientation   // read from the device's display
try await session.tap(at: .pixels(x: 896, y: 66, orientation: orientation))

let general = try await session.waitForText("General", timeout: .seconds(5))
try await session.tap(at: general.location())
let settled = try await session.waitForStableScreen(for: .seconds(1), timeout: .seconds(30))   // the last, still screenshot
try await session.paste("你好", options: [.allowingPrompt, .restoringPasteboard])

do {
    try await session.typeText("naïve")
} catch DeviceUseError.Code.unsupportedCharacter {
    try await session.paste("naïve")
}
```

Add the package to `Package.swift`:

```swift
.package(url: "https://github.com/Mx-Iris/swift-device-use", branch: "main"),
```

## Agent plugin

The repository is also a plugin marketplace for Claude Code and Codex. Its `device-use` plugin teaches coding agents to drive a physical device with the command line: the screenshot, coordinates, input, screenshot loop, tapping and waiting for text on screen, coordinate spaces, `type` versus `paste`, and what each error means.

In a Claude Code session:

```text
/plugin marketplace add Mx-Iris/swift-device-use
/plugin install device-use@swift-device-use
```

In a terminal, for Codex:

```sh
codex plugin marketplace add Mx-Iris/swift-device-use
codex plugin add device-use@swift-device-use
```

The repository is private, so installing needs git access to it.

Neither tool refreshes a plugin from another marketplace on its own, so an installed plugin can fall behind the command line it teaches; the skill notices when `device-use --version` is newer than the version it describes. To update, in a terminal:

```sh
claude plugin marketplace update swift-device-use    # Claude Code; start a new session afterwards
claude plugin update device-use@swift-device-use
codex plugin marketplace upgrade swift-device-use    # Codex
codex plugin add device-use@swift-device-use
```

If you installed the plugin under its old name, remove it and its marketplace first: `/plugin uninstall device-input@swift-device-input` and `/plugin marketplace remove swift-device-input` in Claude Code, or `codex plugin remove device-input@swift-device-input` and `codex plugin marketplace remove swift-device-input` for Codex.

## How it works and what can break

CoreDevice is a private Swift framework that ships without a module, so the package carries a stub of it in `Frameworks/CoreDevice.xcframework`: a hand-written `.swiftinterface` that declares only the dozen APIs used, and a text-based stub of the framework's exports. Builds link against the stub; at run time the binary loads the real framework from its absolute install name. Device lookup, screen size, the pasteboard, screenshots, orientation, URLs and apps go through `devicectl`'s versioned JSON output instead of private API, and text is recognized on the Mac with Vision.

Because the API is private, an Xcode update can rename or remove what the stub declares; a binary built against a missing symbol then fails at launch with a dyld error rather than misbehaving. After updating Xcode, run:

```sh
Scripts/GenerateCoreDeviceStub.sh verify     # every symbol the package needs is still exported
Scripts/GenerateCoreDeviceStub.sh generate   # regenerate the stub from the installed framework, then verify
```

## Tests

```sh
swift test
DEVICE_USE_TEST_DEVICE="My iPhone" swift test --filter OnDeviceTests   # against a real device
```
