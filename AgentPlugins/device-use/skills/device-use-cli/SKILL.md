---
name: device-use-cli
description: >-
  Driving a physical iPhone or iPad from the Mac with the device-use CLI — tap, long-press,
  swipe, drag, pinch, rotate and keyframe touches, hardware buttons, typing, keyboard shortcuts
  and exact-text paste over CoreDevice remote HID, plus full-resolution screenshots, finding,
  tapping and waiting for text read off the screen, device orientation, opening URLs and deep
  links, and installing, launching, ending and uninstalling apps, one command at a time or as a
  script over one connection (device-use run). Use when asked to tap, swipe or type on a real
  (physical) device, to automate a connected iPhone or iPad, or when sim-use reports that a verb
  is not supported on physical iOS devices. Covers the screenshot loop, coordinate spaces, text
  on screen, type versus paste, the system paste prompt, multi-step scripts and choosing the
  device. Triggers on device-use, device-use run, device-input (its former name), physical
  device input, real iPhone tap, tap on device, swipe on iPhone, type on iPad.
---

# device-use

`device-use` sends input to a physical iPhone or iPad connected to this Mac and takes its screenshots: work in a loop of screenshot, input, screenshot. For simulators use `sim-use` instead.

Only drive a device when the user asked you to. Every command changes what is on a real device that may belong to someone; do not press `lock` or the volume buttons, change the orientation, or paste over the user's pasteboard, unless the task needs it (when it does, `paste --restore-pasteboard` puts the pasteboard back). Run `uninstall` only when the user asked for that app to be removed: it deletes the app and its data at once, with no confirmation.

## 1. Preflight

```bash
device-use --version
device-use devices
```

**`--version` must print 0.11.0 or later**; this skill describes 0.11.0. When the shell finds no `device-use`, or it prints an older version, stop and ask the user to install it: `brew install mx-iris/tap/device-use`, or `brew upgrade device-use` when Homebrew installed the old one (`which device-use` then points into the Homebrew prefix); otherwise by double-clicking `Install device-use.command` in their swift-device-use checkout or running `swift build -c release` there. An older binary lacks subcommands and options used below and rejects them with misleading errors such as `Unknown option '--device'`, `Unknown option '--orientation'`, `Unknown option '--screenshot'`, `Unknown option '--text'` or `Unknown option '--region'`; do not work around a missing subcommand or option with other tools. A 0.10.x build accepts everything below but `daemon`; it connects anew for every command, which slowly wears down the device's input service until taps, swipes and drags stop arriving while still reporting success (after about a hundred commands with 0.10.0, several hundred with 0.10.1; see [section 5](#5-when-a-command-fails)), so ask for the upgrade all the same. Up to 0.3.0 the tool was called `device-input`: do not use a leftover `device-input` in its place.

**When `--version` prints a newer version than this skill describes, this plugin is out of date** and misses what came since. Tell the user once, with the commands that update it (for Claude Code, `claude plugin marketplace update swift-device-use`, then `claude plugin update device-use@swift-device-use` and a new session; for Codex, `codex plugin marketplace upgrade swift-device-use`, then `codex plugin add device-use@swift-device-use`), and go on with what is described here; `device-use <subcommand> --help` lists the newer options. An installation in another Claude Code configuration (`CLAUDE_CONFIG_DIR`) or at project scope is updated on its own: run `/plugin` in a session that uses it.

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

# 2. Pick the target. When it shows text, name the text; otherwise read its pixel coordinates off the PNG

# 3. Act, and look again in the same command
device-use tap --text "General" --device <udid> --screenshot /tmp/screen.png
# Tapped "General" at pixel (190.0, 1297.0) on <name>. Saved the screenshot (828 × 1792 pixels) to /tmp/screen.png.
device-use tap 509 818 --device <udid> --screenshot /tmp/screen.png
# Tapped pixel (509.0, 818.0) on <name>. Saved the screenshot (828 × 1792 pixels) to /tmp/screen.png.

# 4. Read the new screenshot, pick, act with --screenshot again, and so on
```

`device-use` cannot read the view hierarchy; the screenshot is the only source of what is on screen. It can read the text on it, though: see [Text on the screen](#text-on-the-screen).

**Tap text by name when the target has text.** A button, list row, tab or link that shows a label is reached with `tap --text "<label>"` (also `double-tap --text`, `long-press --text`): the command takes a screenshot, finds the line that reads the label and touches its middle, so no coordinates are estimated. Read pixel coordinates off the screenshot only for targets without text, such as icons, switches and images. **Exception: app names under home screen icons do not respond to taps.** `tap --text Settings` on the home screen touches the name and nothing opens; start the app with `launch <bundle-id>`, or tap the icon above the name.

**Go to a page by URL when one leads there.** To reach a web page or a screen deep inside an app, `open-url` with the page's address or the app's deep link (a custom scheme such as `myapp://orders/42`, or a universal link) gets there in one command, where tapping through each level costs a screenshot and a tap per level. Write the whole URL, scheme included: `open-url https://www.apple.com`, not `open-url apple.com` (a usage error, exit status 64). Add `--screenshot` with a delay that lets the page load. Fall back to tapping when the app has no deep link for that screen or the link fails.

