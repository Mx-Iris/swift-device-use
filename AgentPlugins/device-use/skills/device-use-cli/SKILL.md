---
name: device-use-cli
description: >-
  Driving a physical iPhone or iPad from the Mac with the device-use CLI — tap, double-tap,
  long-press, swipe, drag, pinch, rotate and one- or two-finger keyframe touches, hardware
  buttons (home, lock, volume), typing, keyboard shortcuts and exact-text paste over CoreDevice
  remote HID, plus full-resolution screenshots, device orientation, opening URLs and deep links,
  and installing, launching, ending and uninstalling apps, one command at a time or as a script
  over one connection (device-use run). Use when asked to tap, swipe or type on a real
  (physical) device, to automate a connected iPhone or iPad, or when sim-use reports that a verb
  is not supported on physical iOS devices. Covers the screenshot, coordinates, input,
  screenshot loop, coordinate spaces, type versus paste, the system paste prompt, multi-step
  scripts and choosing the device. Triggers on device-use, device-use run, device-input (its
  former name), physical device input, real iPhone tap, tap on device, swipe on iPhone, type on
  iPad.
---

# device-use

`device-use` sends input to a physical iPhone or iPad connected to this Mac and takes its screenshots: work in a loop of screenshot, input, screenshot. For simulators use `sim-use` instead.

Only drive a device when the user asked you to. Every command changes what is on a real device that may belong to someone; do not press `lock` or the volume buttons, change the orientation, or paste over the user's pasteboard, unless the task needs it. Run `uninstall` only when the user asked for that app to be removed: it deletes the app and its data at once, with no confirmation.

## 1. Preflight

```bash
device-use --version
device-use devices
```

**`--version` must print 0.7.0 or later**; this skill describes 0.7.0. When the shell finds no `device-use`, or it prints an older version, stop and ask the user to install it, by double-clicking `Install device-use.command` in their swift-device-use checkout or running `swift build -c release` there. An older binary lacks subcommands and options used below and rejects them with misleading errors such as `Unknown option '--device'`, `Unknown option '--orientation'` or `Unknown option '--screenshot'`; do not work around a missing subcommand or option with other tools. Up to 0.3.0 the tool was called `device-input`: do not use a leftover `device-input` in its place.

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
# 1. Look: a full-resolution screenshot (sends no input); only needed for the first step
device-use screenshot /tmp/screen.png --device <udid>

# 2. Compute the pixel coordinates of the target in that PNG

# 3. Act, and look again in the same command
device-use tap 509 818 --device <udid> --screenshot /tmp/screen.png
# Tapped pixel (509.0, 818.0) on <name>. Saved the screenshot (828 × 1792 pixels) to /tmp/screen.png.

# 4. Read the new screenshot, compute, act with --screenshot again, and so on
```

`device-use` cannot read the view hierarchy; the screenshot is the only source of what is on screen and of coordinates.

**Go to a page by URL when one leads there.** To reach a web page or a screen deep inside an app, `open-url` with the page's address or the app's deep link (a custom scheme such as `myapp://orders/42`, or a universal link) gets there in one command, where tapping through each level costs a screenshot and a tap per level. Write the whole URL, scheme included: `open-url https://www.apple.com`, not `open-url apple.com` (a usage error, exit status 64). Add `--screenshot` with a delay that lets the page load. Fall back to tapping when the app has no deep link for that screen or the link fails.

```bash
device-use open-url https://www.apple.com/cn/ --device <udid> --screenshot /tmp/screen.png --screenshot-delay 2
device-use open-url maps:// --device <udid> --screenshot /tmp/screen.png
```

