import ArgumentParser
import DeviceInput
import Foundation

/// What a successful input command reports.
struct ActionResult: Encodable, Equatable {
    var action: String
    var device: String
    var detail: String
}

/// The JSON object printed with `--json`: `{"ok": true, "data": …}` or `{"ok": false, "error": …}`, the
/// same envelope sim-use uses.
struct CommandEnvelope<Payload: Encodable>: Encodable {
    struct Failure: Encodable, Equatable {
        var code: String
        var message: String
    }

    var ok: Bool
    var data: Payload?
    var error: Failure?
}

enum CommandOutput {
    static func render<Payload: Encodable>(success payload: Payload, humanReadable: String, json: Bool) -> String {
        json ? encode(CommandEnvelope(ok: true, data: payload, error: nil)) : humanReadable
    }

    static func render(failure error: any Error, json: Bool) -> String {
        let failure: CommandEnvelope<ActionResult>.Failure = if let inputError = error as? DeviceInputError {
            .init(code: inputError.code.description, message: inputError.description)
        } else {
            .init(code: "unexpected", message: String(describing: error))
        }
        if json {
            return encode(CommandEnvelope<ActionResult>(ok: false, data: nil, error: failure))
        }
        return "Error: \(failure.message)"
    }

    /// Prints a failure where the caller expects it: as JSON on standard output with `--json`, otherwise as
    /// one line on standard error.
    static func reportFailure(_ error: any Error, json: Bool) {
        let output = render(failure: error, json: json)
        if json {
            print(output)
        } else {
            FileHandle.standardError.write(Data((output + "\n").utf8))
        }
    }

    private static func encode<Payload: Encodable>(_ envelope: CommandEnvelope<Payload>) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(envelope) else {
            return #"{"error":{"code":"unexpected","message":"The result could not be encoded."},"ok":false}"#
        }
        return String(decoding: data, as: UTF8.self)
    }
}
