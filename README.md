# swift-device-use

Send touch, keyboard and hardware-button input to a physical iPhone or iPad from a Mac, take its screenshots, set its orientation, open URLs on it and install, launch, end or remove its apps — from Swift with the `DeviceUse` library, or from a shell with the `device-use` command.

Input travels over CoreDevice's remote HID channel, the same one Xcode 27's Device Hub uses when you drive a connected device with the mouse and keyboard. Nothing is installed on the device and no entitlements are needed.

```sh
device-use tap 509 818                         # pixel coordinates from a screenshot
device-use swipe 700 900 100 900               # page sideways
device-use button home
device-use paste "こんにちは"                    # exact text, whatever the input method
device-use key v --modifiers command           # a keyboard shortcut
```

`device-use screenshot <path>` saves a full-resolution PNG whose pixels are the coordinates the input commands take. Any input command can save one right after its input, over the same connection: `device-use tap 509 818 --screenshot /tmp/screen.png`.

## Requirements

- An Apple silicon Mac with Xcode 27 installed and launched once. Xcode installs the private CoreDevice framework this package uses at `/Library/Developer/PrivateFrameworks/CoreDevice.framework`.
- An iPhone or iPad connected by cable, paired with the Mac, unlocked, with Developer Mode on and the developer disk image mounted (Xcode or Device Hub mounts it when the device connects). Tested with iOS 27.2.1.

`device-use devices` shows whether each device is ready.

## Install

Double-click `Install device-use.command`. It builds a release binary and links it into `~/.local/bin`. To do the same by hand:

```sh
swift build -c release
ln -sf "$PWD/.build/release/device-use" ~/.local/bin/device-use
```

The link points at the build in this checkout, so pulling new code changes nothing until you build again: run the installer again after every pull. `device-use --version` shows which version is installed; the agent plugin needs 0.7.0 or later.

Up to 0.3.0 the package was `swift-device-input` and the command `device-input`. After switching, delete the old link with `rm ~/.local/bin/device-input`.

## Command line

```text
device-use devices [--json]
device-use tap (<x> <y> | --text <text>) [--space pixels|points|normalized] [--orientation portrait|portrait-upside-down|landscape-left|landscape-right]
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
device-use screenshot <path>
device-use orientation [portrait|portrait-upside-down|landscape-left|landscape-right|face-up|face-down]
device-use install <app-bundle>
device-use launch <bundle-id> [--terminate-existing] [--environment <name=value> ...] [-- <argument> ...]
device-use terminate <bundle-id>
device-use uninstall <bundle-id>
device-use open-url <url>
device-use find-text [<text>] [--orientation <orientation>] [--language <code> ...] [--screenshot <path>]
device-use wait-for-text <text> [--timeout <seconds>] [--gone] [--language <code> ...]
device-use run [<script> | -] [--device <id>] [--json]
```

Every input command also takes `--device <name|UDID|ECID|serial|identifier>` (optional when exactly one device is connected) and `--json`. Every one except `devices`, `screenshot` and `run` also takes `--screenshot <path> [--screenshot-delay <seconds>]`.

- **Coordinates** are pixels of a full-resolution screenshot by default, measured from the top-left corner of the screen as the screenshot shows it. `--space points` takes UIKit points; `--space normalized` takes fractions from 0 to 1. While an app is in landscape its screenshot is landscape too: pass the orientation the device was in, such as `--orientation landscape-left`, and the coordinates are converted to the native portrait orientation. `screenshot` says so when it saves a landscape picture. Every command that takes coordinates, and each such line in a `run` script, takes `--orientation`.
- **`drag` holds before it moves**, 0.5 seconds by default, so an app picks the item up (reordering a list, moving an icon); `swipe` starts moving at once.
- **`touch` moves one or two fingers through keyframes**: `x,y` or `x,y+x,y`, each followed by the seconds until the next keyframe, or for the last one until the fingers lift. `touch 300,900+528,900 0.5 380,900+448,900 0` pinches two fingers in over half a second. Every keyframe places the same number of fingers.
- **`orientation <value>`** makes the device report that orientation, so apps that follow it rotate; without a value it prints the current one. Set it back to `portrait` when done. It does not change how coordinates are read; `--orientation` on the coordinate commands does.
- **`install`** takes a `.app` built and signed for the device; it does not build. **`launch`** brings a running app to the foreground; add `--terminate-existing` for a fresh start with new arguments or environment. **`terminate`** ends the app's processes and succeeds when it was not running. **`uninstall`** removes an installed app together with its data, without asking for confirmation.
- **`open-url`** opens a URL with the app registered for its scheme and brings that app to the foreground: a web page, a custom-scheme deep link such as `myapp://orders/42`, or a universal link. Write the URL with its scheme; `open-url apple.com` is a usage error. A deep link reaches a screen inside an app in one command instead of a tap per level.
- **`type` presses keys of a US keyboard.** The device runs them through its active input method, so with a Chinese or Japanese keyboard active the letters become candidates. Use `paste` for exact text or for characters a US keyboard cannot type. `paste` replaces the device's pasteboard.
- **Each command returns once the device has the input**, so commands can be chained in a script without sleeps for delivery (the app may still need time to animate).
- **`--screenshot <path>` looks at the result in the same command.** After the input was delivered, the command waits `--screenshot-delay` seconds (0.5 by default; raise it for screens that load) and saves a full-resolution screenshot under the rules of `screenshot <path>`: the folder must exist, checked before connecting, and an existing file is replaced. If only the screenshot fails, the command exits with status 1 and says the input was delivered (`"inputDelivered": true` with `--json`), so do not send it again. `run` script lines take the option too.
- With `--json`, output is `{"ok": true, "data": {...}}` or `{"ok": false, "error": {"code": "...", "message": "..."}}`. Exit status is 0 on success, 64 for usage errors and 1 for every other failure.

### Several steps over one connection

Each command connects to the device on its own, which takes about a second. `run` reads a script, one step per line written like a subcommand without the `device-use` prefix, and sends it all over one connection. `wait <seconds>` pauses between steps.

```sh
device-use run --device "My iPhone" <<'EOF'
tap 414 120              # the search field
type "San Francisco"
key return
wait 1.5
swipe 414 1500 414 600
EOF
```

The whole script is checked before anything is sent, and the run stops at the first step that fails, naming its line. Words split like a shell without expansions, and `#` starts a comment.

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

The repository is also a plugin marketplace for Claude Code and Codex. Its `device-use` plugin teaches coding agents to drive a physical device with the command line: the screenshot, coordinates, input, screenshot loop, coordinate spaces, `type` versus `paste`, and what each error means.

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

If you installed the plugin under its old name, remove it and its marketplace first: `/plugin uninstall device-input@swift-device-input` and `/plugin marketplace remove swift-device-input` in Claude Code, or `codex plugin remove device-input@swift-device-input` and `codex plugin marketplace remove swift-device-input` for Codex.

## How it works and what can break

CoreDevice is a private Swift framework that ships without a module, so the package carries a stub of it in `Frameworks/CoreDevice.xcframework`: a hand-written `.swiftinterface` that declares only the dozen APIs used, and a text-based stub of the framework's exports. Builds link against the stub; at run time the binary loads the real framework from its absolute install name. Device lookup, screen size, the pasteboard, screenshots, orientation, URLs and apps go through `devicectl`'s versioned JSON output instead of private API.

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
