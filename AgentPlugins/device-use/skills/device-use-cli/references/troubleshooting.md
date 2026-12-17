# device-use troubleshooting

Symptoms seen while driving real devices, with what causes them. Verified on iOS 27.2.1 (iPhone 11) with CoreDevice 689.2.

## `device-use: command not found`

The tool is not installed under this name. Up to 0.3.0 it was called `device-input`, so an older installation leaves only `~/.local/bin/device-input` behind. Ask the user to install `device-use`: `brew install mx-iris/tap/device-use`, or from their swift-device-use checkout (`Install device-use.command`, or `swift build -c release`); the old `device-input` link can then be deleted.

## A subcommand or option from the skill is rejected

`device-use screenshot /tmp/screen.png --device <udid>` fails with `Unknown option '--device'` or `unexpected arguments`, or `device-use tap 896 66 --orientation landscape-left` fails with `Unknown option '--orientation'`, or `device-use tap 509 818 --screenshot /tmp/screen.png` fails with `Unknown option '--screenshot'`: the `device-use` on the PATH is older than the skill and does not have that subcommand or option. `device-use --version` shows which one it is; the skill needs 0.11.0 or later. Ask the user to upgrade it: `brew upgrade device-use` when Homebrew installed it (`which device-use` points into the Homebrew prefix), otherwise a rebuild from their swift-device-use checkout (`Install device-use.command`, or `swift build -c release`). Current builds name the problem instead: `Unknown subcommand 'screenshotx'; the subcommands are …`. A 0.10.x build answers `daemon status` with `Unknown subcommand 'daemon'`, because the background process arrived in 0.11.0. A 0.9.0 build answers `wait-for-stable-screen` with `Unknown subcommand 'wait-for-stable-screen'`, and rejects `screenshot --region` and `run --screenshot-each` or `--screenshot-on-failure`, because they arrived in 0.10.0. A 0.8.0 build accepts everything but `--orientation auto`, yet reads coordinates without `--orientation` as portrait even when the interface is in landscape, so its taps land in the wrong place: check the version before working in landscape. A 0.7.0 build answers `find-text` and `wait-for-text` that way too (`Unknown subcommand 'find-text'`), and rejects `--text`, `--allow-prompt` and `--restore-pasteboard`, because they arrived in 0.8.0; a 0.6.0 build does the same for `open-url` and `uninstall`. The fix is the same upgrade.

## The skill describes an older version than `device-use --version` prints

The installed plugin is out of date: Claude Code and Codex refresh a plugin from another marketplace only when asked, so the command line can be several versions ahead of the skill that teaches it. Tell the user once how to update (Claude Code: `claude plugin marketplace update swift-device-use`, then `claude plugin update device-use@swift-device-use` and a new session; Codex: `codex plugin marketplace upgrade swift-device-use`, then `codex plugin add device-use@swift-device-use`), and go on with what the skill describes. `device-use <subcommand> --help` shows the options the skill does not know yet. Each Claude Code configuration (`CLAUDE_CONFIG_DIR`) and each project-scope installation keeps its own copy and version; in one that still loads the old skill, run `/plugin` in a session that uses it.

## The command says no device is connected, but the iPhone is plugged in

CoreDevice reports a device as connected only while it has a tunnel to it. The tunnel opens on demand (any device-targeted devicectl command, or an input session) and closes after a while idle, so a plugged-in iPhone usually lists as not connected. With `--device <udid>` the command reconnects it. Without `--device`, the automatic choice uses "connected now, or last connected by cable"; if CoreDevice last reached the device over the network, it is not a candidate. Pass `--device`.

## `devices` says "last via network" although the cable is attached

The transport shown is the one CoreDevice's last tunnel used. It may tunnel over the local network to a device that is plugged in, and it keeps "cable" after the device is unplugged. It is a hint, not a cable sensor.

## Pasted text did not appear

