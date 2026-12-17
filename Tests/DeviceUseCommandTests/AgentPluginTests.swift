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

    private static let skillPath = "AgentPlugins/device-use/skills/device-use-cli/SKILL.md"

    /// The names of the subcommands help shows, such as `tap` and `daemon`. Hidden ones are left out of the
    /// documentation on purpose.
    private var subcommandNames: [String] {
        DeviceUseCommandLine.configuration.subcommands
            .filter { subcommand in subcommand.configuration.shouldDisplay }
            .compactMap { subcommand in subcommand.configuration.commandName }
    }

    @Test func readmeSkillAndTroubleshootingNameTheHomebrewInstall() throws {
        let paths = ["README.md", Self.skillPath, "AgentPlugins/device-use/skills/device-use-cli/references/troubleshooting.md"]
        for path in paths {
            let text = try contents(of: path)
            #expect(text.contains("brew install mx-iris/tap/device-use"), "\(path) does not name the Homebrew install")
            #expect(text.contains("brew upgrade device-use"), "\(path) does not name the Homebrew upgrade")
        }
    }

    @Test func skillAndReadmeListEverySubcommand() throws {
        let skill = try contents(of: Self.skillPath)
        let readme = try contents(of: "README.md")
        for subcommandName in subcommandNames {
            #expect(skill.contains("device-use \(subcommandName) "), "The skill's command list lacks \(subcommandName)")
            #expect(readme.contains("device-use \(subcommandName) "), "The README's command list lacks \(subcommandName)")
        }
    }

    @Test func skillNamesEveryScriptStep() throws {
        let skill = try contents(of: Self.skillPath)
        let stepListLine = try #require(
            skill.split(separator: "\n").first { line in line.hasPrefix("- Each line is a subcommand without the `device-use` prefix") },
            "The skill no longer lists the script steps")
        for stepName in InputScript.stepNames {
            #expect(
                stepListLine.contains("`\(stepName)`") || stepListLine.contains("`\(stepName) "),
                "The skill's list of script steps lacks \(stepName)")
        }
    }

    /// The skill's frontmatter `description`, folded (`>-`) over several indented lines, with its runs of
    /// white space collapsed into single spaces as the loaders read it.
    private func skillDescription() throws -> String {
        let lines = try contents(of: Self.skillPath).split(separator: "\n", omittingEmptySubsequences: false)
        let descriptionStart = try #require(lines.firstIndex { line in line.hasPrefix("description:") })
        let descriptionLines = lines[(descriptionStart + 1)...].prefix { line in line.hasPrefix(" ") }
        let text = ([String(lines[descriptionStart].dropFirst("description:".count))] + descriptionLines.map(String.init))
            .joined(separator: " ")
            .replacingOccurrences(of: ">-", with: "")
        return text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    @Test func skillDescriptionFitsTheLoaders() throws {
        let description = try skillDescription()
        #expect(description.count < 1024, "The skill's description has \(description.count) characters")
        #expect(!description.contains("<") && !description.contains(">"))
    }

    /// The codes `DeviceUseError.Code` declares, read from its source: the type is a struct of static
    /// members and cannot list them itself.
    private func errorCodeNames() throws -> [String] {
        let source = try contents(of: "Sources/DeviceUse/DeviceUseError.swift")
        return source.matches(of: /public static let (\w+) = Code\("\w+"\)/).map { match in String(match.output.1) }
    }

    @Test func skillErrorTableListsEveryErrorCode() throws {
        let skill = try contents(of: Self.skillPath)
        let codeNames = try errorCodeNames()
        #expect(!codeNames.isEmpty, "DeviceUseError.swift no longer declares codes the way this test reads them")
        for codeName in codeNames {
            #expect(skill.contains("| `\(codeName)` |"), "The skill's table of error codes lacks \(codeName)")
        }
    }

    @Test func skillHasNoPreExecutionBlock() throws {
        let skill = try contents(of: Self.skillPath)
        #expect(!skill.contains("!`"), "Claude Code would run an exclamation mark followed by a backticked command")
    }
}