```bash
device-use open-url https://www.apple.com/cn/ --device <udid> --screenshot /tmp/screen.png --screenshot-delay 2
device-use open-url maps:// --device <udid> --screenshot /tmp/screen.png
```

**Act with `--screenshot <path>`.** Every command that sends input or changes the device (all of them except `devices`, `screenshot`, `run`, `find-text`, `wait-for-text` and `wait-for-stable-screen`) takes it: after the input has been delivered, the command waits `--screenshot-delay` seconds (default 0.5), takes a full-resolution screenshot over the same connection and saves it to the path. One command instead of two saves a connection and a tool call; do not add a `sleep` between the action and a separate `screenshot`. The path follows the rules of `screenshot <path>`: the folder must exist (checked before anything is sent; a missing folder is a usage error, exit status 64) and an existing file is replaced. `--screenshot-delay` without `--screenshot` is a usage error, and so is a negative delay; 0 takes the screenshot at once. With `--json`, the result adds `"screenshot": {"path": ..., "pixelWidth": ..., "pixelHeight": ...}`.

**Pick the delay for what the action starts.** 0.5 seconds covers a navigation push or the keyboard sliding in. After an action that loads something (launching an app, a search, a web page, an answer streaming in), do not guess a longer delay: when you know a text the next screen shows, `wait-for-text "<text>"` waits exactly as long as it takes; when you do not (a reply whose words you cannot predict, a page of results), `wait-for-stable-screen` waits until the screen stops changing. A command returns once the device has received the input, not once the app has finished reacting: trust the screenshot, not the assumption.

```bash
device-use tap --text "Send" --device <udid>
device-use wait-for-stable-screen --timeout 30 --device <udid> --screenshot /tmp/screen.png
# The screen held still for 1.0 seconds after 6.42 seconds on <name>. Saved the screenshot (828 × 1792 pixels) to /tmp/screen.png.
```

- **What counts as a change**: screenshots come one after another (0.55 to 0.9 seconds each), each compared with the first of the still period, so a slow fade adds up. The screen has held still once a screenshot started `--for` seconds after that first one matches it. A change counts when more than 0.03% of the screenshot's pixels change by more than 2 of 255 levels: a blinking text cursor (about 0.012%), the status bar clock and the shimmer of translucent materials do not count; a new line of text or a spinning indicator does.
- **`--for <seconds>`** is how long the screen has to hold still (default 1); raise it for apps that pause between chunks of an answer. **`--timeout <seconds>`** counts from the start (default 10) and must be at least `--for`; a screenshot that started before it ran out is still looked at, so the command can take up to one screenshot longer. `--screenshot <path>` saves the last, still screenshot, so no separate `screenshot` follows.
- **Something unrelated keeps moving** (a video, a timer, an animated banner): the wait fails with `screenNotStable` and the message gives the last change's pixels as `x,y,width,height`. Pass `--region <x>,<y>,<width>,<height>` around the part that matters, in the screenshot's pixels; changes outside it are ignored.
- A spinner that stops before the content arrives, or content that appears after a pause longer than `--for`, can still fool it: check the screenshot, and prefer `wait-for-text` when there is text to wait for.

**When only the screenshot fails, the input was delivered: do not send it again.** The command then exits with status 1 and says so, `Error: Tapped pixel (509.0, 818.0), but the screenshot failed: ...`; with `--json` the error object adds `"inputDelivered": true` next to `code` and `message`. Take the screenshot with `device-use screenshot` and continue from what it shows. When the input itself fails, no screenshot is taken and the error is the usual one.

**Read coordinates off the full-resolution image.** The screenshot is in device pixels (for example 828 × 1792 on iPhone 11), which is exactly what `device-use` expects by default. A landscape screenshot (1792 × 828) works the same way: pass the coordinates as you read them, and `device-use` converts them for the interface's current orientation (see [Landscape](#landscape)). If you inspect a downscaled copy, multiply back carefully — estimating on a 480-pixel-tall thumbnail once missed a dialog button by about 100 pixels. To look closely at one part of the screen, save only that part, at full resolution, instead of shrinking the whole screenshot; it also costs fewer tokens to read:

```bash
# Rows 992-1792 at full width: --region <x>,<y>,<width>,<height> in the screenshot's pixels
device-use screenshot /tmp/bottom.png --region 0,992,828,800 --device <udid>
# Saved the region 0,992,828,800 of the screenshot (828 × 800 pixels) to /tmp/bottom.png on <name>. A pixel (x, y) in it is (x + 0, y + 992) on the screen.
```

Add the region's x and y to a pixel read off the saved PNG before passing it to a command. A region reaching past the screenshot fails with `locationOutOfBounds` and saves nothing; in landscape, give it in the landscape screenshot's pixels. Do not crop with `sips -c … --cropOffset …`: on macOS 27.2 it returns the whole image, without an error, when the offset plus the height equals the image's height.

### Text on the screen

`device-use` reads text off a new screenshot with the Mac's Vision framework. It sends no input to do so.

```bash
device-use find-text --device <udid>                  # every line of text, with its middle pixel
# "General"  pixel (190, 1297)  128 × 40  confidence 1.00
# ...
# Found 31 lines of text on <name>.
device-use find-text "Wi-Fi" --device <udid>          # only the lines that read it
device-use wait-for-text "About" --timeout 5 --device <udid>
# Found "About" at pixel (126.0, 412.0) after 1.85 seconds on <name>.
device-use wait-for-text "Loading" --gone --device <udid>
```