1. Screenshot: a system alert asking whether the app may paste from “dtpasteboardd” is waiting. It comes on every paste, not only the first. Tap “Allow Paste” (`tap --text "Allow Paste"`), and pass `--allow-prompt` to later pastes so they answer it themselves; the user can turn the alert off for that app in Settings › Apps › <the app> › Paste from Other Apps. If `paste --allow-prompt` failed with a message that starts `The text was written to the pasteboard and Command-V was sent`, the prompt was there but its Allow button could not be read or tapped: tap it yourself, do not paste again.
2. No alert: the field did not have keyboard focus. Tap the field, then paste again.
3. Text appeared next to old text: the field was not empty. Select all (`key a --modifiers command`) and delete first — after any input-method composition has been committed.

## The pasteboard holds the pasted text after `--restore-pasteboard`

- The output said `left the paste prompt waiting without restoring the pasteboard`: `--allow-prompt` was missing, and the prompt was still waiting for Allow, so the app had not read the text yet and restoring would have pasted the old content instead. Tap Allow, then put the user's content back only if you know it; next time pass both options.
- The command failed while restoring (`The text was pasted, but the device pasteboard could not be restored`): devicectl failed on `pasteboard transfer`. The saved copy is gone; tell the user what their pasteboard holds now.
- The pasteboard was empty before: devicectl cannot empty it, so restoring leaves one empty text item (the output says `emptied the pasteboard again`). Pasting it inserts nothing. A 0.10.0 build said `restored the pasteboard` here and left the pasted text, because devicectl writes nothing back from an empty Mac pasteboard.
- Restoring has been checked only with text. Images, several items and sensitive types such as passwords may not come back complete. The restored content counts as pasted from “dtpasteboardd”: the next time the user pastes it, the app asks again.

## `tap --text` touched an app name on the home screen and nothing opened

App names under home screen icons are labels, not buttons: touching them does nothing. Start the app with `launch <bundle-id>`, or read the name's pixel with `find-text <name>` and tap the icon above it, at the height you read off the screenshot. Text inside apps (buttons, list rows, links, tabs) responds as expected.

## `find-text` or `tap --text` does not find text that is on the screen

- Run `find-text` without text to list what recognition read. Short labels can be misread or merged with a neighbour; use the text as read, a longer part of the line, or coordinates.
- The text is in a language outside the default list (Simplified and Traditional Chinese, Japanese, Korean, English): pass `--language` with its code, most likely first. The option replaces the whole list, so add the others the screen mixes in.
- Matching ignores whitespace, letter case and character width, but not accents: write `é` where the screen shows it.
- Icons, symbols and text drawn inside images are not reliable targets; read coordinates off the screenshot.
- The screen was still changing: `wait-for-text` waits until the text is there.

## A text command took half a minute

`find-text`, `wait-for-text`, `--text` and `paste --allow-prompt` read the screen with the Mac's Vision framework. A reading takes about half a second, but when the recognition model has to load it takes up to about a minute (27 to 30 seconds measured): the first time after the Mac starts, and again after the Mac has gone a while without recognizing text. It is not a hang; let the command finish. `wait-for-text` reads the screen once in full however short its `--timeout`, so the load does not make it time out, but the command takes that long.

## Taps, swipes and drags report success but change nothing

Hardware buttons (`button home`) and screenshots still work, and unplugging the cable does not help; another app, a new connection and two-finger touches fail the same way. Before that, taps had needed a second try now and then.

The device's remote input service, `dtuhidd`, keeps one connection to the system's event server from every session and never closes it. Each new session's virtual touch screen is then taken over more slowly: on an iPhone 11 with iOS 27.2.1, 36 ms after a restart and 152 ms after about 110 sessions, and a tap command stays connected about 145 ms. Touches sent before the takeover wait in a queue, and when the command disconnects first they are dropped without an error. The touch screen is set up after the keyboard and the buttons, so touch fails first, keys later.

