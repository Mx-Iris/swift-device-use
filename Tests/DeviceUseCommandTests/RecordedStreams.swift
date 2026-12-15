@testable import DeviceUseCommand

/// Lines a command writes to standard output and standard error, in order.
final class RecordedStreams {
    var standardOutput: [String] = []
    var standardError: [String] = []

    var streams: OutputStreams {
        OutputStreams(
            standardOutput: { line in self.standardOutput.append(line) },
            standardError: { line in self.standardError.append(line) })
    }
}
