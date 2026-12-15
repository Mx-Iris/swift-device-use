import DeviceUse
import Foundation
import Synchronization

/// A text recognizer that answers each recognition with the next of a list of preset results, so tests
/// decide what is on the screen without depending on what Vision reads.
///
/// Once the list runs out, every further recognition returns its last result again, as a screen that stays
/// as it is. The recognizer records the languages it was asked for.
package final class RecordingTextRecognizer: TextRecognizing {
    private struct State {
        var remainingResults: [[RecognizedText]]
        var lastResult: [RecognizedText]
        var requestedLanguages: [[Locale.Language]] = []
    }

    private let state: Mutex<State>

    /// - Parameter results: What each recognition finds, oldest first. Must not be empty.
    package init(results: [[RecognizedText]]) {
        precondition(!results.isEmpty, "A recording text recognizer needs at least one result.")
        state = Mutex(State(remainingResults: results, lastResult: results[results.count - 1]))
    }

    /// A recognizer that finds `lines` on every screenshot.
    package convenience init(lines: [RecognizedText]) {
        self.init(results: [lines])
    }

    /// The languages of each recognition so far, oldest first.
    package var requestedLanguages: [[Locale.Language]] {
        state.withLock { $0.requestedLanguages }
    }

    package func recognizeText(in screenshot: Screenshot, languages: [Locale.Language]) async throws -> [RecognizedText] {
        state.withLock { state in
            state.requestedLanguages.append(languages)
            guard !state.remainingResults.isEmpty else { return state.lastResult }
            return state.remainingResults.removeFirst()
        }
    }
}