- **Matching** ignores whitespace, letter case and full-width versus half-width characters. A line equal to the text wins over lines that only contain it, so `Photos` finds the line `Photos` and not `Photos will be deleted`. Use the text as it appears on screen, in the device's language.
- **`tap --text` needs exactly one line.** None fails with `textNotFound`; several fail with `multipleTextsMatched`, whose message lists each line with its pixel. Either way nothing is touched. Then pass longer text that only one line reads, or the pixel from the message as coordinates. `<x> <y>` and `--text` exclude each other, and `--text` takes only the default `--space pixels`.
- **`find-text <text>` gives coordinates without acting**: for targets next to a label (the icon above a home screen name, a switch at the end of a row), for `swipe` or `drag`, or to see what recognition read. Several matching lines are all listed, with exit status 0. `--screenshot <path>` saves the screenshot it read (it takes no `--screenshot-delay`); with `--json`, each line in `texts` has `text`, `centerX`, `centerY`, `width`, `height` and `confidence`.
- **`wait-for-text <text>`** reads the screen every quarter of a second until one line reads the text (`--gone`: until none does), 10 seconds by default (`--timeout <seconds>`, 0 reads once). In time, it says how long it took and where the line is; otherwise it fails with `textNotFound`. Several matching lines fail with `multipleTextsMatched` at once. Use it after an action that loads, instead of guessing a `wait` or a `--screenshot-delay`.
- **Recognition is slow now and then.** A screen takes about half a second to read, but up to about a minute (about 30 seconds measured) when the Mac's recognition model has to load: the first time after the Mac starts, and again after a while without recognition. Give such commands time instead of cancelling them. `wait-for-text` always reads the screen once in full, however short `--timeout`, so a slow load does not make it time out.
- **Languages**: Simplified and Traditional Chinese, Japanese, Korean and English (`zh-Hans`, `zh-Hant`, `ja-JP`, `ko-KR`, `en-US`) by default. `--language <code>`, repeatable, replaces the whole list, the most likely first; it goes with `find-text`, `wait-for-text` and `--text`.
- Only text is found: icons, colours and images are not. Check against the screenshot when a label is short or unusual; recognition can misread it.

### Landscape

While the foreground app is in landscape, the screenshot is landscape too (1792 × 828 on iPhone 11, upright as the user sees it). Read the coordinates off it as they are and pass them as they are, with no `--orientation`: by default (`auto`) `device-use` reads the orientation the device's display reports for the interface and converts the coordinates to the native portrait orientation the device takes.

```bash
# The foreground app turns; the screenshot is 1792 × 828, with the landscape hint
device-use orientation landscape-left --device <udid> --screenshot /tmp/screen.png
# (896, 66) read off that screenshot
device-use tap 896 66 --device <udid> --screenshot /tmp/screen.png
# Tapped pixel (896.0, 66.0) in landscape-left on <name>. ...
```

