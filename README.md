# swift-device-input

Send touch, keyboard and hardware-button input to a physical iPhone or iPad from a Mac, take its screenshots, set its orientation and install, launch or end its apps — from Swift with the `DeviceInput` library, or from a shell with the `device-input` command.

Input travels over CoreDevice's remote HID channel, the same one Xcode 27's Device Hub uses when you drive a connected device with the mouse and keyboard. Nothing is installed on the device and no entitlements are needed.

```sh
device-input tap 509 818                         # pixel coordinates from a screenshot
device-input swipe 700 900 100 900               # page sideways
device-input button home
device-input paste "こんにちは"                    # exact text, whatever the input method
device-input key v --modifiers command           # a keyboard shortcut
```

`device-input screenshot <path>` saves a full-resolution PNG whose pixels are the coordinates the input commands take.

## Requirements

- An Apple silicon Mac with Xcode 27 installed and launched once. Xcode installs the private CoreDevice framework this package uses at `/Library/Developer/PrivateFrameworks/CoreDevice.framework`.
- An iPhone or iPad connected by cable, paired with the Mac, unlocked, with Developer Mode on and the developer disk image mounted (Xcode or Device Hub mounts it when the device connects). Tested with iOS 27.2.1.

`device-input devices` shows whether each device is ready.

## Install

Double-click `Install device-input.command`. It builds a release binary and links it into `~/.local/bin`. To do the same by hand:

```sh
swift build -c release
ln -sf "$PWD/.build/release/device-input" ~/.local/bin/device-input
```

The link points at the build in this checkout, so pulling new code changes nothing until you build again: run the installer again after every pull. `device-input --version` shows which version is installed; the agent plugin needs 0.3.0 or later.

## Command line

```text
device-input devices [--json]
device-input tap <x> <y> [--space pixels|points|normalized]
device-input double-tap <x> <y>
device-input long-press <x> <y> [--duration <seconds>]
device-input swipe <from-x> <from-y> <to-x> <to-y> [--duration <seconds>]
device-input drag <from-x> <from-y> <to-x> <to-y> [--hold <seconds>] [--duration <seconds>]
device-input pinch <x> <y> --scale <factor> [--duration <seconds>]
device-input rotate <x> <y> --radians <angle> [--duration <seconds>]
device-input touch <keyframe> <seconds> [<keyframe> <seconds> ...]
device-input button home|lock|siri|play-pause|volume-up|volume-down [--duration <seconds>]
device-input type <text> | --stdin
device-input key <key> [--modifiers command,shift,option,control]
device-input paste <text> | --stdin
device-input screenshot <path>
device-input orientation [portrait|portrait-upside-down|landscape-left|landscape-right|face-up|face-down]
device-input install <app-bundle>
device-input launch <bundle-id> [--terminate-existing] [--environment <name=value> ...] [-- <argument> ...]
device-input terminate <bundle-id>
device-input run [<script> | -] [--device <id>] [--json]
```

Every input command also takes `--device <name|UDID|ECID|serial|identifier>` (optional when exactly one device is connected) and `--json`.

- **Coordinates** are pixels of a full-resolution screenshot by default, measured from the top-left corner of the portrait screen. `--space points` takes UIKit points; `--space normalized` takes fractions from 0 to 1. While an app is in landscape its screenshot is landscape too, and a point on it must be converted to portrait first; the usage guide lists the conversion for each orientation.
- **`drag` holds before it moves**, 0.5 seconds by default, so an app picks the item up (reordering a list, moving an icon); `swipe` starts moving at once.
- **`touch` moves one or two fingers through keyframes**: `x,y` or `x,y+x,y`, each followed by the seconds until the next keyframe, or for the last one until the fingers lift. `touch 300,900+528,900 0.5 380,900+448,900 0` pinches two fingers in over half a second. Every keyframe places the same number of fingers.
- **`orientation <value>`** makes the device report that orientation, so apps that follow it rotate; without a value it prints the current one. Set it back to `portrait` when done. Coordinates stay in the native portrait orientation.
- **`install`** takes a `.app` built and signed for the device; it does not build. **`launch`** brings a running app to the foreground; add `--terminate-existing` for a fresh start with new arguments or environment. **`terminate`** ends the app's processes and succeeds when it was not running.
- **`type` presses keys of a US keyboard.** The device runs them through its active input method, so with a Chinese or Japanese keyboard active the letters become candidates. Use `paste` for exact text or for characters a US keyboard cannot type. `paste` replaces the device's pasteboard.
- **Each command returns once the device has the input**, so commands can be chained in a script without sleeps for delivery (the app may still need time to animate).
- With `--json`, output is `{"ok": true, "data": {...}}` or `{"ok": false, "error": {"code": "...", "message": "..."}}`. Exit status is 0 on success, 64 for usage errors and 1 for every other failure.

### Several steps over one connection

Each command connects to the device on its own, which takes about a second. `run` reads a script, one step per line written like a subcommand without the `device-input` prefix, and sends it all over one connection. `wait <seconds>` pauses between steps.

```sh
device-input run --device "My iPhone" <<'EOF'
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
import DeviceInput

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
} catch DeviceInputError.Code.unsupportedCharacter {
    try await session.paste("naïve")
}
```

Add the package to `Package.swift`:

```swift
.package(url: "https://github.com/Mx-Iris/swift-device-input", branch: "main"),
```

## Agent plugin

The repository is also a plugin marketplace for Claude Code and Codex. Its `device-input` plugin teaches coding agents to drive a physical device with the command line: the screenshot, coordinates, input, screenshot loop, coordinate spaces, `type` versus `paste`, and what each error means.

In a Claude Code session:

```text
/plugin marketplace add Mx-Iris/swift-device-input
/plugin install device-input@swift-device-input
```

In a terminal, for Codex:

```sh
codex plugin marketplace add Mx-Iris/swift-device-input
codex plugin add device-input@swift-device-input
```

The repository is private, so installing needs git access to it.

## How it works and what can break

CoreDevice is a private Swift framework that ships without a module, so the package carries a stub of it in `Frameworks/CoreDevice.xcframework`: a hand-written `.swiftinterface` that declares only the dozen APIs used, and a text-based stub of the framework's exports. Builds link against the stub; at run time the binary loads the real framework from its absolute install name. Device lookup, screen size, the pasteboard, screenshots, orientation and apps go through `devicectl`'s versioned JSON output instead of private API.

Because the API is private, an Xcode update can rename or remove what the stub declares; a binary built against a missing symbol then fails at launch with a dyld error rather than misbehaving. After updating Xcode, run:

```sh
Scripts/GenerateCoreDeviceStub.sh verify     # every symbol the package needs is still exported
Scripts/GenerateCoreDeviceStub.sh generate   # regenerate the stub from the installed framework, then verify
```

## Tests

```sh
swift test
DEVICE_INPUT_TEST_DEVICE="My iPhone" swift test --filter OnDeviceTests   # against a real device
```