**Act with `--screenshot <path>`.** Every command that sends input or changes the device (all of them except `devices`, `screenshot` and `run`) takes it: after the input has been delivered, the command waits `--screenshot-delay` seconds (default 0.5), takes a full-resolution screenshot over the same connection and saves it to the path. One command instead of two saves a connection and a tool call; do not add a `sleep` between the action and a separate `screenshot`. The path follows the rules of `screenshot <path>`: the folder must exist (checked before anything is sent; a missing folder is a usage error, exit status 64) and an existing file is replaced. `--screenshot-delay` without `--screenshot` is a usage error, and so is a negative delay; 0 takes the screenshot at once. With `--json`, the result adds `"screenshot": {"path": ..., "pixelWidth": ..., "pixelHeight": ...}`.

**Pick the delay for what the action starts.** 0.5 seconds covers a navigation push or the keyboard sliding in. After an action that loads something (launching an app, a search, a web page), pass a longer delay such as `--screenshot-delay 2`, or take another `screenshot` when the first one still shows the old screen or a spinner. A command returns once the device has received the input, not once the app has finished reacting: trust the screenshot, not the assumption.

**When only the screenshot fails, the input was delivered: do not send it again.** The command then exits with status 1 and says so, `Error: Tapped pixel (509.0, 818.0), but the screenshot failed: ...`; with `--json` the error object adds `"inputDelivered": true` next to `code` and `message`. Take the screenshot with `device-use screenshot` and continue from what it shows. When the input itself fails, no screenshot is taken and the error is the usual one.