- `screenshot`, like an action run with `--screenshot`, adds `The screenshot is landscape: coordinates read off it are converted to portrait on their own; pass --orientation landscape-left or landscape-right only when the interface has turned since.` With `--json`, `screenshot` reports `"landscape": true` and `"orientation"`, the interface's orientation (`portrait`, `landscape-left`, `landscape-right` or `portrait-upside-down`), read right after the picture (about 0.3 seconds, only with `--json`; when that reading fails the key is left out and the screenshot still succeeds). For about a second after the interface turns the two can disagree; then go by the screenshot's shape and `landscape`.
- The orientation is the interface's, not the device's: an app that does not rotate, and the iPhone home screen, stay portrait after `orientation landscape-left`, and so do their screenshots and coordinates. Go by the screenshot. A device lying flat makes no difference either.
- **Name an orientation only for coordinates read off an older screenshot**, taken before the interface turned (for example, the app has turned back to portrait since): pass the orientation that screenshot was taken in, `portrait`, `landscape-left` (top edge on the left), `landscape-right` (top edge on the right) or `portrait-upside-down` (iPad). A named orientation always wins over the display. To give native portrait coordinates on a landscape interface, pass `--orientation portrait`. `--orientation face-up` or `face-down` is a usage error (exit status 64). Every coordinate command takes the option (`tap`, `double-tap`, `long-press`, `swipe`, `drag`, `pinch`, `rotate`, `touch`), and so does each of those lines in a `run` script.
- **In a `run` script**, each coordinate line without `--orientation` reads the orientation again just before it acts, about 0.3 seconds per line, so a script that turns the interface midway (`orientation`, launching a landscape app, a video) converts each line for the interface at that moment. Lines with a named orientation, and other steps without coordinates (`screenshot` included), read nothing; `find-text` and `tap --text` read it with their own screenshot, and `paste --allow-prompt` only when it taps Allow. A single command does the same: its connection is kept between commands (see [The background process](#the-background-process)), so the orientation it started with may be out of date. Only a command run in its own process (`DEVICE_USE_NO_DAEMON=1`) uses the orientation read when it connected, at no extra cost.
- **Text in landscape**: `tap --text` and `find-text` take their own screenshot, then read the orientation (about 0.3 seconds) and convert for it. In landscape, `find-text` lists each line in the screenshot's own pixels plus `portrait pixel (x, y)` (`portraitCenterX`, `portraitCenterY` in JSON). For about a second after the interface turns, the screenshot can lag behind the display; when their shapes disagree, the command waits a second and tries once more, then fails with `locationOutOfBounds` (`The interface is turning (...); try again.`) and touches nothing. Run it again. `wait-for-text` reports the screenshot's own pixels and takes no `--orientation`.
- A named `--orientation` that does not match the screenshot's shape fails with `locationOutOfBounds` for `tap --text` and `find-text`: `... but --orientation landscape-left is a landscape orientation; leave --orientation out, or pass the orientation the interface is in.` (`find-text --orientation portrait` on a landscape screenshot just lists its own pixels.)
- Bounds are checked in the screenshot's own frame: in landscape on iPhone 11, x runs to 1792 and y to 828. With `--space points`, points are measured in the same turned screen; with `--space normalized`, give fractions of the landscape screenshot.
- The output names the orientation when it is not portrait: `Tapped pixel (896.0, 66.0) in landscape-left`.
- **Before 0.9.0**, coordinates without `--orientation` were read as portrait even in landscape; a script written for that passes `--orientation portrait` now.
- On an iPhone 11 running iOS 27.2.1, in Safari, `tap 896 68` without `--orientation` landed on the address bar in `landscape-left`; in one script, after turning to `landscape-right`, `tap 896 68` and `tap --text apple.com.cn` landed, and after turning back to `portrait`, `tap 411 1680` did. `portrait-upside-down` has not been checked on an iPad.

## 3. Commands

```text
device-use devices [--json]
device-use tap <x> <y> | --text <text>                               --text: the middle of that line on screen
device-use double-tap <x> <y> | --text <text>                        two 50 ms touches, 150 ms apart
device-use long-press <x> <y> | --text <text> [--duration <seconds>] default 0.8
device-use swipe <from-x> <from-y> <to-x> <to-y> [--duration <s>]    default 0.3
device-use drag <from-x> <from-y> <to-x> <to-y> [--hold <s>] [--duration <s>]   defaults 0.5, 1
device-use pinch <x> <y> --scale <factor> [--duration <s>]           >1 zooms in, <1 zooms out
device-use rotate <x> <y> --radians <angle> [--duration <s>]         positive = clockwise, negative = counterclockwise
device-use touch <keyframe> <seconds> [<keyframe> <seconds> ...]     one or two fingers
device-use button home|lock|siri|play-pause|volume-up|volume-down [--duration <s>]
device-use type <text> | --stdin
device-use key <key> [--modifiers command,shift,option,control]
device-use paste <text> | --stdin [--allow-prompt] [--restore-pasteboard]   taps Allow Paste; puts the old pasteboard back
device-use screenshot <path> [--region <x>,<y>,<width>,<height>]     PNG; the folder must exist; --region saves one part
device-use orientation [portrait|landscape-left|landscape-right|portrait-upside-down|face-up|face-down]
device-use install <path/to/MyApp.app>                               a built .app; does not build
device-use launch <bundle-id> [--terminate-existing] [--environment name=value ...] [-- <args>]
device-use terminate <bundle-id>                                     not running is not an error
device-use uninstall <bundle-id>                                     deletes the app and its data; only when asked
device-use open-url <url>                                            with its scheme: https://…, myapp://…
device-use find-text [<text>] [--screenshot <path>]                  lines of text on screen, with their pixels; sends no input
device-use wait-for-text <text> [--timeout <s>] [--gone]            until the text appears (--gone: goes away); default 10 s
device-use wait-for-stable-screen [--for <s>] [--timeout <s>] [--region <x>,<y>,<width>,<height>] [--screenshot <path>]
                                                                     until the screen holds still for --for (1 s); default 10 s
device-use run [<script-file> | -] [--screenshot-each <folder>] [--screenshot-on-failure <path>]   steps from a file or stdin
device-use daemon status [--json] | stop [--all] [--json]           the background process that keeps device connections
```

Every input command also takes `--device <id>` and `--json`. Every one except `devices`, `screenshot`, `run`, `find-text`, `wait-for-text` and `wait-for-stable-screen` takes `--screenshot <path>` and `--screenshot-delay <seconds>` (default 0.5, see [the loop](#2-the-loop-look-compute-act-look-again)); `find-text` takes only `--screenshot <path>`, which saves the screenshot it read, and `wait-for-stable-screen` the same, saving the still screenshot it ended on. Coordinate commands, and `find-text`, take `--orientation auto|portrait|landscape-left|landscape-right|portrait-upside-down` (default `auto`, the interface's orientation; see [Landscape](#landscape)); coordinate commands also take `--space pixels|points|normalized` (default `pixels`). `find-text`, `wait-for-text` and `--text` take `--language <code>`, see [Text on the screen](#text-on-the-screen).

- **Coordinates** are measured from the top-left corner of the screen as the screenshot shows it, landscape included (see [Landscape](#landscape)). `points` are UIKit points (pixels ÷ scale); `normalized` are fractions from 0 to 1. Locations off the screen fail with `locationOutOfBounds` and send nothing. `tap`, `double-tap` and `long-press` take `--text <text>` instead of `<x> <y>`.
- **Scrolling**: to move content down the page, swipe upwards (from a larger y to a smaller one). Paging sideways on the home screen: `swipe 700 900 100 900`.
- **Drag versus swipe**: `drag` holds still first (`--hold`, default 0.5 s) so the app picks the item up, then moves without lifting; use it to reorder a list or move an icon. `swipe` starts moving at once; use it to scroll.
- **Keyframes** for `touch`: `x,y` for one finger or `x,y+x,y` for two (no spaces), each followed by the seconds the fingers take to reach the next keyframe; after the last keyframe, the seconds before they lift (0 lifts at once). Every keyframe places the same number of fingers, at most two. Two fingers sliding up together: `touch 300,1400+528,1400 0.4 300,600+528,600 0`.
- **Home** returns to the home screen from any app (also on devices without a Home button).
- **Orientation**: `orientation landscape-left` makes the device report landscape so the foreground app rotates (the iPhone home screen never does); `orientation` alone prints it. The device keeps the set orientation, so set `portrait` again when you are done. Coordinates follow the interface, not this setting: once the app has turned, they are read in landscape, as in [Landscape](#landscape).
- **Apps**: `launch` brings a running app to the foreground and ignores new arguments and environment; pass `--terminate-existing` for a fresh start. Words after `--` go to the app, so put `--device` and `--screenshot` before it. `install` replaces an installed copy of the same app. `uninstall` removes the app with its data and asks nothing: use it only when the user asked for it (for example to test a first launch), and do not use it to get rid of an app that misbehaves. `open-url` opens the URL in the app registered for its scheme and brings that app to the foreground; when no app handles the scheme it fails with `devicectlFailed` and devicectl's `Unable to determine the default application for the specified URL`.
- **Keys** for `key`: `return`, `escape`, `delete` (backspace), `tab`, `space`, `forward-delete`, `home`, `end`, `page-up`, `page-down`, `up`, `down`, `left`, `right`, or one character typed without Shift (`a`, `/`, `1`). Select all and delete: `key a --modifiers command`, then `key delete`.
- Put `--` before text that starts with a hyphen: `device-use type -- -flag`.

With `--json`, each command prints `{"ok": true, "data": {...}}` or `{"ok": false, "error": {"code": "...", "message": "..."}}`. Exit status: 0 success, 64 usage error, 1 any other failure.

How long a command takes, on an iPhone 11: the first one after the background process starts (see below) about two seconds, to start it, connect, and wait half a second before the first input of each kind (touch, keys, hardware buttons) while the device sets up its input service; after that about a quarter of a second plus what the command does: about 0.3 seconds each time the interface's orientation is read (every coordinate command without `--orientation`, see [Landscape](#landscape)), so a `tap` takes about half a second; about half a second for each reading of the screen in `find-text`, `wait-for-text`, `--text` and `paste --allow-prompt` (see [Text on the screen](#text-on-the-screen) for the slow ones); 0.55 to 0.9 seconds for each screenshot `wait-for-stable-screen` takes (on a still screen, three screenshots with the default `--for 1`: about 1.7 to 2.7 seconds). At most every 30 seconds, a command that sends input spends about 0.4 seconds more checking the device's input service. A command that runs in its own process pays about a second to connect and the half second before each kind of input every time.

### The background process

Since 0.11.0, every command but `devices` and `daemon` runs in a background process that the first of them starts. It keeps one connection to each device open between commands, so later commands skip connecting and the device's input service no longer wears down from command to command (see [section 5](#5-when-a-command-fails)). There is nothing to start or stop:

- It exits ten minutes after its last command, and when a device connection goes bad (the command that finds it runs on its own, and the next one starts a new background process). Each `device-use` executable has its own; a rebuilt or reinstalled binary starts a new one, and the old one exits on its own.
- Output, exit status and files are the same as when a command runs on its own; relative paths and `--stdin` work as in the shell that ran it.
- When it cannot be used, the command runs in its own process and says so on standard error: `device-use: the background process is unavailable (<reason>); running this command on its own.` The result is the same, only slower. Set `DEVICE_USE_NO_DAEMON=1` to run every command that way.
- `device-use daemon status` lists the background processes running for this user: process, version, executable, how long it has run, and the devices it holds a connection to (`--json` for an object); one that is `exiting once its commands end` has handed its place to a new one and only finishes what it runs. `device-use daemon stop` stops this executable's one, cancelling a command running in it (one that does not end within 5 seconds is killed); `--all` stops every one.
- **After restarting `dtuhidd` or the device yourself, run `device-use daemon stop` before the next command** (for `dtuhidd`, once its old pid is gone, as in [section 5](#5-when-a-command-fails)). The background process notices a restarted input service at its next check, up to 30 seconds later, and touches it sends before then are dropped without an error.
- `resultUnknown` means the background process went away, or was stopped, in the middle of a command, so whether its input arrived is not known: take a screenshot before sending it again. A command it had not started yet runs on its own instead.

### Several steps over one connection: `run`

When you already know the next few steps (tap a field, type, press return, wait for the result, scroll), put them in a script for `device-use run`. It checks the whole script before sending anything, runs the steps back to back without a round trip through the shell, and stops at the first step that fails.

```bash
device-use run --device <udid> <<'EOF'
launch com.apple.Preferences --terminate-existing
wait-for-text General --timeout 5   # until Settings shows its list
tap --text General
wait-for-text About --timeout 5
tap --text About --screenshot /tmp/screen.png
EOF
```

- Each line is a subcommand without the `device-use` prefix: `tap`, `double-tap`, `long-press`, `swipe`, `drag`, `pinch`, `rotate`, `touch`, `button`, `type`, `key`, `paste`, `screenshot`, `orientation`, `install`, `launch`, `terminate`, `uninstall`, `open-url`, `find-text`, `wait-for-text`, `wait-for-stable-screen`, with the same arguments and options, including `--screenshot` and `--screenshot-delay` on the steps that send input. `wait <seconds>` pauses without sending input; prefer `wait-for-text` when the next screen shows a known text, so the script waits as long as the screen takes and stops (exit status 1, `textNotFound`) when it never comes.
- Words split like a shell, with no expansions: quote text that contains spaces, and an unquoted `#` at the start of a word begins a comment. `\n` inside quotes is not a newline; use `key return`.
- `--device` and `--json` go on `run`, not on the lines, and `--stdin` is not available in a script. A script can also come from a file: `device-use run steps.txt --device <udid>`.
- The whole script is checked before anything is sent: a mistake on any line exits with status 64 and `line N: ...`.
- The run stops at the first step that fails (exit status 1); the error names the line and says how many steps ran. With `--json`, the error object adds `line` and `completedSteps`, and success lists every step, with `screenshot` on the steps that saved one. When only a line's `--screenshot` failed, that line is not counted in `completedSteps` but its input was delivered (`"inputDelivered": true`): continue after that line, do not run it again.
- **See what each step did**: `run --screenshot-each <folder>` saves a screenshot after every step but `wait` as `<folder>/line-<N>.png` (N padded to the last line's digits, so `line-03.png` in a 14-line script): a copy of a full screenshot the line saved itself when it did (its `--screenshot`, a `screenshot` line without `--region`, `find-text` or `wait-for-stable-screen` with `--screenshot`), otherwise taken 0.5 seconds after a step that sends input and at once after one that only reads the screen. It costs about 0.55 seconds per step, plus the half second. Each step's line adds `Saved the step screenshot to …` (`stepScreenshot` in JSON). Use it for scripts whose steps you cannot check one by one, and read the pictures when the outcome looks wrong. When a step screenshot itself fails, the run stops there as if that line failed; a line that sent input says so (`"inputDelivered": true`): do not send it again.
- **See what a failure left on screen**: `run --screenshot-on-failure <path>` takes a screenshot right after the step that failed; with only `--screenshot-each`, it goes to `<folder>/line-<N>-failed.png`. The error ends with `Saved a screenshot taken after the failure to <path>.` (`failureScreenshot` in JSON), or says the screenshot failed too; the error code stays the step's. The folder and the path's folder must exist (exit status 64 otherwise, before anything is sent).
- A script has no conditions: `wait-for-text` and `tap --text` let it wait for a screen and tap what is on it, but a step that fails stops the run. Batch only steps whose outcome you are sure of. When the next step depends on what appears (a dialog that may or may not show, a list whose entries you do not know), end the script there, with `--screenshot` on its last line, and continue with a new one after reading it. Write `paste` with `--allow-prompt` in a script; without it, put the `paste` last.
- **Guard a coordinate tap that only makes sense on one screen.** A tap by coordinates lands on whatever is there now: a ✓ that turned into a back button is tapped all the same, and the script goes on. Put `wait-for-text "<text that proves the screen is right>" --timeout 0` on the line before it (a title or label you saw on the screenshot): it reads the screen once and stops the script with `textNotFound` when the text is missing. `tap --text` guards itself the same way.

## 4. Entering text

| | `type` | `paste` |
|---|---|---|
| How | Presses the keys of a US keyboard, with Shift where needed | Writes the device pasteboard, then presses Command-V |
| Goes through the input method | Yes | No |
| Characters | ASCII letters, digits, punctuation, space, tab, newline | Anything, including CJK and emoji |
| Side effects | None | Replaces the device's pasteboard (`--restore-pasteboard` puts it back); may trigger a system prompt (`--allow-prompt` answers it) |

- **`type` follows the active keyboard.** With a Chinese or Japanese input method active, typed letters become composition candidates, not text. Text a US keyboard cannot type fails with `unsupportedCharacter` before any key is sent.
- **To type ASCII under a Chinese or Japanese input method, switch to the English keyboard for a moment** instead of pasting everything. `key space --modifiers control` switches to the input method used before the current one, as Control-Space does on a hardware keyboard: on an iPhone 11 with iOS 27.2.1, from 简体拼音 to English (US) and, pressed again, back. Clear any composition first with `key escape`. A list of input methods flashes in the middle of the screen and the space bar's corner label changes (拼 for pinyin, A for English); typing right after works. Switch back when you are done: the active keyboard is the user's. Because it toggles between the last two, check the label on a screenshot before typing when you are not sure which one is active. Whether the shortcut works depends on the app: in some custom text views it does nothing (the space bar's label stays the same); then tap the globe key at the bottom left of the keyboard instead, which does the same.
- **While the input method is composing** (underlined candidate text in the field), a shortcut such as `key a --modifiers command` only commits the composition; it does not select all. Commit or clear the composition first, or use `paste`.
- **Pass `--allow-prompt` to every `paste`.** An app may answer a paste with a system prompt: “<App>” would like to paste from “dtpasteboardd” (the developer pasteboard service devicectl writes through), with “Allow Paste” and “Don't Allow Paste”, and the text appears only after Allow. **It comes on every paste, not only the first**: the text always arrives through `dtpasteboardd`, so to the app every paste comes from another app. While it is up, the keyboard goes down and comes back up after Allow, which disturbs a screen that follows the keyboard; check such screens after the paste, not during it. With `--allow-prompt`, half a second after Command-V the command reads the screen; when a line mentions `dtpasteboardd`, it taps the line that reads exactly “Allow Paste” (or 允许粘贴, 允許貼上, ペーストを許可, 붙여넣기 허용), never “Don't Allow Paste”. The output says which happened: `Pasted 2 characters and allowed the paste prompt` or `Pasted 2 characters without a paste prompt` (with `--json`, `pasteOutcome` has `promptAppeared` and `promptAllowed`).
- **In landscape too, and upside down on an iPad**: before tapping Allow, the command reads the interface's orientation (about 0.3 seconds) and taps Allow where it is, retrying once a second later if the interface is still turning. Without a prompt it reads nothing more.
- **When the prompt is there but Allow cannot be tapped**, the command fails (`textNotFound` when no line reads an Allow label, `multipleTextsMatched` when several do, `locationOutOfBounds` when the interface was still turning) and taps nothing. The message starts with `The text was written to the pasteboard and Command-V was sent`: do not paste again; take a screenshot and tap “Allow Paste” yourself (`tap --text "Allow Paste"`).
- **Pass `--restore-pasteboard` when the user's pasteboard must survive**, which is whenever the device is not a test device you were told to use freely. Before writing, the command saves the device pasteboard to a Mac pasteboard of its own (the Mac's own pasteboard is untouched), and writes it back once the paste went through: when there was no prompt, or once `--allow-prompt` tapped Allow. When the first reading finds no prompt, it reads the screen again half a second later, so a prompt that is slow to come up is not answered with the restored content; one that comes up later than that can still be missed. The output adds `and restored the pasteboard` (`pasteboardRestored` in JSON). An empty pasteboard cannot be put back as empty: devicectl leaves one empty text item instead, and the output says `emptied the pasteboard again` with a note (`"pasteboardWasEmpty": true` in JSON). Without `--allow-prompt`, a prompt that is still waiting keeps the pasteboard from being restored, because the app has not read the pasted text yet: the output says `left the paste prompt waiting without restoring the pasteboard`, and the device pasteboard keeps the pasted text. Use both options together: `paste "<text>" --allow-prompt --restore-pasteboard`.
- **Restored content still comes from `dtpasteboardd`** as far as apps can tell: when the user later pastes it by hand, the app asks again whether it may paste from “dtpasteboardd” (seen in Settings' search field). Restoring has been checked only with text on the pasteboard; whether images, several items or sensitive content such as passwords come back complete is not known. When the user's pasteboard matters beyond text, say so instead of promising it comes back unchanged.
- **The user can turn the prompt off for one app**: Settings › Apps › <the app> › Paste from Other Apps › Allow (on a Chinese device, 设置 › App › <App 名> › 从其他 App 粘贴 › 允许; the Apps row is far down the Settings list). It is the user's setting: suggest it when many pastes are coming, do not change it yourself.
- A text field must have keyboard focus: tap it first.

## 5. When a command fails

| Code | What happened | Next step |
|---|---|---|
| `deviceNotFound` | No physical device matched, or none is connected | Run `devices`; pass `--device <udid>`; ask the user to connect and unlock it |
| `multipleDevicesMatched` | The identifier or the automatic choice matched several devices | Pass the UDID |
| `deviceNotConnected` | CoreDevice could not open a connection | Ask the user to check the cable, unlock the device and trust the Mac |
| `inputUnavailable` | Connected without remote input | Device locked, Developer Mode off, or developer disk image not mounted; opening Xcode's Devices window or Device Hub mounts it |
| `devicectlFailed` | devicectl failed, often while opening the tunnel ("The tunnel connection failed", "The device disconnected immediately after connecting"); for `open-url`, also when no app handles the URL ("Unable to determine the default application for the specified URL") | Run the same command once more; this failure is intermittent. If it repeats, report it. For an `open-url` that no app handles, check the scheme instead of retrying. If the message says `but the screenshot failed` (`inputDelivered` with `--json`), the input already arrived: take a `screenshot` instead of repeating the action. For `paste --restore-pasteboard`, the message says whether anything was pasted and what the pasteboard holds now: when writing the text or sending Command-V failed, it says `Nothing was pasted, and the device pasteboard was restored` (`emptied again, as it was before` for a pasteboard that was empty; or that the pasteboard may hold the pasted text, when restoring failed too) |
| `locationOutOfBounds` | Coordinates off the screen, or a two-finger gesture too close to an edge; for `tap --text`, `find-text` and `paste --allow-prompt`, the interface was still turning (the message says so), or a named `--orientation` does not match the screenshot; for `--region`, the region reaches past the screenshot (the message gives its size) | Recompute from the screenshot; check `--space`. While turning, run it again. For a mismatch, leave `--orientation` out. For a region, fit it inside the size given, in landscape in the landscape screenshot's pixels |
| `unsupportedCharacter` | `type` got a character a US keyboard cannot type | Use `paste` |
| `applicationNotFound` | `launch`, `terminate` or `uninstall` named a bundle identifier that is not installed | Check the identifier; `install` the app first. After `uninstall`, the app is gone, so this is expected |
| `coreDeviceFailed` | CoreDevice rejected an event | Retry once; if it repeats, report the message. For `paste --restore-pasteboard`, the message says whether anything was pasted and what the pasteboard holds now |
| `textNotFound` | No line on the screen reads the text (`find-text`, `--text`); `wait-for-text` timed out; `paste --allow-prompt` saw the prompt but no Allow label | Run `find-text` to see what was read and use the text as recognized, or coordinates; raise `--timeout`. For `paste`, the text was sent: tap Allow yourself, do not paste again |
| `multipleTextsMatched` | Several lines read the text; the message lists each with its pixel | Use longer text that only one line reads, or the pixel from the message as coordinates. Nothing was touched |
| `textRecognitionFailed` | Vision could not read the screenshot | Retry once; if it repeats, report the message and work from the screenshot |
| `screenNotStable` | `wait-for-stable-screen` saw the screen keep changing until `--timeout`; the message gives the last change's pixels as `x,y,width,height` | Take a screenshot to see what moves. If it is unrelated (a video, a timer, an animated banner), pass `--region` around the part that matters; if it is still loading, raise `--timeout` |
| `resultUnknown` | The background process that runs `device-use` commands went away, or was stopped (`daemon stop`), while running this one, so whether its input reached the device is not known | Take a screenshot and decide from it; do not send the same input again blindly |

**Touches report success but nothing happens, while `button home` and screenshots still work**: the device's remote input service, `dtuhidd`, has slowed down. It keeps a little state from every connection and takes the touch screen of each new connection more slowly, until a short command ends before its touches are delivered. Keys go next; hardware buttons last. Since 0.11.0 commands share one connection per device through the [background process](#the-background-process), so it no longer builds up from command to command; 0.10.1 met it after several hundred commands, 0.10.0 after about a hundred, and commands run with `DEVICE_USE_NO_DAEMON=1` still add up. Unplugging the cable does not help. Tell the user, and with their agreement restart the service, which the device starts again on the next connection (it also ends a Device Hub session with that device):

```bash
devicectl_path=/Library/Developer/PrivateFrameworks/CoreDevice.framework/Versions/A/Resources/bin/devicectl
"$devicectl_path" device info processes --device <udid> | grep dtuhidd   # the number before the path is its pid
"$devicectl_path" device process signal --device <udid> --pid <pid> --signal SIGTERM
# It keeps running for a second or more; a command sent meanwhile is lost. Wait until that pid is gone:
while "$devicectl_path" device info processes --device <udid> | grep -q "^<pid> .*dtuhidd"; do sleep 1; done
device-use daemon stop
```

Then tap again and check the screenshot. Restarting the device clears it too; run `device-use daemon stop` after that as well.

More symptoms and their causes are in `references/troubleshooting.md`.

## 6. What it cannot do

- The view hierarchy and element lookup: work from screenshots and the text read off them. Targets without text (icons, switches, images) need coordinates.
- Tapping app names on the home screen: they do not respond; use `launch` or the icon.
- Knowing which way the interface was turned for an older screenshot: coordinates are converted for the interface as it is now, so for a screenshot taken before it turned, name that screenshot's orientation, as in [Landscape](#landscape).
- Simulators: use `sim-use`.
- iPad pointer and trackpad, Digital Crown, or devices reached only over Wi‑Fi (untested).

## 7. From Swift

The same input is available as a library, `DeviceUse` from the swift-device-use package: `let session = try await InputSession(device: "<udid>")`, then `tap(at:)`, `doubleTap(at:)`, `swipe(from:to:duration:)`, `press(at:forDuration:thenDragTo:duration:)`, `touch(through:)`, `screenshot()`, `orientation`, `setOrientation(_:)`, `installApplication(at:)`, `launchApplication(bundleIdentifier:arguments:environment:terminatingExisting:)`, `terminateApplication(bundleIdentifier:)`, `uninstallApplication(bundleIdentifier:)`, `open(_:)` (a `URL`), `press(_:)`, `typeText(_:)`, `typeKey(_:modifierFlags:)`, `paste(_:options:)` (with `[.allowingPrompt, .restoringPasteboard]`, returning a `PasteOutcome`), `locateText(_:languages:)`, `waitForText(_:timeout:languages:)`, `waitForTextToDisappear(_:timeout:languages:)` and `waitForStableScreen(for:timeout:in:)` (returning the last, still `Screenshot`); a `Screenshot` reads its own text with `recognizedText(languages:)`, and a `RecognizedText` gives its touch point with `location(orientation:)`. Locations are `.pixels(x:y:)`, `.points(x:y:)` or `.normalized(x:y:)`, each with an optional `orientation:` such as `.landscapeLeft` for a landscape screenshot; the library does not pick it on its own (the default is `.portrait`), so read `screenOrientation` (from the device, about 0.3 seconds) or `screenOrientationAtStart` and pass it. Reuse one session for a sequence of actions; the connection cost is then paid once. See the package README and `Documentations/Guides/CommandLineUsage.md`.
