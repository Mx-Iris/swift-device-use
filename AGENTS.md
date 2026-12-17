# swift-device-use — agent instructions

A Swift package that sends touch, keyboard and hardware-button input to a physical iPhone or iPad over CoreDevice remote HID: the `DeviceUse` library and the `device-use` command line. Start with `Documentations/README.md`.

## Build and test

- `swift build`, `swift test`. Keep build products out of the user's `.build`: give agent builds their own `--scratch-path`, as your global build rules say.
- On-device tests (`Tests/DeviceUseTests/OnDeviceTests.swift`) run only when `DEVICE_USE_TEST_DEVICE=<udid>` is set. They send no input. Anything that sends input to a real device needs the user's go-ahead first.
- The only file that imports CoreDevice is `Sources/DeviceUse/Transport/CoreDeviceInputTransport.swift`. CoreDevice comes in through the stub in `Frameworks/CoreDevice.xcframework` (hand-written `.swiftinterface` plus a `.tbd`); see `Documentations/Internal/CoreDeviceBinding.md`.
- After an Xcode update, run `Scripts/GenerateCoreDeviceStub.sh verify`. When the code starts calling more CoreDevice API, declare it in the stub interface and refresh `Frameworks/CoreDeviceRequiredSymbols.txt` from `nm -u` of the built `device-use`.

## Agent plugin

`AgentPlugins/device-use/` is the plugin users install into Claude Code and Codex. Its skill, `skills/device-use-cli/SKILL.md` with `references/troubleshooting.md`, is the only copy anywhere.

- **Every change to the skill bumps `version` in both `AgentPlugins/device-use/.claude-plugin/plugin.json` and `AgentPlugins/device-use/.codex-plugin/plugin.json`, to the same value.** Both tools update an installed plugin only when the version changes. The plugin version is independent of the library version.
- When a command-line subcommand, option, default or error code changes, update the skill in the same landing (the feature branch that brings the change into `main`), and check its commands against `device-use <subcommand> --help`.
- The skill's preflight names the lowest `device-use --version` it describes, and agents stop when the installed binary is older. When a change adds a subcommand or option the skill uses, bump `version` in `Sources/DeviceUseCommand/DeviceUseCommandLine.swift` and raise the version the skill names to match.
- Validate before pushing: `claude plugin validate AgentPlugins/device-use` and `claude plugin validate .claude-plugin/marketplace.json --strict` (where your environment requires it, run them with an isolated Claude configuration). Skill frontmatter holds only `name` and `description`; the description stays under 1024 characters with no angle brackets. The skill must not contain an exclamation mark directly followed by a backticked command: Claude Code runs that as a pre-execution block and stops loading the skill if it fails.
- The directory is `AgentPlugins/`, never `plugins/`: on a case-insensitive disk that collides with SwiftPM's `Plugins/`. The marketplaces are `.claude-plugin/marketplace.json` (Claude Code) and `.agents/plugins/marketplace.json` (Codex).
- The skill is public documentation and stays in English.

## Releases

Every change of `version` in `Sources/DeviceUseCommand/DeviceUseCommandLine.swift` is released once it is in `main` and pushed: write the notes for that version (user-visible changes only), then run `Scripts/Release.sh <version> --notes <file>` with your own `--scratch-path`. It tags the commit, publishes the GitHub release with the Apple silicon binary and an Install section that recommends Homebrew, and updates `Formula/device-use.rb` in `Mx-Iris/homebrew-tap` (checked out at `/Volumes/Repositories/Private/Personal/Other/homebrew-tap`; `--tap` picks another checkout). If a step fails, run the same command again: it keeps what is done. Changes that bump only the plugin version are not released. See `Documentations/Internal/Releasing.md`.

## Documentation

- Documentation lands together with the code it describes: in the same feature branch, fast-forwarded into `main` with it. A proposal's steps may commit code and documentation separately. Every document is listed in `Documentations/README.md`.
- Substantive changes go through a proposal in `Documentations/Evolutions/` (`draft-<slug>.md` while in progress, numbered when merged into `main`).
- Proposals, the usage guide, the implementation note and the glossary are written in Chinese; `README.md`, this file and the plugin skill in English.
