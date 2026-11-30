---
name: device-input-cli
description: >-
  Driving a physical iPhone or iPad from the Mac with the device-input CLI — tap, double-tap,
  long-press, swipe, drag, pinch, rotate and one- or two-finger keyframe touches, hardware
  buttons (home, lock, volume), typing, keyboard shortcuts and exact-text paste over CoreDevice
  remote HID (the channel Xcode's Device Hub uses), plus full-resolution screenshots, device
  orientation and installing, launching and ending apps, one command at a time or as a script
  over one connection (device-input run). Use when asked to tap, swipe or type on a real
  (physical) device, to automate a connected iPhone or iPad, or when sim-use reports that a verb
  is not supported on physical iOS devices. Covers the screenshot, coordinates, input,
  screenshot loop, coordinate spaces, type versus paste, the system paste prompt, multi-step
  scripts and choosing the device. Triggers on device-input, device-input run, physical device
  input, real iPhone tap, tap on device, swipe on iPhone, type on iPad.
---

# device-input

`device-input` sends input to a physical iPhone or iPad connected to this Mac and takes its screenshots: work in a loop of screenshot, input, screenshot. For simulators use `sim-use` instead.

Only drive a device when the user asked you to. Every command changes what is on a real device that may belong to someone; do not press `lock` or the volume buttons, change the orientation, or paste over the user's pasteboard, unless the task needs it.

## 1. Preflight

```bash
device-input --version
device-input devices
```

**`--version` must print 0.3.0 or later**; this skill describes 0.3.0. An older binary lacks subcommands used below (0.1.0 has no `screenshot`, `orientation`, `install`, `launch`, `terminate`, `run`, `double-tap`, `drag` or `touch`) and rejects them with misleading errors such as `Unknown option '--device'`. Do not work around a missing subcommand with other tools: stop and ask the user to rebuild it, by double-clicking `Install device-input.command` in their swift-device-input checkout or running `swift build -c release` there.

`devices` prints one line per known iPhone or iPad:

| Label | Meaning |
|---|---|
| `ready` | Connected right now and offering remote input |
| `connected, no remote input` | Connected, but the device is locked, Developer Mode is off, or the developer disk image is not mounted |
| `not connected (last via cable)` / `(last via network)` | CoreDevice has no open connection. It closes idle connections, so a plugged-in device often shows this; an input command reconnects it. The bracket is how CoreDevice last reached it, not whether a cable is attached now |

Requirements: Xcode 27 installed (it provides the private CoreDevice framework), the device connected by cable, paired and trusted, unlocked, Developer Mode on, and the developer disk image mounted (Xcode or Device Hub mounts it when the device connects).

**Always pass `--device`.** Without it, the command picks the only device that is connected or was last connected by cable — and any other iPhone that CoreDevice happens to reach over Wi‑Fi at that moment makes it fail with `multipleDevicesMatched`. Use the UDID from `devices`; a name, ECID, serial number or CoreDevice identifier also works.

## 2. The loop: look, compute, act, look again

```bash
# 1. Look: a full-resolution screenshot (sends no input)
device-input screenshot /tmp/screen.png --device <udid>

# 2. Compute the pixel coordinates of the target in that PNG

# 3. Act
device-input tap 509 818 --device <udid>

# 4. Look again before the next step
device-input screenshot /tmp/screen.png --device <udid>
```

`device-input` cannot read the view hierarchy; the screenshot is the only source of what is on screen and of coordinates.

**Read coordinates off the full-resolution image.** The screenshot is in device pixels (for example 828 × 1792 on iPhone 11), which is exactly what `device-input` expects by default — while the interface is in portrait. If `screenshot` reports a landscape size (1792 × 828), convert first: see [Landscape](#landscape). If you inspect a downscaled copy, multiply back carefully — estimating on a 480-pixel-tall thumbnail once missed a dialog button by about 100 pixels. To look closely at one region, crop the original instead of shrinking it:

```bash
# Rows 640-1160 at full width: -c <height> <width> --cropOffset <top> <left>
sips -c 520 828 --cropOffset 640 0 /tmp/screen.png --out /tmp/region.png
# A point at (x, y) in the crop is (x, y + 640) on the screen
```

A command returns once the device has received the input, but the app may still be animating or loading. Wait (`sleep 1` is usually enough for a navigation) and take a new screenshot rather than assuming the result.

### Landscape

While the foreground app is in landscape, the screenshot is landscape too (1792 × 828 on iPhone 11, upright as the user sees it), but every input command still takes coordinates in the native portrait orientation. Convert a point (X, Y) read off the landscape screenshot, where W × H is the portrait size (828 × 1792 on iPhone 11):

| Device orientation | Portrait point to pass |
|---|---|
| `landscape-left` (top edge on the left, bottom edge on the right) | (W − Y, X) |
| `landscape-right` (top edge on the right, bottom edge on the left) | (Y, H − X) |
| `portrait-upside-down` (iPad) | (W − X, H − Y) |

- `device-input orientation` prints the orientation the device reports; after you set one (`orientation landscape-left`) it reports that one until set again. A device lying flat reports `face up` and does not tell which way the interface turned, so set the orientation yourself when you need landscape.
- The table follows from the screen geometry and matches how XCTest converts landscape points. On an iPhone 11 running iOS 27.2.1, a test tap confirmed (W − Y, X) for one landscape app, without recording which way the device was turned; no row is fully verified yet. Before the first real tap in landscape, tap a spot that does nothing and check on a new screenshot where it landed.
- With `--space points` use the portrait size in points for W × H; with `--space normalized`, read X and Y as fractions of the landscape screenshot and use 1 × 1.

## 3. Commands

```text
device-input devices [--json]
device-input tap <x> <y>
device-input double-tap <x> <y>                                        two 50 ms touches, 150 ms apart
device-input long-press <x> <y> [--duration <seconds>]                 default 0.8
device-input swipe <from-x> <from-y> <to-x> <to-y> [--duration <s>]    default 0.3
device-input drag <from-x> <from-y> <to-x> <to-y> [--hold <s>] [--duration <s>]   defaults 0.5, 1
device-input pinch <x> <y> --scale <factor> [--duration <s>]           >1 zooms in, <1 zooms out
device-input rotate <x> <y> --radians <angle> [--duration <s>]         positive = clockwise
device-input touch <keyframe> <seconds> [<keyframe> <seconds> ...]     one or two fingers
device-input button home|lock|siri|play-pause|volume-up|volume-down [--duration <s>]
device-input type <text> | --stdin
device-input key <key> [--modifiers command,shift,option,control]
device-input paste <text> | --stdin
device-input screenshot <path>                                         PNG; the folder must exist
device-input orientation [portrait|landscape-left|landscape-right|portrait-upside-down|face-up|face-down]
device-input install <path/to/MyApp.app>                               a built .app; does not build
device-input launch <bundle-id> [--terminate-existing] [--environment name=value ...] [-- <args>]
device-input terminate <bundle-id>                                     not running is not an error
device-input run [<script-file> | -]                                   steps from a file or stdin
```

Every input command also takes `--device <id>`, `--json`, and coordinate commands take `--space pixels|points|normalized` (default `pixels`).

- **Coordinates** are measured from the top-left corner of the device's native portrait orientation. `points` are UIKit points (pixels ÷ scale); `normalized` are fractions from 0 to 1. Locations off the screen fail with `locationOutOfBounds` and send nothing.
- **Scrolling**: to move content down the page, swipe upwards (from a larger y to a smaller one). Paging sideways on the home screen: `swipe 700 900 100 900`.
- **Drag versus swipe**: `drag` holds still first (`--hold`, default 0.5 s) so the app picks the item up, then moves without lifting; use it to reorder a list or move an icon. `swipe` starts moving at once; use it to scroll.
- **Keyframes** for `touch`: `x,y` for one finger or `x,y+x,y` for two (no spaces), each followed by the seconds the fingers take to reach the next keyframe; after the last keyframe, the seconds before they lift (0 lifts at once). Every keyframe places the same number of fingers, at most two. Two fingers sliding up together: `touch 300,1400+528,1400 0.4 300,600+528,600 0`.
- **Home** returns to the home screen from any app (also on devices without a Home button).
- **Orientation**: `orientation landscape-left` makes the device report landscape so the foreground app rotates (the iPhone home screen never does); `orientation` alone prints it. The device keeps the set orientation, so set `portrait` again when you are done. Coordinates stay in the native portrait orientation; convert as in [Landscape](#landscape).
- **Apps**: `launch` brings a running app to the foreground and ignores new arguments and environment; pass `--terminate-existing` for a fresh start. Words after `--` go to the app, so put `--device` before it. `install` replaces an installed copy of the same app.
- **Keys** for `key`: `return`, `escape`, `delete` (backspace), `tab`, `space`, `forward-delete`, `home`, `end`, `page-up`, `page-down`, `up`, `down`, `left`, `right`, or one character typed without Shift (`a`, `/`, `1`). Select all and delete: `key a --modifiers command`, then `key delete`.
- Put `--` before text that starts with a hyphen: `device-input type -- -flag`.

With `--json`, each command prints `{"ok": true, "data": {...}}` or `{"ok": false, "error": {"code": "...", "message": "..."}}`. Exit status: 0 success, 64 usage error, 1 any other failure. Each command takes about one second, almost all of it spent connecting; `run` pays that once for a whole script.

### Several steps over one connection: `run`

When you already know the next few steps (tap a field, type, press return, wait, scroll), put them in a script for `device-input run`. It connects once, so each step costs only its own duration instead of about a second.

```bash
device-input run --device <udid> <<'EOF'
tap 414 120              # the search field
type "San Francisco"
key return
wait 1.5                 # let the results load
swipe 414 1500 414 600
EOF
```

- Each line is a subcommand without the `device-input` prefix: `tap`, `double-tap`, `long-press`, `swipe`, `drag`, `pinch`, `rotate`, `touch`, `button`, `type`, `key`, `paste`, `screenshot`, `orientation`, `install`, `launch`, `terminate`, with the same arguments and options. `wait <seconds>` pauses without sending input.
- Words split like a shell, with no expansions: quote text that contains spaces, and an unquoted `#` at the start of a word begins a comment. `\n` inside quotes is not a newline; use `key return`.
- `--device` and `--json` go on `run`, not on the lines, and `--stdin` is not available in a script. A script can also come from a file: `device-input run steps.txt --device <udid>`.
- The whole script is checked before anything is sent: a mistake on any line exits with status 64 and `line N: ...`.
- The run stops at the first step that fails (exit status 1); the error names the line and says how many steps ran. With `--json`, the error object adds `line` and `completedSteps`, and success lists every step.
- A script can save screenshots (`screenshot <path>`) but cannot react to them. Batch only steps whose outcome you are sure of. When the next step depends on what appears (a dialog, the paste prompt, a list that loads), end the script there, take a screenshot, and continue with a new one; put a `paste` last in its script.

## 4. Entering text

| | `type` | `paste` |
|---|---|---|
| How | Presses the keys of a US keyboard, with Shift where needed | Writes the device pasteboard, then presses Command-V |
| Goes through the input method | Yes | No |
| Characters | ASCII letters, digits, punctuation, space, tab, newline | Anything, including CJK and emoji |
| Side effects | None | Replaces the device's pasteboard; may trigger a system prompt |

- **`type` follows the active keyboard.** With a Chinese or Japanese input method active, typed letters become composition candidates, not text. Text a US keyboard cannot type fails with `unsupportedCharacter` before any key is sent.
- **While the input method is composing** (underlined candidate text in the field), a shortcut such as `key a --modifiers command` only commits the composition; it does not select all. Commit or clear the composition first, or use `paste`.
- **`paste` may show a system prompt** the first time an app receives it: “<App>” would like to paste from “dtpasteboardd” (the developer pasteboard service devicectl writes through), with “Allow Paste” and “Don't Allow Paste”. The text appears only after “Allow Paste”. After every `paste`, take a screenshot; if the prompt is there, tap “Allow Paste” using coordinates read from the full-resolution screenshot. The user can avoid it by allowing pasting from other apps in that app's settings.
- A text field must have keyboard focus: tap it first.

## 5. When a command fails

| Code | What happened | Next step |
|---|---|---|
| `deviceNotFound` | No physical device matched, or none is connected | Run `devices`; pass `--device <udid>`; ask the user to connect and unlock it |
| `multipleDevicesMatched` | The identifier or the automatic choice matched several devices | Pass the UDID |
| `deviceNotConnected` | CoreDevice could not open a connection | Ask the user to check the cable, unlock the device and trust the Mac |
| `inputUnavailable` | Connected without remote input | Device locked, Developer Mode off, or developer disk image not mounted; opening Xcode's Devices window or Device Hub mounts it |
| `devicectlFailed` | devicectl failed, often while opening the tunnel ("The tunnel connection failed", "The device disconnected immediately after connecting") | Run the same command once more; this failure is intermittent. If it repeats, report it |
| `locationOutOfBounds` | Coordinates off the screen, or a two-finger gesture too close to an edge | Recompute from the screenshot; check `--space` |
| `unsupportedCharacter` | `type` got a character a US keyboard cannot type | Use `paste` |
| `applicationNotFound` | `launch` or `terminate` named a bundle identifier that is not installed | Check the identifier; `install` the app first |
| `coreDeviceFailed` | CoreDevice rejected an event | Retry once; if it repeats, report the message |

More symptoms and their causes are in `references/troubleshooting.md`.

## 6. What it cannot do

- The view hierarchy and element lookup: work from screenshots.
- Landscape coordinates: coordinates are always in the native portrait orientation and are not rotated; with the interface in landscape, convert the point as in [Landscape](#landscape) or go back with `orientation portrait`.
- Simulators: use `sim-use`.
- iPad pointer and trackpad, Digital Crown, or devices reached only over Wi‑Fi (untested).

## 7. From Swift

The same input is available as a library, `DeviceInput` from the swift-device-input package: `let session = try await InputSession(device: "<udid>")`, then `tap(at:)`, `doubleTap(at:)`, `swipe(from:to:duration:)`, `press(at:forDuration:thenDragTo:duration:)`, `touch(through:)`, `screenshot()`, `orientation`, `setOrientation(_:)`, `installApplication(at:)`, `launchApplication(bundleIdentifier:arguments:environment:terminatingExisting:)`, `terminateApplication(bundleIdentifier:)`, `press(_:)`, `typeText(_:)`, `typeKey(_:modifierFlags:)`, `paste(_:)`. Reuse one session for a sequence of actions; the connection cost is then paid once. See the package README and `Documentations/Guides/CommandLineUsage.md`.