Since 0.11.0 commands run in a background process that keeps one connection per device, so a whole working session opens only a couple of sessions on the device (300 separate taps opened two). Before that every command opened its own: 0.10.1 waits half a second before the first input of each kind, which holds until several hundred sessions since `dtuhidd` started, and a 0.10.0 build failed after about a hundred. Commands run with `DEVICE_USE_NO_DAEMON=1` still open one each. To clear it, with the user's agreement (it also ends a Device Hub session with that device), restart `dtuhidd`; the device starts it again on the next connection:

```bash
devicectl_path=/Library/Developer/PrivateFrameworks/CoreDevice.framework/Versions/A/Resources/bin/devicectl
"$devicectl_path" device info processes --device <udid> | grep dtuhidd   # the number before the path is its pid
"$devicectl_path" device process signal --device <udid> --pid <pid> --signal SIGTERM
while "$devicectl_path" device info processes --device <udid> | grep -q "^<pid> .*dtuhidd"; do sleep 1; done
```

The old `dtuhidd` goes on running for a second or more after SIGTERM, and a command that connects to it meanwhile is lost without an error (seen on an iPhone 11: a tap three seconds after SIGTERM did nothing); the loop waits until its pid is gone. Then run `device-use daemon stop`, so the next command connects anew (see the next section). Restarting the device clears it too.

## Touches report success but change nothing right after `dtuhidd` or the device restarted

The background process's connection went with the old `dtuhidd`: CoreDevice keeps sending into it without an error, and a new session in the same process gets the same connection back. Before a command that sends input, the background process compares `dtuhidd`'s process identifier with the one it connected to, at most every 30 seconds; when it changed, it runs that command on its own (with the notice in the next section) and exits, and the next command starts a new background process. Input sent between the restart and that check is dropped. After restarting `dtuhidd` or the device, run `device-use daemon stop` before the next command.

## A command prints `device-use: the background process is unavailable (…); running this command on its own.`

The command ran in its own process instead, with the same result, only about a second slower. The reason in brackets says why:

- `The remote input service on <device> restarted (dtuhidd <old> → <new>); …` or `The connection to <device> was lost; …`: the background process found its connection to that device stale and exits; the next command starts a new one. Nothing to do.
- `The background process is stopping.` or `The background process closed the connection before taking the command.`: it was exiting (ten minutes idle, `daemon stop`, or a stale connection) as the command came, so the command never ran there; the next command starts a new one.
- `The background process did not take the command within 10.0 seconds.`: it is stopped (SIGSTOP, a debugger) or stuck. `device-use daemon stop` ends it (it is killed if it does not end within 5 seconds); the next command starts a new one.
- `The background process did not start within …; its log is /tmp/device-use-<uid>/<digest>.log.`: read that log. If every command says this, tell the user; `DEVICE_USE_NO_DAEMON=1` runs every command on its own meanwhile.
- `/tmp/device-use-<uid> is not a folder …` or `… belongs to user …`: something else owns the folder where background processes keep their sockets. Tell the user; do not delete it yourself.

## A command fails with `resultUnknown`

The background process ended while running the command (it crashed, or someone ran `daemon stop` or killed it), so whether the input reached the device is not known. A command it had not started yet is never reported this way: the client runs that one itself. Take a screenshot and decide from it; do not resend the input blindly. `device-use daemon status` shows whether a background process runs now; the next command starts one when none does.

## Typed letters turned into Chinese or Japanese candidates

The device's active keyboard is a Chinese or Japanese input method, and `type` presses keys exactly as a hardware keyboard would. Clear the candidates with `key escape`, switch to the previous input method with `key space --modifiers control` (on an iPhone 11 with iOS 27.2.1, 简体拼音 to English (US); the space bar's corner label turns from 拼 to A), type, then press it again to switch back. Some apps' custom text views ignore the shortcut; tap the globe key at the bottom left of the keyboard instead. Switching this way changes no setting, but the active keyboard is the user's: leave it as you found it. For text a US keyboard cannot type, use `paste`.

## A tap landed in the wrong place

