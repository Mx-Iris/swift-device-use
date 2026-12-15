import Foundation
import Testing
@testable import DeviceUseCommand

/// The version numbers the agent plugin depends on: the two plugin manifests, and the lowest command-line
/// version that the skill, its troubleshooting reference and the README name.
@Suite("Agent plugin")
struct AgentPluginTests {
    private static let repositoryRoot = URL(filePath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()

    private static let pluginDirectory = repositoryRoot.appending(path: "AgentPlugins/device-use")

    private struct Manifest: Decodable {
        var version: String
    }

    private func manifestVersion(at relativePath: String) throws -> String {
        let data = try Data(contentsOf: Self.pluginDirectory.appending(path: relativePath))
        return try JSONDecoder().decode(Manifest.self, from: data).version
    }

    private func contents(of relativePath: String) throws -> String {
        try String(contentsOf: Self.repositoryRoot.appending(path: relativePath), encoding: .utf8)
    }

    /// The version captured by `pattern` in the file at `relativePath`.
    private func version(
        in relativePath: String,
        matching pattern: Regex<(Substring, Substring)>,
        sourceLocation: SourceLocation = #_sourceLocation
    ) throws -> String {
        let text = try contents(of: relativePath)
        let match = try #require(text.firstMatch(of: pattern), "\(relativePath) no longer names the version", sourceLocation: sourceLocation)
        return String(match.output.1)
    }

    /// The skill's preflight: "`--version` must print X or later**; this skill describes X."
    private func skillPreflightVersions() throws -> (minimum: String, described: String) {
        let path = "AgentPlugins/device-use/skills/device-use-cli/SKILL.md"
        return (
            minimum: try version(in: path, matching: /`--version` must print (\d+\.\d+\.\d+) or later/),
            described: try version(in: path, matching: /this skill describes (\d+\.\d+\.\d+)/))
    }

    private func versionComponents(_ version: String) -> [Int] {
        version.split(separator: ".").map { Int($0) ?? 0 }
    }

    @Test func pluginManifestsShareOneVersion() throws {
        let claudeVersion = try manifestVersion(at: ".claude-plugin/plugin.json")
        let codexVersion = try manifestVersion(at: ".codex-plugin/plugin.json")
        #expect(claudeVersion == codexVersion)
    }

    @Test func everyDocumentNamesTheSameMinimumCommandLineVersion() throws {
        let preflight = try skillPreflightVersions()
        let troubleshooting = try version(
            in: "AgentPlugins/device-use/skills/device-use-cli/references/troubleshooting.md",
            matching: /the skill needs (\d+\.\d+\.\d+) or later/)
        let readme = try version(in: "README.md", matching: /the agent plugin needs (\d+\.\d+\.\d+) or later/)
        #expect(preflight.described == preflight.minimum)
        #expect(troubleshooting == preflight.minimum)
        #expect(readme == preflight.minimum)
    }

    @Test func skillMinimumVersionIsNotNewerThanTheCommandLine() throws {
        let minimum = try skillPreflightVersions().minimum
        let commandLineVersion = DeviceUseCommandLine.configuration.version
        #expect(!versionComponents(commandLineVersion).lexicographicallyPrecedes(versionComponents(minimum)))
    }
}