**Read coordinates off the full-resolution image.** The screenshot is in device pixels (for example 828 × 1792 on iPhone 11), which is exactly what `device-use` expects by default — while the interface is in portrait. If the screenshot has a landscape size (1792 × 828) and the output says `The screenshot is landscape`, pass `--orientation` with the coordinates: see [Landscape](#landscape). If you inspect a downscaled copy, multiply back carefully — estimating on a 480-pixel-tall thumbnail once missed a dialog button by about 100 pixels. To look closely at one region, crop the original instead of shrinking it:

```bash
# Rows 640-1160 at full width: -c <height> <width> --cropOffset <top> <left>
sips -c 520 828 --cropOffset 640 0 /tmp/screen.png --out /tmp/region.png
# A point at (x, y) in the crop is (x, y + 640) on the screen
```

### Landscape

While the foreground app is in landscape, the screenshot is landscape too (1792 × 828 on iPhone 11, upright as the user sees it), and `screenshot`, like an action run with `--screenshot`, adds `The screenshot is landscape: pass --orientation landscape-left or landscape-right with coordinates read off it.` (with `--json`, `"landscape": true`). Read the coordinates off that screenshot as they are and pass the orientation the device is in with `--orientation`; `device-use` converts them to the native portrait orientation the device takes:

```bash
# The foreground app turns; the screenshot is 1792 × 828, with the landscape hint
device-use orientation landscape-left --device <udid> --screenshot /tmp/screen.png
# (896, 66) read off that screenshot
device-use tap 896 66 --orientation landscape-left --device <udid> --screenshot /tmp/screen.png
```

- `--orientation` names the orientation the device was in when the screenshot was taken: `portrait` (the default), `landscape-left` (top edge on the left), `landscape-right` (top edge on the right) or `portrait-upside-down` (iPad). Every coordinate command takes it (`tap`, `double-tap`, `long-press`, `swipe`, `drag`, `pinch`, `rotate`, `touch`), and so does each of those lines in a `run` script.
- Pass the orientation you set with `orientation`. A device lying flat reports `face up`, which does not say which way the interface turned, and `--orientation face-up` or `face-down` is a usage error (exit status 64); when you need landscape, set `landscape-left` or `landscape-right` yourself so you know which one to pass.
- Go by the screenshot, not by the orientation you set: an app that does not rotate, and the iPhone home screen, stay portrait in `landscape-left`, and their screenshots need no `--orientation`. The one exception is an iPad turned `portrait-upside-down` with the app following it: the screenshot looks portrait but its coordinates are turned half a circle, so pass `--orientation portrait-upside-down`.
- Bounds are checked in the screenshot's own frame: in landscape on iPhone 11, x runs to 1792 and y to 828. With `--space points`, points are measured in the same turned screen; with `--space normalized`, give fractions of the landscape screenshot.
- The output names the orientation: `Tapped pixel (896.0, 66.0) in landscape-left`.
- On an iPhone 11 running iOS 27.2.1, taps read off Safari's landscape screenshot landed on the address bar in both `landscape-left` and `landscape-right`. `portrait-upside-down` has not been checked on an iPad.

## 3. Commands

```text
device-use devices [--json]
device-use tap <x> <y> | --text <text>                               --text: the middle of that line on screen
device-use double-tap <x> <y> | --text <text>                        two 50 ms touches, 150 ms apart
device-use long-press <x> <y> | --text <text> [--duration <seconds>] default 0.8
device-use swipe <from-x> <from-y> <to-x> <to-y> [--duration <s>]    default 0.3
device-use drag <from-x> <from-y> <to-x> <to-y> [--hold <s>] [--duration <s>]   defaults 0.5, 1
device-use pinch <x> <y> --scale <factor> [--duration <s>]           >1 zooms in, <1 zooms out
device-use rotate <x> <y> --radians <angle> [--duration <s>]         positive = clockwise
device-use touch <keyframe> <seconds> [<keyframe> <seconds> ...]     one or two fingers
device-use button home|lock|siri|play-pause|volume-up|volume-down [--duration <s>]
device-use type <text> | --stdin
device-use key <key> [--modifiers command,shift,option,control]
device-use paste <text> | --stdin [--allow-prompt] [--restore-pasteboard]   taps Allow on the prompt; puts the old pasteboard back
device-use screenshot <path>                                         PNG; the folder must exist
device-use orientation [portrait|landscape-left|landscape-right|portrait-upside-down|face-up|face-down]
device-use install <path/to/MyApp.app>                               a built .app; does not build
device-use launch <bundle-id> [--terminate-existing] [--environment name=value ...] [-- <args>]
device-use terminate <bundle-id>                                     not running is not an error
device-use uninstall <bundle-id>                                     deletes the app and its data; only when asked
device-use open-url <url>                                            with its scheme: https://…, myapp://…
device-use find-text [<text>] [--screenshot <path>]                  text read off a new screenshot, with positions
device-use wait-for-text <text> [--timeout <s>] [--gone]            until the text appears (--gone: goes away); default 10
device-use run [<script-file> | -]                                   steps from a file or stdin
```

Every input command also takes `--device <id>` and `--json`; every one except `devices`, `screenshot` and `run` takes `--screenshot <path>` and `--screenshot-delay <seconds>` (default 0.5, see [the loop](#2-the-loop-look-compute-act-look-again)); and coordinate commands take `--space pixels|points|normalized` (default `pixels`) and `--orientation portrait|landscape-left|landscape-right|portrait-upside-down` (default `portrait`).

- **Coordinates** are measured from the top-left corner of the screen as the screenshot shows it; for a landscape screenshot, say which way with `--orientation` (see [Landscape](#landscape)). `points` are UIKit points (pixels ÷ scale); `normalized` are fractions from 0 to 1. Locations off the screen fail with `locationOutOfBounds` and send nothing.
- **Scrolling**: to move content down the page, swipe upwards (from a larger y to a smaller one). Paging sideways on the home screen: `swipe 700 900 100 900`.
- **Drag versus swipe**: `drag` holds still first (`--hold`, default 0.5 s) so the app picks the item up, then moves without lifting; use it to reorder a list or move an icon. `swipe` starts moving at once; use it to scroll.
- **Keyframes** for `touch`: `x,y` for one finger or `x,y+x,y` for two (no spaces), each followed by the seconds the fingers take to reach the next keyframe; after the last keyframe, the seconds before they lift (0 lifts at once). Every keyframe places the same number of fingers, at most two. Two fingers sliding up together: `touch 300,1400+528,1400 0.4 300,600+528,600 0`.
- **Home** returns to the home screen from any app (also on devices without a Home button).
- **Orientation**: `orientation landscape-left` makes the device report landscape so the foreground app rotates (the iPhone home screen never does); `orientation` alone prints it. The device keeps the set orientation, so set `portrait` again when you are done. It does not change how coordinates are read: pass `--orientation` with them, as in [Landscape](#landscape).
- **Apps**: `launch` brings a running app to the foreground and ignores new arguments and environment; pass `--terminate-existing` for a fresh start. Words after `--` go to the app, so put `--device` and `--screenshot` before it. `install` replaces an installed copy of the same app. `uninstall` removes the app with its data and asks nothing: use it only when the user asked for it (for example to test a first launch), and do not use it to get rid of an app that misbehaves. `open-url` opens the URL in the app registered for its scheme and brings that app to the foreground; when no app handles the scheme it fails with `devicectlFailed` and devicectl's `Unable to determine the default application for the specified URL`.
- **Keys** for `key`: `return`, `escape`, `delete` (backspace), `tab`, `space`, `forward-delete`, `home`, `end`, `page-up`, `page-down`, `up`, `down`, `left`, `right`, or one character typed without Shift (`a`, `/`, `1`). Select all and delete: `key a --modifiers command`, then `key delete`.
- Put `--` before text that starts with a hyphen: `device-use type -- -flag`.

With `--json`, each command prints `{"ok": true, "data": {...}}` or `{"ok": false, "error": {"code": "...", "message": "..."}}`. Exit status: 0 success, 64 usage error, 1 any other failure. Each command takes about one second, almost all of it spent connecting; `run` pays that once for a whole script.

### Several steps over one connection: `run`

When you already know the next few steps (tap a field, type, press return, wait, scroll), put them in a script for `device-use run`. It connects once, so each step costs only its own duration instead of about a second.

```bash
device-use run --device <udid> <<'EOF'
tap 414 120              # the search field
type "San Francisco"
key return
wait 1.5                 # let the results load
swipe 414 1500 414 600
EOF
```

- Each line is a subcommand without the `device-use` prefix: `tap`, `double-tap`, `long-press`, `swipe`, `drag`, `pinch`, `rotate`, `touch`, `button`, `type`, `key`, `paste`, `screenshot`, `orientation`, `install`, `launch`, `terminate`, `uninstall`, `open-url`, `find-text`, `wait-for-text`, with the same arguments and options, including `--screenshot` and `--screenshot-delay` on the steps that send input. `wait <seconds>` pauses without sending input.
- Words split like a shell, with no expansions: quote text that contains spaces, and an unquoted `#` at the start of a word begins a comment. `\n` inside quotes is not a newline; use `key return`.
- `--device` and `--json` go on `run`, not on the lines, and `--stdin` is not available in a script. A script can also come from a file: `device-use run steps.txt --device <udid>`.
- The whole script is checked before anything is sent: a mistake on any line exits with status 64 and `line N: ...`.
- The run stops at the first step that fails (exit status 1); the error names the line and says how many steps ran. With `--json`, the error object adds `line` and `completedSteps`, and success lists every step, with `screenshot` on the steps that saved one. When only a line's `--screenshot` failed, that line is not counted in `completedSteps` but its input was delivered (`"inputDelivered": true`): continue after that line, do not run it again.
- A script can save screenshots (a `screenshot <path>` line, or `--screenshot` on a step) but cannot react to them. Batch only steps whose outcome you are sure of. When the next step depends on what appears (a dialog, the paste prompt, a list that loads), end the script there, with `--screenshot` on its last line, and continue with a new one after reading it; put a `paste` last in its script.

## 4. Entering text

| | `type` | `paste` |
|---|---|---|
| How | Presses the keys of a US keyboard, with Shift where needed | Writes the device pasteboard, then presses Command-V |
| Goes through the input method | Yes | No |
| Characters | ASCII letters, digits, punctuation, space, tab, newline | Anything, including CJK and emoji |
| Side effects | None | Replaces the device's pasteboard; may trigger a system prompt |

- **`type` follows the active keyboard.** With a Chinese or Japanese input method active, typed letters become composition candidates, not text. Text a US keyboard cannot type fails with `unsupportedCharacter` before any key is sent.
- **While the input method is composing** (underlined candidate text in the field), a shortcut such as `key a --modifiers command` only commits the composition; it does not select all. Commit or clear the composition first, or use `paste`.
- **`paste` may show a system prompt** the first time an app receives it: “<App>” would like to paste from “dtpasteboardd” (the developer pasteboard service devicectl writes through), with “Allow Paste” and “Don't Allow Paste”. The text appears only after “Allow Paste”. Run every `paste` with `--screenshot`; if the prompt is in the screenshot, tap “Allow Paste” using coordinates read from the full-resolution screenshot. The user can avoid it by allowing pasting from other apps in that app's settings.
- A text field must have keyboard focus: tap it first.

## 5. When a command fails

| Code | What happened | Next step |
|---|---|---|
| `deviceNotFound` | No physical device matched, or none is connected | Run `devices`; pass `--device <udid>`; ask the user to connect and unlock it |
| `multipleDevicesMatched` | The identifier or the automatic choice matched several devices | Pass the UDID |
| `deviceNotConnected` | CoreDevice could not open a connection | Ask the user to check the cable, unlock the device and trust the Mac |
| `inputUnavailable` | Connected without remote input | Device locked, Developer Mode off, or developer disk image not mounted; opening Xcode's Devices window or Device Hub mounts it |
| `devicectlFailed` | devicectl failed, often while opening the tunnel ("The tunnel connection failed", "The device disconnected immediately after connecting"); for `open-url`, also when no app handles the URL ("Unable to determine the default application for the specified URL") | Run the same command once more; this failure is intermittent. If it repeats, report it. For an `open-url` that no app handles, check the scheme instead of retrying. If the message says `but the screenshot failed` (`inputDelivered` with `--json`), the input already arrived: take a `screenshot` instead of repeating the action |
| `locationOutOfBounds` | Coordinates off the screen, or a two-finger gesture too close to an edge | Recompute from the screenshot; check `--space` |
| `unsupportedCharacter` | `type` got a character a US keyboard cannot type | Use `paste` |
| `applicationNotFound` | `launch`, `terminate` or `uninstall` named a bundle identifier that is not installed | Check the identifier; `install` the app first. After `uninstall`, the app is gone, so this is expected |
| `coreDeviceFailed` | CoreDevice rejected an event | Retry once; if it repeats, report the message |

More symptoms and their causes are in `references/troubleshooting.md`.

## 6. What it cannot do

- The view hierarchy and element lookup: work from screenshots.
- Telling which way the interface is turned: pass `--orientation` yourself, as in [Landscape](#landscape).
- Simulators: use `sim-use`.
- iPad pointer and trackpad, Digital Crown, or devices reached only over Wi‑Fi (untested).

## 7. From Swift

The same input is available as a library, `DeviceUse` from the swift-device-use package: `let session = try await InputSession(device: "<udid>")`, then `tap(at:)`, `doubleTap(at:)`, `swipe(from:to:duration:)`, `press(at:forDuration:thenDragTo:duration:)`, `touch(through:)`, `screenshot()`, `orientation`, `setOrientation(_:)`, `installApplication(at:)`, `launchApplication(bundleIdentifier:arguments:environment:terminatingExisting:)`, `terminateApplication(bundleIdentifier:)`, `uninstallApplication(bundleIdentifier:)`, `open(_:)` (a `URL`), `press(_:)`, `typeText(_:)`, `typeKey(_:modifierFlags:)`, `paste(_:)`. Locations are `.pixels(x:y:)`, `.points(x:y:)` or `.normalized(x:y:)`, each with an optional `orientation:` such as `.landscapeLeft` for a landscape screenshot. Reuse one session for a sequence of actions; the connection cost is then paid once. See the package README and `Documentations/Guides/CommandLineUsage.md`.