- The coordinates came from a downscaled image. Re-read them on the full-resolution screenshot; to look closely, save one part with `screenshot <path> --region <x>,<y>,<width>,<height>` and add x and y to what you read off it. Do not crop with `sips -c … --cropOffset …`: when the offset plus the height equals the image's height, it returns the whole image without an error.
- A script tapped by coordinates after the screen had changed (a ✓ that became a back button): put `wait-for-text "<text the right screen shows>" --timeout 0` before such a tap so the script stops instead, and run it with `--screenshot-each <folder>` to see each step afterwards.
- The interface turned between the screenshot and the tap (an app launched in landscape, the user or a script changed the orientation, a video went full screen): coordinates without `--orientation` are converted for the interface as it is now, not as the screenshot shows it. Take a new screenshot and read the coordinates again, or pass the orientation the older screenshot was taken in.
- `--orientation` named the wrong orientation: `landscape-left` and `landscape-right` mirror each other, and an app that does not rotate, like the iPhone home screen, stays portrait after `orientation landscape-left`. Leave `--orientation` out unless the coordinates come from a screenshot taken before the interface turned.
- The `device-use` on the PATH is 0.8.0 or older: it reads coordinates without `--orientation` as portrait even in landscape. `device-use --version` tells; ask the user to upgrade it.
- `--space` does not match the numbers: points are pixels divided by the screen scale (2 or 3).

## `wait-for-stable-screen` fails with `screenNotStable`, or returns too early

- **It fails**: something on screen kept changing. The message gives the last change as `x,y,width,height`; take a screenshot and look there. A video, a running timer, a carousel or an animated banner never holds still: pass `--region` around the part you are waiting for. A result still loading: raise `--timeout`.
- **It returned while the result was still loading**: the app paused longer than `--for` (default 1 second) between showing a spinner and the result, or the spinner stopped before the content came. Raise `--for`, or wait for a text you know with `wait-for-text`.
- Changes smaller than 0.03% of the screenshot do not count, so a blinking text cursor or the status bar clock never keeps it waiting; a change that small in the part you wait for is not seen either.
- Each screenshot takes 0.55 to 0.9 seconds, depending on how busy the device and the Mac are, and a still screen needs three of them with the default `--for 1`. A build of `device-use` in the debug configuration compares pixels much more slowly (about 3 to 5 seconds on a still screen); the installer builds the release configuration.

## A shortcut did nothing

- Input-method composition was in progress: the shortcut committed it instead.
- The focused view does not handle that shortcut. Hardware-keyboard shortcuts work only where the app supports them.

## devicectl fails while opening the tunnel

Messages such as "The tunnel connection failed while the system tried to connect to the device" or "The device disconnected immediately after connecting" come from devicectl, before any input is sent. They are intermittent (about 2 in 9 session starts in one measurement) and the cause is not known. Run the command once more. If it keeps failing, ask the user to unplug and reconnect the device or to unlock it.

## Every command takes a second or more

Normally only the first command after the background process starts takes that long (about two seconds); later ones take about a quarter of a second plus what they do, half a second for a `tap`. When every command is slow:

- It runs in its own process: `DEVICE_USE_NO_DAEMON` is set, or each command prints `the background process is unavailable` (see that section). Such a command lists devices, reads the screen size and opens the CoreDevice connection, about a second, and waits half a second more before the first input of each kind (touch, keys, hardware buttons) while the device sets up its input service.
- Each command is a different `device-use` executable or build, so each starts its own background process: check `device-use daemon status`.
- It reads the screen: a reading of text takes about half a second, and sometimes half a minute (see “A text command took half a minute”).

The input itself takes milliseconds plus the gesture's duration. For a sequence of steps whose outcome you already know, a script for `device-use run` also saves the round trip through the shell between steps; the Swift library can reuse one session.

## A binary built from the package fails at launch with a dyld "Symbol not found" error

Xcode was updated and the private CoreDevice framework changed. With Homebrew, `brew upgrade device-use` brings a build for the new Xcode once one is released; tell the user if there is none yet. In a swift-device-use checkout, run `Scripts/GenerateCoreDeviceStub.sh verify` to see which symbols are gone, then update the hand-written interface.
