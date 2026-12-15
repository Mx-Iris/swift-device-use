# device-use troubleshooting

Symptoms seen while driving real devices, with what causes them. Verified on iOS 27.2.1 (iPhone 11) with CoreDevice 689.2.

## `device-use: command not found`

The tool is not installed under this name. Up to 0.3.0 it was called `device-input`, so an older installation leaves only `~/.local/bin/device-input` behind. Ask the user to install `device-use` from their swift-device-use checkout (`Install device-use.command`, or `swift build -c release`); the old `device-input` link can then be deleted.

## A subcommand or option from the skill is rejected

`device-use screenshot /tmp/screen.png --device <udid>` fails with `Unknown option '--device'` or `unexpected arguments`, or `device-use tap 896 66 --orientation landscape-left` fails with `Unknown option '--orientation'`, or `device-use tap 509 818 --screenshot /tmp/screen.png` fails with `Unknown option '--screenshot'`: the `device-use` on the PATH is older than the skill and does not have that subcommand or option. `device-use --version` shows which one it is; the skill needs 0.7.0 or later. Ask the user to rebuild it from their swift-device-use checkout (`Install device-use.command`, or `swift build -c release`). Current builds name the problem instead: `Unknown subcommand 'screenshotx'; the subcommands are …`. A 0.6.0 build answers `open-url` and `uninstall` that way too (`Unknown subcommand 'open-url'`), because they arrived in 0.7.0; the fix is the same rebuild.

## The command says no device is connected, but the iPhone is plugged in

CoreDevice reports a device as connected only while it has a tunnel to it. The tunnel opens on demand (any device-targeted devicectl command, or an input session) and closes after a while idle, so a plugged-in iPhone usually lists as not connected. With `--device <udid>` the command reconnects it. Without `--device`, the automatic choice uses "connected now, or last connected by cable"; if CoreDevice last reached the device over the network, it is not a candidate. Pass `--device`.

## `devices` says "last via network" although the cable is attached

The transport shown is the one CoreDevice's last tunnel used. It may tunnel over the local network to a device that is plugged in, and it keeps "cable" after the device is unplugged. It is a hint, not a cable sensor.

## Pasted text did not appear

1. Screenshot: a system alert asking whether the app may paste from “dtpasteboardd” is waiting. Tap “Allow Paste”.
2. No alert: the field did not have keyboard focus. Tap the field, then paste again.
3. Text appeared next to old text: the field was not empty. Select all (`key a --modifiers command`) and delete first — after any input-method composition has been committed.

## Typed letters turned into Chinese or Japanese candidates

The device's active keyboard is a Chinese or Japanese input method, and `type` presses keys exactly as a hardware keyboard would. Use `paste` for literal text. Switching the device's keyboard changes the user's settings; do not do it unless asked.

## A tap landed in the wrong place

- The coordinates came from a downscaled image. Re-read them on the full-resolution screenshot, cropping the region with `sips -c <height> <width> --cropOffset <top> <left>`.
- The screenshot was landscape (1792 × 828 on iPhone 11) and the coordinates went without `--orientation`, so they were read as portrait. Pass `--orientation` with the orientation the device was in when the screenshot was taken, as under Landscape in the skill.
- `--orientation` named the other landscape side: `landscape-left` and `landscape-right` mirror each other. Pass the orientation you set with `device-use orientation`; with the device lying flat it reports `face up`, so set the orientation yourself first.
- `--orientation` was given for a portrait screenshot: an app that does not rotate, and the iPhone home screen, stay portrait after `orientation landscape-left`. Go by the screenshot's size.
- `--space` does not match the numbers: points are pixels divided by the screen scale (2 or 3).

## A shortcut did nothing

- Input-method composition was in progress: the shortcut committed it instead.
- The focused view does not handle that shortcut. Hardware-keyboard shortcuts work only where the app supports them.

## devicectl fails while opening the tunnel

Messages such as "The tunnel connection failed while the system tried to connect to the device" or "The device disconnected immediately after connecting" come from devicectl, before any input is sent. They are intermittent (about 2 in 9 session starts in one measurement) and the cause is not known. Run the command once more. If it keeps failing, ask the user to unplug and reconnect the device or to unlock it.

## Every command takes about a second

Each command starts a new session: it lists devices, reads the screen size and opens the CoreDevice connection. The input itself takes milliseconds plus the gesture's duration. For a sequence of steps whose outcome you already know, put them in one script for `device-use run`, which connects once; the Swift library can also reuse one session.

## A binary built from the package fails at launch with a dyld "Symbol not found" error

Xcode was updated and the private CoreDevice framework changed. In the swift-device-use checkout, run `Scripts/GenerateCoreDeviceStub.sh verify` to see which symbols are gone, then update the hand-written interface.
