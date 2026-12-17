import ArgumentParser
import DeviceUse
import Foundation

struct InstallCommand: AsyncParsableCommand, InputStep {
    static let configuration = CommandConfiguration(
        commandName: "install",
        abstract: "Install a built app on the device.",
        discussion: "Give the .app folder built and signed for the device, such as Build/Products/Debug-iphoneos/MyApp.app. An installed copy of the same app is replaced.")

    @Argument(help: "The .app folder to install.")
    var path: String

    @OptionGroup var options: SessionOptions
    @OptionGroup var screenshotOptions: ScreenshotAfterInputOptions

    var screenshotAfterInput: ScreenshotAfterInputOptions? {
        screenshotOptions
    }

    func validate() throws {
        do {
            _ = try ApplicationBundle.bundleIdentifier(ofApplicationAt: CommandEnvironment.resolvedURL(forPath: path))
        } catch let error as DeviceUseError {
            throw ValidationError(error.description)
        }
    }

    func perform(on session: InputSession) async throws -> String {
        let bundleIdentifier = try await session.installApplication(at: CommandEnvironment.resolvedURL(forPath: path))
        return "Installed \(bundleIdentifier)"
    }

    func run() async throws {
        try await performInput(self)
    }
}

struct LaunchCommand: AsyncParsableCommand, InputStep {
    static let configuration = CommandConfiguration(
        commandName: "launch",
        abstract: "Launch an installed app in the foreground.",
        discussion: """
            Arguments after -- go to the app. A running app is brought to the foreground unless \
            --terminate-existing ends it first.

            device-use launch com.example.MyApp --terminate-existing --environment DEBUG_MODE=1 -- --reset-state
            """)

    @Argument(help: "The app's bundle identifier.")
    var bundleIdentifier: String

    @Flag(help: "End a running instance first, so the app starts fresh.")
    var terminateExisting = false

    @Option(name: .customLong("environment"), help: ArgumentHelp("A variable for the app's environment; repeat for more.", valueName: "name=value"))
    var environmentAssignments: [String] = []

    @Argument(parsing: .postTerminator, help: "Arguments for the app, after --.")
    var applicationArguments: [String] = []

    @OptionGroup var options: SessionOptions
    @OptionGroup var screenshotOptions: ScreenshotAfterInputOptions

    var screenshotAfterInput: ScreenshotAfterInputOptions? {
        screenshotOptions
    }

    func validate() throws {
        _ = try environment()
    }

    /// The `--environment` assignments as a dictionary; a later assignment of the same name wins.
    func environment() throws -> [String: String] {
        var environment: [String: String] = [:]
        for assignment in environmentAssignments {
            guard let equalsIndex = assignment.firstIndex(of: "="), equalsIndex != assignment.startIndex else {
                throw ValidationError("--environment takes name=value, such as DEBUG_MODE=1, not \"\(assignment)\".")
            }
            environment[String(assignment[..<equalsIndex])] = String(assignment[assignment.index(after: equalsIndex)...])
        }
        return environment
    }

    func perform(on session: InputSession) async throws -> String {
        let processIdentifier = try await session.launchApplication(
            bundleIdentifier: bundleIdentifier,
            arguments: applicationArguments,
            environment: try environment(),
            terminatingExisting: terminateExisting)
        return "Launched \(bundleIdentifier) (pid \(processIdentifier))"
    }

    func run() async throws {
        try await performInput(self)
    }
}

struct TerminateCommand: AsyncParsableCommand, InputStep {
    static let configuration = CommandConfiguration(
        commandName: "terminate",
        abstract: "End a running app.",
        discussion: "Sends SIGTERM to the app's processes. An app that is not running is not an error.")

    @Argument(help: "The app's bundle identifier.")
    var bundleIdentifier: String

    @OptionGroup var options: SessionOptions
    @OptionGroup var screenshotOptions: ScreenshotAfterInputOptions

    var screenshotAfterInput: ScreenshotAfterInputOptions? {
        screenshotOptions
    }

    func perform(on session: InputSession) async throws -> String {
        let wasRunning = try await session.terminateApplication(bundleIdentifier: bundleIdentifier)
        return wasRunning ? "Terminated \(bundleIdentifier)" : "\(bundleIdentifier) was not running"
    }

    func run() async throws {
        try await performInput(self)
    }
}

struct UninstallCommand: AsyncParsableCommand, InputStep {
    static let configuration = CommandConfiguration(
        commandName: "uninstall",
        abstract: "Remove an installed app and its data from the device.",
        discussion: "The app's data goes with it, and nothing asks for confirmation. An app that is not installed is an error (applicationNotFound).")

    @Argument(help: "The app's bundle identifier.")
    var bundleIdentifier: String

    @OptionGroup var options: SessionOptions
    @OptionGroup var screenshotOptions: ScreenshotAfterInputOptions

    var screenshotAfterInput: ScreenshotAfterInputOptions? {
        screenshotOptions
    }

    func validate() throws {
        guard !bundleIdentifier.trimmingCharacters(in: .whitespaces).isEmpty else {
            throw ValidationError("The bundle identifier is empty; give the app's, such as com.example.MyApp.")
        }
    }

    func perform(on session: InputSession) async throws -> String {
        try await session.uninstallApplication(bundleIdentifier: bundleIdentifier)
        return "Uninstalled \(bundleIdentifier)"
    }

    func run() async throws {
        try await performInput(self)
    }
}

struct OpenURLCommand: AsyncParsableCommand, InputStep {
    static let configuration = CommandConfiguration(
        commandName: "open-url",
        abstract: "Open a URL on the device with the app that handles it.",
        discussion: """
            A web page opens in the default browser; a custom scheme or a universal link opens in the app \
            registered for it, which comes to the foreground. Sends no touches or keys.

            device-use open-url myapp://orders/42
            """)

    @Argument(help: "The URL, with its scheme: https://…, maps://…, myapp://…")
    var url: String

    @OptionGroup var options: SessionOptions
    @OptionGroup var screenshotOptions: ScreenshotAfterInputOptions

    var screenshotAfterInput: ScreenshotAfterInputOptions? {
        screenshotOptions
    }

    func validate() throws {
        _ = try parsedURL()
    }

    /// The URL argument parsed; a usage error when it has no scheme.
    func parsedURL() throws -> URL {
        guard let parsedURL = URL(string: url), let scheme = parsedURL.scheme, !scheme.isEmpty else {
            throw ValidationError("\"\(url)\" has no scheme; write the full URL, such as https://apple.com.")
        }
        return parsedURL
    }

    func perform(on session: InputSession) async throws -> String {
        let parsedURL = try parsedURL()
        try await session.open(parsedURL)
        return "Opened \(parsedURL.absoluteString)"
    }

    func run() async throws {
        try await performInput(self)
    }
}
