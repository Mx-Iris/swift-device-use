import AppKit
import CoreGraphics
import Foundation
import Synchronization
import Testing
import DeviceUse
import TestingSupport

@Suite("Pasting text")
struct InputSessionPasteTests {
    private struct PasteboardWrite: Equatable {
        var arguments: [String]
        var text: String?
        var eventsSentBefore: Int
    }

    @Test("pasting writes the text to the device pasteboard, then presses Command-V")
    func pasteWritesThePasteboardThenSendsCommandV() async throws {
        let clock = ImmediateClock()
        let transport = RecordingInputTransport(clock: clock)
        let pasteboardWrites = Mutex<[PasteboardWrite]>([])
        let devicectl = DevicectlClient { arguments, standardInput in
            let write = PasteboardWrite(
                arguments: arguments,
                text: standardInput.map { String(decoding: $0, as: UTF8.self) },
                eventsSentBefore: transport.pendingEventCount)
            pasteboardWrites.withLock { $0.append(write) }
            return Data(#"{"info": {"outcome": "success"}, "result": {}}"#.utf8)
        }
        let session = InputSession.recording(transport: transport, clock: clock, devicectl: devicectl)

        try await session.paste("こんにちは 🎉")

        #expect(pasteboardWrites.withLock { $0 } == [
            PasteboardWrite(
                arguments: ["device", "pasteboard", "copy", "--device", "6A1F0C52-3B7E-4D2A-9C11-0E5B7D2F4A10"],
                text: "こんにちは 🎉",
                eventsSentBefore: 0),
        ])
        let command: UInt16 = 0xE3
        #expect(transport.takeEvents() == [
            .key(usage: command, isDown: true, at: .zero),
            .key(usage: 0x19, isDown: true, at: .zero),
            .key(usage: 0x19, isDown: false, at: .milliseconds(30)),
            .key(usage: command, isDown: false, at: .milliseconds(30)),
            .barrier(at: .milliseconds(30)),
        ])
    }

    @Test("when the pasteboard cannot be written nothing is pasted")
    func pasteSurfacesDevicectlFailures() async throws {
        let clock = ImmediateClock()
        let transport = RecordingInputTransport(clock: clock)
        let devicectl = DevicectlClient { _, _ in
            throw DeviceUseError(.devicectlFailed, "devicectl exited with status 1.")
        }
        let session = InputSession.recording(transport: transport, clock: clock, devicectl: devicectl)

        await #expect {
            try await session.paste("hello")
        } throws: { DeviceUseError.Code.devicectlFailed ~= $0 }
        #expect(transport.takeEvents().isEmpty)
    }

    @Test("a pasteboard write that devicectl reports as failed stops the paste")
    func pasteStopsOnAFailedOutcome() async throws {
        let clock = ImmediateClock()
        let transport = RecordingInputTransport(clock: clock)
        let devicectl = DevicectlClient { _, _ in Data(#"{"info": {"outcome": "failed"}}"#.utf8) }
        let session = InputSession.recording(transport: transport, clock: clock, devicectl: devicectl)

        await #expect {
            try await session.paste("hello")
        } throws: { DeviceUseError.Code.devicectlFailed ~= $0 }
        #expect(transport.takeEvents().isEmpty)
    }
}

@Suite("Pasting text through the paste prompt")
struct InputSessionPastePromptTests {
    /// The title of the prompt iOS shows when an app first pastes what devicectl wrote.
    private static let promptTitle = RecognizedText(
        string: "“备忘录”想从“dtpasteboardd”粘贴", confidence: 1, frame: CGRect(x: 180, y: 780, width: 470, height: 36))
    /// “允许粘贴”, centered at pixel (414, 918).
    private static let allowButton = RecognizedText(
        string: "允许粘贴", confidence: 1, frame: CGRect(x: 350, y: 900, width: 128, height: 36))
    /// “不允许粘贴”, centered at pixel (414, 1018); it contains “允许粘贴”.
    private static let doNotAllowButton = RecognizedText(
        string: "不允许粘贴", confidence: 1, frame: CGRect(x: 340, y: 1000, width: 148, height: 36))
    private static let noteTitle = RecognizedText(
        string: "新备忘录", confidence: 1, frame: CGRect(x: 60, y: 200, width: 120, height: 36))

    private static let command: UInt16 = 0xE3
    /// Command-V as the transport receives it, followed by the barrier that ends it.
    private static let commandVEvents: [RecordingInputTransport.Event] = [
        .key(usage: command, isDown: true, at: .zero),
        .key(usage: 0x19, isDown: true, at: .zero),
        .key(usage: 0x19, isDown: false, at: .milliseconds(30)),
        .key(usage: command, isDown: false, at: .milliseconds(30)),
        .barrier(at: .milliseconds(30)),
    ]

    /// A devicectl that accepts every pasteboard write, captures `width` × `height` screenshots and reports
    /// the display turned `currentOrientation`.
    private static func pastingAndCapturing(width: Int = 828, height: Int = 1792, currentOrientation: String = "rot0") -> DevicectlClient {
        let screenshots = DevicectlClient.capturingScreenshots(width: width, height: height, currentOrientation: currentOrientation)
        return DevicectlClient { arguments, standardInput in
            if arguments.starts(with: ["device", "pasteboard", "copy"]) {
                return Data(#"{"info": {"outcome": "success"}, "result": {}}"#.utf8)
            }
            return try await screenshots.runJSONCommand(arguments, standardInput)
        }
    }

    private static func touchPoint(x: Double, y: Double) throws -> NormalizedPoint {
        try ScreenGeometry.iPhone11.normalizedPoint(for: .pixels(x: x, y: y))
    }

    @Test("without options, pasting reads nothing off the screen and reports no prompt")
    func pasteWithoutOptionsReadsNoScreen() async throws {
        let clock = ImmediateClock()
        let transport = RecordingInputTransport(clock: clock)
        let recognizer = RecordingTextRecognizer(lines: [Self.promptTitle, Self.allowButton])
        let session = InputSession.recording(
            transport: transport, clock: clock, devicectl: Self.pastingAndCapturing(), textRecognizer: recognizer)

        let outcome = try await session.paste("你好")

        #expect(!outcome.promptAppeared)
        #expect(!outcome.promptAllowed)
        #expect(recognizer.requestedLanguages.isEmpty)
        #expect(transport.takeEvents() == Self.commandVEvents)
    }

    @Test("a line naming dtpasteboardd is the paste prompt, read half a second after Command-V, and Allow is tapped")
    func promptIsRecognizedByDtpasteboardd() async throws {
        let clock = ImmediateClock()
        let transport = RecordingInputTransport(clock: clock)
        let recognizer = RecordingTextRecognizer(lines: [Self.promptTitle, Self.allowButton])
        let session = InputSession.recording(
            transport: transport, clock: clock, devicectl: Self.pastingAndCapturing(), textRecognizer: recognizer)

        let outcome = try await session.paste("你好", options: .allowingPrompt)

        #expect(outcome.promptAppeared)
        #expect(outcome.promptAllowed)
        #expect(recognizer.requestedLanguages == [TextRecognitionLanguages.standard])
        // Command-V ends at 30 ms and settles for 100 ms; the screen is read 500 ms later.
        let allowCenter = try Self.touchPoint(x: 414, y: 918)
        #expect(transport.takeEvents() == Self.commandVEvents + [
            .touch(TouchContacts(primary: allowCenter), .start, at: .milliseconds(630)),
            .touch(TouchContacts(primary: allowCenter), .end, at: .milliseconds(710)),
            .barrier(at: .milliseconds(710)),
        ])
    }

    @Test("Allow is the line that reads exactly the Allow label, never Don't Allow, which contains it")
    func allowTapsTheExactAllowLabelNotDontAllow() async throws {
        let clock = ImmediateClock()
        let transport = RecordingInputTransport(clock: clock)
        let session = InputSession.recording(
            transport: transport,
            clock: clock,
            devicectl: Self.pastingAndCapturing(),
            textRecognizer: RecordingTextRecognizer(lines: [Self.promptTitle, Self.doNotAllowButton, Self.allowButton]))

        try await session.paste("你好", options: .allowingPrompt)

        let touchedPoints = transport.takeEvents().compactMap { event -> NormalizedPoint? in
            guard case .touch(let contacts, .start, _) = event else { return nil }
            return contacts.primary
        }
        #expect(touchedPoints == [try Self.touchPoint(x: 414, y: 918)])
    }

    @Test("every known Allow label is tapped, in English, Chinese, Japanese and Korean", arguments: [
        ("Allow Paste", "Don't Allow Paste"),
        ("允许粘贴", "不允许粘贴"),
        ("允許貼上", "不允許貼上"),
        ("ペーストを許可", "ペーストを許可しない"),
        ("붙여넣기 허용", "붙여넣기 허용 안 함"),
    ])
    func everyKnownAllowLabelIsTapped(allowLabel: String, doNotAllowLabel: String) async throws {
        let clock = ImmediateClock()
        let transport = RecordingInputTransport(clock: clock)
        let title = RecognizedText(
            string: "“Notes” would like to paste from “dtpasteboardd”", confidence: 1, frame: Self.promptTitle.frame)
        let allow = RecognizedText(string: allowLabel, confidence: 1, frame: Self.allowButton.frame)
        let doNotAllow = RecognizedText(string: doNotAllowLabel, confidence: 1, frame: Self.doNotAllowButton.frame)
        let session = InputSession.recording(
            transport: transport,
            clock: clock,
            devicectl: Self.pastingAndCapturing(),
            textRecognizer: RecordingTextRecognizer(lines: [title, doNotAllow, allow]))

        let outcome = try await session.paste("hello", options: .allowingPrompt)

        #expect(outcome.promptAllowed)
        let firstTouch = transport.takeEvents().first { event in
            if case .touch = event { true } else { false }
        }
        #expect(firstTouch == .touch(TouchContacts(primary: try Self.touchPoint(x: 414, y: 918)), .start, at: .milliseconds(630)))
    }

    @Test("a prompt without a known Allow line fails with textNotFound saying the text was sent, and nothing is tapped")
    func promptWithoutKnownLabelThrowsAfterPasting() async throws {
        let clock = ImmediateClock()
        let transport = RecordingInputTransport(clock: clock)
        let misreadAllowButton = RecognizedText(string: "允许粘贝占", confidence: 0.3, frame: Self.allowButton.frame)
        let session = InputSession.recording(
            transport: transport,
            clock: clock,
            devicectl: Self.pastingAndCapturing(),
            textRecognizer: RecordingTextRecognizer(lines: [Self.promptTitle, misreadAllowButton, Self.doNotAllowButton]))

        let error = try await #require(throws: DeviceUseError.self) {
            try await session.paste("你好", options: .allowingPrompt)
        }

        #expect(error.code == .textNotFound)
        #expect(error.description.contains("paste prompt"))
        #expect(error.description.contains("Command-V was sent"))
        #expect(error.description.contains("Allow Paste"))
        #expect(transport.takeEvents() == Self.commandVEvents)
    }

    @Test("with no prompt on the screen nothing is tapped")
    func noPromptMeansNothingIsTapped() async throws {
        let clock = ImmediateClock()
        let transport = RecordingInputTransport(clock: clock)
        let recognizer = RecordingTextRecognizer(lines: [Self.noteTitle, Self.allowButton])
        let session = InputSession.recording(
            transport: transport, clock: clock, devicectl: Self.pastingAndCapturing(), textRecognizer: recognizer)

        let outcome = try await session.paste("你好", options: .allowingPrompt)

        #expect(!outcome.promptAppeared)
        #expect(!outcome.promptAllowed)
        #expect(recognizer.requestedLanguages.count == 1)
        #expect(transport.takeEvents() == Self.commandVEvents)
    }

    @Test("pasted text that names dtpasteboardd is not taken for the prompt when no Allow button shows")
    func pastedTextNamingTheServiceIsNotThePrompt() async throws {
        let clock = ImmediateClock()
        let transport = RecordingInputTransport(clock: clock)
        let pastedLine = RecognizedText(
            string: "devicectl writes through dtpasteboardd", confidence: 1, frame: CGRect(x: 60, y: 300, width: 600, height: 36))
        let session = InputSession.recording(
            transport: transport,
            clock: clock,
            devicectl: Self.pastingAndCapturing(),
            textRecognizer: RecordingTextRecognizer(lines: [Self.noteTitle, pastedLine]))

        let outcome = try await session.paste("devicectl writes through dtpasteboardd", options: .allowingPrompt)

        #expect(!outcome.promptAppeared)
        #expect(transport.takeEvents() == Self.commandVEvents)
    }

    @Test("pasted text that names dtpasteboardd with spaces or in other case is not taken for the prompt either")
    func pastedTextNamingTheServiceLooselyIsNotThePrompt() async throws {
        let clock = ImmediateClock()
        let transport = RecordingInputTransport(clock: clock)
        let pastedLine = RecognizedText(
            string: "DTPaste Boardd", confidence: 1, frame: CGRect(x: 60, y: 300, width: 300, height: 36))
        let session = InputSession.recording(
            transport: transport,
            clock: clock,
            devicectl: Self.pastingAndCapturing(),
            textRecognizer: RecordingTextRecognizer(lines: [Self.noteTitle, pastedLine]))

        let outcome = try await session.paste("DTPaste Boardd", options: .allowingPrompt)

        #expect(!outcome.promptAppeared)
        #expect(transport.takeEvents() == Self.commandVEvents)
    }

    @Test("a prompt on a landscape screenshot is allowed where Allow is in the orientation the display reports")
    func landscapePastePromptIsAllowed() async throws {
        let clock = ImmediateClock()
        let transport = RecordingInputTransport(clock: clock)
        // On a landscape-left screenshot, Allow is centered at pixel (896, 414).
        let landscapeAllowButton = RecognizedText(
            string: "允许粘贴", confidence: 1, frame: CGRect(x: 832, y: 396, width: 128, height: 36))
        let session = InputSession.recording(
            transport: transport,
            clock: clock,
            devicectl: Self.pastingAndCapturing(width: 1792, height: 828, currentOrientation: "rot270"),
            textRecognizer: RecordingTextRecognizer(lines: [Self.promptTitle, landscapeAllowButton]))

        let outcome = try await session.paste("你好", options: .allowingPrompt)

        #expect(outcome == PasteOutcome(promptAppeared: true, promptAllowed: true))
        let allowCenter = try ScreenGeometry.iPhone11.normalizedPoint(for: .pixels(x: 896, y: 414, orientation: .landscapeLeft))
        #expect(transport.takeEvents() == Self.commandVEvents + [
            .touch(TouchContacts(primary: allowCenter), .start, at: .milliseconds(630)),
            .touch(TouchContacts(primary: allowCenter), .end, at: .milliseconds(710)),
            .barrier(at: .milliseconds(710)),
        ])
    }

    @Test("a prompt on a portrait screenshot of an interface turned upside down is allowed where Allow is in that orientation")
    func upsideDownPastePromptIsAllowed() async throws {
        let clock = ImmediateClock()
        let transport = RecordingInputTransport(clock: clock)
        // An iPad turned upside down with the app following it: the screenshot is portrait-shaped, and the
        // display reports a half turn.
        let session = InputSession.recording(
            transport: transport,
            clock: clock,
            devicectl: Self.pastingAndCapturing(currentOrientation: "rot180"),
            textRecognizer: RecordingTextRecognizer(lines: [Self.promptTitle, Self.allowButton]))

        let outcome = try await session.paste("你好", options: .allowingPrompt)

        #expect(outcome == PasteOutcome(promptAppeared: true, promptAllowed: true))
        // Upside-down pixel (414, 918) is portrait pixel (828 − 414, 1792 − 918) = (414, 874).
        let allowCenter = try ScreenGeometry.iPhone11.normalizedPoint(for: .pixels(x: 414, y: 918, orientation: .portraitUpsideDown))
        #expect(allowCenter == (try Self.touchPoint(x: 414, y: 874)))
        #expect(transport.takeEvents() == Self.commandVEvents + [
            .touch(TouchContacts(primary: allowCenter), .start, at: .milliseconds(630)),
            .touch(TouchContacts(primary: allowCenter), .end, at: .milliseconds(710)),
            .barrier(at: .milliseconds(710)),
        ])
    }

    @Test("without a prompt on the screen the interface's orientation is not read")
    func noPromptReadsNoOrientation() async throws {
        let clock = ImmediateClock()
        let transport = RecordingInputTransport(clock: clock)
        let pastingAndCapturing = Self.pastingAndCapturing()
        let displayReadings = Mutex(0)
        let devicectl = DevicectlClient { arguments, standardInput in
            if arguments.starts(with: DevicectlClient.displaysCommand) {
                displayReadings.withLock { $0 += 1 }
            }
            return try await pastingAndCapturing.runJSONCommand(arguments, standardInput)
        }
        let session = InputSession.recording(
            transport: transport, clock: clock, devicectl: devicectl, textRecognizer: RecordingTextRecognizer(lines: [Self.noteTitle]))

        let outcome = try await session.paste("你好", options: .allowingPrompt)

        #expect(outcome == PasteOutcome())
        #expect(displayReadings.withLock { $0 } == 0)
        #expect(transport.takeEvents() == Self.commandVEvents)
    }

    @Test("a prompt on a landscape screenshot while the display still reports portrait a second later fails with locationOutOfBounds, and nothing is tapped")
    func landscapePromptWhileTheInterfaceTurnsIsNotTapped() async throws {
        let clock = ImmediateClock()
        let transport = RecordingInputTransport(clock: clock)
        let session = InputSession.recording(
            transport: transport,
            clock: clock,
            devicectl: Self.pastingAndCapturing(width: 1792, height: 828, currentOrientation: "rot0"),
            textRecognizer: RecordingTextRecognizer(lines: [Self.promptTitle, Self.allowButton]))

        let error = try await #require(throws: DeviceUseError.self) {
            try await session.paste("你好", options: .allowingPrompt)
        }

        #expect(error.code == .locationOutOfBounds)
        #expect(error.description.contains("turning"))
        #expect(error.description.contains("Command-V was sent"))
        #expect(transport.takeEvents() == Self.commandVEvents)
    }

    @Test("a prompt read while the interface turns is read again a second later, and Allow is tapped where the new screenshot shows it")
    func promptReadWhileTurningIsTappedOnTheNewScreenshot() async throws {
        let clock = ImmediateClock()
        let transport = RecordingInputTransport(clock: clock)
        // The first screenshot is still landscape while the display already reports portrait; a second later
        // both are portrait, and the Allow button is somewhere else than on the first screenshot.
        let turning = RecordingDevicectl.turningInterface(
            screenshotSizes: [(width: 1792, height: 828), (width: 828, height: 1792)],
            currentOrientations: ["rot0"])
        let devicectl = DevicectlClient { arguments, standardInput in
            if arguments.starts(with: ["device", "pasteboard", "copy"]) {
                return Data(#"{"info": {"outcome": "success"}, "result": {}}"#.utf8)
            }
            return try await turning.client.runJSONCommand(arguments, standardInput)
        }
        let movedAllowButton = RecognizedText(
            string: "允许粘贴", confidence: 1, frame: CGRect(x: 350, y: 1182, width: 128, height: 36))
        let session = InputSession.recording(
            transport: transport,
            clock: clock,
            devicectl: devicectl,
            textRecognizer: RecordingTextRecognizer(results: [
                [Self.promptTitle, Self.allowButton],
                [Self.promptTitle, movedAllowButton],
            ]))

        let outcome = try await session.paste("你好", options: .allowingPrompt)

        #expect(outcome == PasteOutcome(promptAppeared: true, promptAllowed: true))
        let movedAllowCenter = try Self.touchPoint(x: 414, y: 1200)
        let firstAllowCenter = try Self.touchPoint(x: 414, y: 918)
        let touchStarts = transport.takeEvents().compactMap { event -> NormalizedPoint? in
            guard case .touch(let contacts, .start, _) = event else {
                return nil
            }
            return contacts.primary
        }
        #expect(touchStarts == [movedAllowCenter])
        #expect(!touchStarts.contains(firstAllowCenter))
    }

    @Test("a prompt with several Allow lines fails with multipleTextsMatched, and nothing is tapped")
    func promptWithSeveralAllowLinesIsNotTapped() async throws {
        let clock = ImmediateClock()
        let transport = RecordingInputTransport(clock: clock)
        let secondAllowButton = RecognizedText(
            string: "Allow Paste", confidence: 1, frame: CGRect(x: 350, y: 1200, width: 128, height: 36))
        let session = InputSession.recording(
            transport: transport,
            clock: clock,
            devicectl: Self.pastingAndCapturing(),
            textRecognizer: RecordingTextRecognizer(lines: [Self.promptTitle, Self.allowButton, secondAllowButton]))

        let error = try await #require(throws: DeviceUseError.self) {
            try await session.paste("你好", options: .allowingPrompt)
        }

        #expect(error.code == .multipleTextsMatched)
        #expect(error.description.contains("Command-V was sent"))
        #expect(transport.takeEvents() == Self.commandVEvents)
    }

    @Test("a failure while looking for the prompt keeps its code and says the text was sent")
    func failureWhileLookingForThePromptSaysTheTextWasSent() async throws {
        let clock = ImmediateClock()
        let transport = RecordingInputTransport(clock: clock)
        let devicectl = DevicectlClient { arguments, _ in
            guard arguments.starts(with: ["device", "pasteboard", "copy"]) else {
                throw DeviceUseError(.devicectlFailed, "devicectl exited with status 1.")
            }
            return Data(#"{"info": {"outcome": "success"}, "result": {}}"#.utf8)
        }
        let session = InputSession.recording(transport: transport, clock: clock, devicectl: devicectl)

        let error = try await #require(throws: DeviceUseError.self) {
            try await session.paste("你好", options: .allowingPrompt)
        }

        #expect(error.code == .devicectlFailed)
        #expect(error.description.contains("Command-V was sent"))
        #expect(error.description.contains("devicectl exited with status 1."))
        #expect(transport.takeEvents() == Self.commandVEvents)
    }
}

@Suite("Restoring the device pasteboard around a paste")
struct InputSessionPasteboardRestoreTests {
    private static let promptTitle = RecognizedText(
        string: "“备忘录”想从“dtpasteboardd”粘贴", confidence: 1, frame: CGRect(x: 180, y: 780, width: 470, height: 36))
    /// “允许粘贴”, centered at pixel (414, 918).
    private static let allowButton = RecognizedText(
        string: "允许粘贴", confidence: 1, frame: CGRect(x: 350, y: 900, width: 128, height: 36))
    private static let noteTitle = RecognizedText(
        string: "新备忘录", confidence: 1, frame: CGRect(x: 60, y: 200, width: 120, height: 36))

    private static let command: UInt16 = 0xE3
    /// Command-V as the transport receives it, followed by the barrier that ends it.
    private static let commandVEvents: [RecordingInputTransport.Event] = [
        .key(usage: command, isDown: true, at: .zero),
        .key(usage: 0x19, isDown: true, at: .zero),
        .key(usage: 0x19, isDown: false, at: .milliseconds(30)),
        .key(usage: command, isDown: false, at: .milliseconds(30)),
        .barrier(at: .milliseconds(30)),
    ]

    private static let deviceIdentifier = "6A1F0C52-3B7E-4D2A-9C11-0E5B7D2F4A10"
    private static let savedPasteboardNamePrefix = "com.mxiris.device-use.saved-pasteboard."
    private static let saveCommand = ["device", "pasteboard", "transfer", "from"]
    private static let writeCommand = ["device", "pasteboard", "copy"]
    private static let screenshotCommand = ["device", "capture", "screenshot"]
    private static let restoreCommand = ["device", "pasteboard", "transfer", "to"]

    /// One devicectl command as the session ran it: when, after how many input events, and what it read
    /// from standard input, if anything.
    private struct DevicectlCall: Equatable {
        var arguments: [String]
        var time: Duration
        var eventsSentBefore: Int
        var standardInput: String? = nil
    }

    /// A devicectl that saves the device pasteboard as the real one does, by writing it to the Mac pasteboard
    /// named with `--host-pasteboard`, accepts pasteboard writes and restores, captures iPhone 11 screenshots,
    /// and fails the commands that start with one of `failingCommands`. It records every command it runs.
    ///
    /// With `deviceHoldsNothing`, the device pasteboard is empty: saving writes nothing to the Mac pasteboard
    /// and reports `itemCount` 0, as devicectl 689.2 does after printing “Device pasteboard is empty.”
    private final class PasteboardDevicectl: Sendable {
        /// What the fake puts on the Mac pasteboard as the device's saved contents.
        static let savedDeviceContents = "what the device pasteboard held before the paste"

        private let transport: RecordingInputTransport
        private let clock: ImmediateClock
        private let failingCommands: [[String]]
        private let deviceHoldsNothing: Bool
        private let recordedCalls = Mutex<[DevicectlCall]>([])

        init(transport: RecordingInputTransport, clock: ImmediateClock, failingCommands: [[String]] = [], deviceHoldsNothing: Bool = false) {
            self.transport = transport
            self.clock = clock
            self.failingCommands = failingCommands
            self.deviceHoldsNothing = deviceHoldsNothing
        }

        /// The commands run so far, oldest first.
        var calls: [DevicectlCall] {
            recordedCalls.withLock { $0 }
        }

        var client: DevicectlClient {
            let screenshots = DevicectlClient.capturingScreenshots()
            return DevicectlClient { [self] arguments, standardInput in
                recordedCalls.withLock { calls in
                    calls.append(DevicectlCall(
                        arguments: arguments,
                        time: clock.elapsed,
                        eventsSentBefore: transport.pendingEventCount,
                        standardInput: standardInput.map { String(decoding: $0, as: UTF8.self) }))
                }
                if arguments.starts(with: InputSessionPasteboardRestoreTests.saveCommand), !deviceHoldsNothing,
                   let name = InputSessionPasteboardRestoreTests.hostPasteboardName(in: arguments) {
                    let pasteboard = NSPasteboard(name: NSPasteboard.Name(name))
                    pasteboard.clearContents()
                    pasteboard.setString(Self.savedDeviceContents, forType: .string)
                }
                if failingCommands.contains(where: { arguments.starts(with: $0) }) {
                    throw DeviceUseError(.devicectlFailed, "devicectl exited with status 1.")
                }
                if arguments.starts(with: InputSessionPasteboardRestoreTests.saveCommand), deviceHoldsNothing {
                    return Data(#"{"info": {"outcome": "success"}, "result": {"itemCount": 0, "types": []}}"#.utf8)
                }
                if arguments.starts(with: InputSessionPasteboardRestoreTests.screenshotCommand)
                    || arguments.starts(with: DevicectlClient.displaysCommand) {
                    return try await screenshots.runJSONCommand(arguments, standardInput)
                }
                return DevicectlFixtures.successDocument
            }
        }
    }

    private static func hostPasteboardName(in arguments: [String]) -> String? {
        guard let optionIndex = arguments.firstIndex(of: "--host-pasteboard"), arguments.indices.contains(optionIndex + 1) else {
            return nil
        }
        return arguments[optionIndex + 1]
    }

    /// Whether the Mac pasteboard `name` still holds what the device pasteboard was saved as.
    private static func macPasteboardHoldsTheSavedContents(_ name: String) -> Bool {
        NSPasteboard(name: NSPasteboard.Name(name)).string(forType: .string) == PasteboardDevicectl.savedDeviceContents
    }

    private static func saveArguments(hostPasteboard name: String) -> [String] {
        saveCommand + ["--device", deviceIdentifier, "--data-policy", "all-resolved", "--host-pasteboard", name]
    }

    private static func restoreArguments(hostPasteboard name: String) -> [String] {
        restoreCommand + ["--device", deviceIdentifier, "--data-policy", "all-resolved", "--host-pasteboard", name]
    }

    /// The name of the Mac pasteboard the session saved the device pasteboard to.
    private static func savedPasteboardName(in calls: [DevicectlCall]) throws -> String {
        let saveCall = try #require(calls.first { $0.arguments.starts(with: saveCommand) })
        return try #require(hostPasteboardName(in: saveCall.arguments))
    }

    @Test("the device pasteboard is saved to a Mac pasteboard of its own before the text is written, and restored afterwards")
    func pasteboardIsSavedBeforeTheTextIsWritten() async throws {
        let clock = ImmediateClock()
        let transport = RecordingInputTransport(clock: clock)
        let devicectl = PasteboardDevicectl(transport: transport, clock: clock)
        let recognizer = RecordingTextRecognizer(lines: [])
        let session = InputSession.recording(
            transport: transport, clock: clock, devicectl: devicectl.client, textRecognizer: recognizer)

        let outcome = try await session.paste("你好", options: .restoringPasteboard)

        #expect(outcome == PasteOutcome(promptAppeared: false, promptAllowed: false, pasteboardRestored: true))
        let calls = devicectl.calls
        let name = try Self.savedPasteboardName(in: calls)
        #expect(name.hasPrefix(Self.savedPasteboardNamePrefix))
        #expect(name.count > Self.savedPasteboardNamePrefix.count)
        // Saved before anything else; with no prompt on either reading of the screen, the pasteboard is
        // restored after the second.
        #expect(calls.map { Array($0.arguments.prefix(4)) } == [
            Self.saveCommand,
            Self.writeCommand + ["--device"],
            Self.screenshotCommand + ["--device"],
            Self.screenshotCommand + ["--device"],
            Self.restoreCommand,
        ])
        #expect(calls.first == DevicectlCall(arguments: Self.saveArguments(hostPasteboard: name), time: .zero, eventsSentBefore: 0))
        #expect(calls.last == DevicectlCall(
            arguments: Self.restoreArguments(hostPasteboard: name), time: .milliseconds(1430), eventsSentBefore: Self.commandVEvents.count))
        #expect(recognizer.requestedLanguages.count == 2)
        #expect(transport.takeEvents() == Self.commandVEvents)
        #expect(!Self.macPasteboardHoldsTheSavedContents(name))
    }

    @Test("after Allow is tapped on the paste prompt, the pasteboard is restored 300 ms later")
    func pasteboardIsRestoredAfterAnAllowedPrompt() async throws {
        let clock = ImmediateClock()
        let transport = RecordingInputTransport(clock: clock)
        let devicectl = PasteboardDevicectl(transport: transport, clock: clock)
        let session = InputSession.recording(
            transport: transport,
            clock: clock,
            devicectl: devicectl.client,
            textRecognizer: RecordingTextRecognizer(lines: [Self.promptTitle, Self.allowButton]))

        let outcome = try await session.paste("你好", options: [.allowingPrompt, .restoringPasteboard])

        #expect(outcome == PasteOutcome(promptAppeared: true, promptAllowed: true, pasteboardRestored: true))
        let calls = devicectl.calls
        let name = try Self.savedPasteboardName(in: calls)
        // The tap on Allow lasts from 630 to 710 ms and settles until 810 ms.
        #expect(calls.last == DevicectlCall(
            arguments: Self.restoreArguments(hostPasteboard: name), time: .milliseconds(1110), eventsSentBefore: Self.commandVEvents.count + 3))
        let allowCenter = try ScreenGeometry.iPhone11.normalizedPoint(for: .pixels(x: 414, y: 918))
        #expect(transport.takeEvents() == Self.commandVEvents + [
            .touch(TouchContacts(primary: allowCenter), .start, at: .milliseconds(630)),
            .touch(TouchContacts(primary: allowCenter), .end, at: .milliseconds(710)),
            .barrier(at: .milliseconds(710)),
        ])
        #expect(!Self.macPasteboardHoldsTheSavedContents(name))
    }

    @Test("while the paste prompt waits for Allow, the pasteboard keeps the pasted text, and nothing is tapped")
    func pasteboardIsNotRestoredWhilePromptWaits() async throws {
        let clock = ImmediateClock()
        let transport = RecordingInputTransport(clock: clock)
        let devicectl = PasteboardDevicectl(transport: transport, clock: clock)
        let recognizer = RecordingTextRecognizer(lines: [Self.promptTitle, Self.allowButton])
        let session = InputSession.recording(
            transport: transport, clock: clock, devicectl: devicectl.client, textRecognizer: recognizer)

        let outcome = try await session.paste("你好", options: .restoringPasteboard)

        #expect(outcome == PasteOutcome(promptAppeared: true, promptAllowed: false, pasteboardRestored: false))
        let calls = devicectl.calls
        #expect(!calls.contains { $0.arguments.starts(with: Self.restoreCommand) })
        #expect(recognizer.requestedLanguages.count == 1)
        #expect(transport.takeEvents() == Self.commandVEvents)
        #expect(!Self.macPasteboardHoldsTheSavedContents(try Self.savedPasteboardName(in: calls)))
    }

    @Test("the saved Mac pasteboard is released when a step fails, and the message says what became of the paste", arguments: [
        (saveCommand, "nothing was pasted", false),
        (screenshotCommand, "was not restored", true),
        (restoreCommand, "could not be restored", true),
    ])
    func savedMacPasteboardIsReleasedEvenWhenAStepFails(failingCommand: [String], messageFragment: String, commandVSent: Bool) async throws {
        let clock = ImmediateClock()
        let transport = RecordingInputTransport(clock: clock)
        let devicectl = PasteboardDevicectl(transport: transport, clock: clock, failingCommands: [failingCommand])
        let session = InputSession.recording(transport: transport, clock: clock, devicectl: devicectl.client)

        let error = try await #require(throws: DeviceUseError.self) {
            try await session.paste("你好", options: .restoringPasteboard)
        }

        #expect(error.code == .devicectlFailed)
        #expect(error.description.contains(messageFragment))
        #expect(error.description.contains("devicectl exited with status 1."))
        #expect(transport.takeEvents() == (commandVSent ? Self.commandVEvents : []))
        let calls = devicectl.calls
        #expect(calls.last?.arguments.starts(with: failingCommand) == true)
        #expect(!Self.macPasteboardHoldsTheSavedContents(try Self.savedPasteboardName(in: calls)))
    }

    @Test("the second reading of the screen is half a second after the first, and restoring waits for it")
    func pasteboardIsRestoredOnlyAfterTheSecondReading() async throws {
        let clock = ImmediateClock()
        let transport = RecordingInputTransport(clock: clock)
        let devicectl = PasteboardDevicectl(transport: transport, clock: clock)
        let recognizer = RecordingTextRecognizer(lines: [Self.noteTitle])
        let session = InputSession.recording(
            transport: transport, clock: clock, devicectl: devicectl.client, textRecognizer: recognizer)

        let outcome = try await session.paste("你好", options: [.allowingPrompt, .restoringPasteboard])

        #expect(outcome == PasteOutcome(promptAppeared: false, promptAllowed: false, pasteboardRestored: true))
        let calls = devicectl.calls
        let name = try Self.savedPasteboardName(in: calls)
        // Command-V settles at 130 ms; the screen is read at 630 and 1130 ms, and restored 300 ms after that.
        #expect(calls.filter { $0.arguments.starts(with: Self.screenshotCommand) }.map(\.time) == [
            .milliseconds(630), .milliseconds(1130),
        ])
        #expect(calls.last == DevicectlCall(
            arguments: Self.restoreArguments(hostPasteboard: name), time: .milliseconds(1430), eventsSentBefore: Self.commandVEvents.count))
        #expect(recognizer.requestedLanguages.count == 2)
        #expect(transport.takeEvents() == Self.commandVEvents)
    }

    @Test("a paste prompt that appears only on the second reading keeps the pasteboard from being restored")
    func latePromptKeepsThePastedText() async throws {
        let clock = ImmediateClock()
        let transport = RecordingInputTransport(clock: clock)
        let devicectl = PasteboardDevicectl(transport: transport, clock: clock)
        let recognizer = RecordingTextRecognizer(results: [[Self.noteTitle], [Self.promptTitle, Self.allowButton]])
        let session = InputSession.recording(
            transport: transport, clock: clock, devicectl: devicectl.client, textRecognizer: recognizer)

        let outcome = try await session.paste("你好", options: .restoringPasteboard)

        #expect(outcome == PasteOutcome(promptAppeared: true, promptAllowed: false, pasteboardRestored: false))
        let calls = devicectl.calls
        #expect(!calls.contains { $0.arguments.starts(with: Self.restoreCommand) })
        #expect(recognizer.requestedLanguages.count == 2)
        #expect(transport.takeEvents() == Self.commandVEvents)
        #expect(!Self.macPasteboardHoldsTheSavedContents(try Self.savedPasteboardName(in: calls)))
    }

    @Test("a paste prompt that appears only on the second reading is allowed, then the pasteboard is restored")
    func latePromptIsAllowedThenThePasteboardIsRestored() async throws {
        let clock = ImmediateClock()
        let transport = RecordingInputTransport(clock: clock)
        let devicectl = PasteboardDevicectl(transport: transport, clock: clock)
        let recognizer = RecordingTextRecognizer(results: [[Self.noteTitle], [Self.promptTitle, Self.allowButton]])
        let session = InputSession.recording(
            transport: transport, clock: clock, devicectl: devicectl.client, textRecognizer: recognizer)

        let outcome = try await session.paste("你好", options: [.allowingPrompt, .restoringPasteboard])

        #expect(outcome == PasteOutcome(promptAppeared: true, promptAllowed: true, pasteboardRestored: true))
        let calls = devicectl.calls
        let name = try Self.savedPasteboardName(in: calls)
        // The second reading is at 1130 ms; the tap on Allow lasts until 1210 ms and settles until 1310 ms.
        #expect(calls.last == DevicectlCall(
            arguments: Self.restoreArguments(hostPasteboard: name), time: .milliseconds(1610), eventsSentBefore: Self.commandVEvents.count + 3))
        let allowCenter = try ScreenGeometry.iPhone11.normalizedPoint(for: .pixels(x: 414, y: 918))
        #expect(transport.takeEvents() == Self.commandVEvents + [
            .touch(TouchContacts(primary: allowCenter), .start, at: .milliseconds(1130)),
            .touch(TouchContacts(primary: allowCenter), .end, at: .milliseconds(1210)),
            .barrier(at: .milliseconds(1210)),
        ])
        #expect(!Self.macPasteboardHoldsTheSavedContents(name))
    }

    @Test("when the text cannot be written, the saved pasteboard is written back and the code is kept")
    func failedWriteRestoresThePasteboard() async throws {
        let clock = ImmediateClock()
        let transport = RecordingInputTransport(clock: clock)
        let devicectl = PasteboardDevicectl(transport: transport, clock: clock, failingCommands: [Self.writeCommand])
        let session = InputSession.recording(transport: transport, clock: clock, devicectl: devicectl.client)

        let error = try await #require(throws: DeviceUseError.self) {
            try await session.paste("你好", options: .restoringPasteboard)
        }

        #expect(error.code == .devicectlFailed)
        #expect(error.description.contains("Nothing was pasted, and the device pasteboard was restored"))
        #expect(error.description.contains("devicectl exited with status 1."))
        #expect(transport.takeEvents().isEmpty)
        let calls = devicectl.calls
        let name = try Self.savedPasteboardName(in: calls)
        #expect(calls.map { Array($0.arguments.prefix(4)) } == [Self.saveCommand, Self.writeCommand + ["--device"], Self.restoreCommand])
        #expect(calls.last?.arguments == Self.restoreArguments(hostPasteboard: name))
        #expect(!Self.macPasteboardHoldsTheSavedContents(name))
    }

    @Test("when Command-V cannot be sent, the saved pasteboard is written back and the code is kept")
    func failedCommandVRestoresThePasteboard() async throws {
        let clock = ImmediateClock()
        let transport = RecordingInputTransport(clock: clock, failingKeyUsage: 0x19)
        let devicectl = PasteboardDevicectl(transport: transport, clock: clock)
        let recognizer = RecordingTextRecognizer(lines: [])
        let session = InputSession.recording(
            transport: transport, clock: clock, devicectl: devicectl.client, textRecognizer: recognizer)

        let error = try await #require(throws: DeviceUseError.self) {
            try await session.paste("你好", options: [.allowingPrompt, .restoringPasteboard])
        }

        #expect(error.code == .coreDeviceFailed)
        #expect(error.description.contains("Nothing was pasted, and the device pasteboard was restored"))
        #expect(error.description.contains("RecordingInputTransport was told to fail key usage 25."))
        // Command went down, V failed, so Command is released before anything else happens.
        #expect(transport.takeEvents() == [
            .key(usage: Self.command, isDown: true, at: .zero),
            .key(usage: Self.command, isDown: false, at: .zero),
            .barrier(at: .zero),
        ])
        #expect(recognizer.requestedLanguages.isEmpty)
        let calls = devicectl.calls
        let name = try Self.savedPasteboardName(in: calls)
        #expect(calls.map { Array($0.arguments.prefix(4)) } == [Self.saveCommand, Self.writeCommand + ["--device"], Self.restoreCommand])
        #expect(calls.last?.arguments == Self.restoreArguments(hostPasteboard: name))
        #expect(!Self.macPasteboardHoldsTheSavedContents(name))
    }

    @Test("a device pasteboard that was empty is emptied again afterwards, since devicectl writes nothing back from an empty Mac pasteboard")
    func emptyPasteboardIsEmptiedAgain() async throws {
        let clock = ImmediateClock()
        let transport = RecordingInputTransport(clock: clock)
        let devicectl = PasteboardDevicectl(transport: transport, clock: clock, deviceHoldsNothing: true)
        let session = InputSession.recording(
            transport: transport, clock: clock, devicectl: devicectl.client, textRecognizer: RecordingTextRecognizer(lines: []))

        let outcome = try await session.paste("你好", options: .restoringPasteboard)

        #expect(outcome == PasteOutcome(promptAppeared: false, promptAllowed: false, pasteboardRestored: true, pasteboardWasEmpty: true))
        let calls = devicectl.calls
        #expect(calls.map { Array($0.arguments.prefix(4)) } == [
            Self.saveCommand,
            Self.writeCommand + ["--device"],
            Self.screenshotCommand + ["--device"],
            Self.screenshotCommand + ["--device"],
            Self.writeCommand + ["--device"],
        ])
        #expect(calls.last == DevicectlCall(
            arguments: Self.writeCommand + ["--device", Self.deviceIdentifier],
            time: .milliseconds(1430),
            eventsSentBefore: Self.commandVEvents.count,
            standardInput: ""))
        #expect(transport.takeEvents() == Self.commandVEvents)
    }

    @Test("when Command-V cannot be sent after a pasteboard that was empty was written, it is emptied again rather than transferred back")
    func failedCommandVEmptiesAnEmptyPasteboardAgain() async throws {
        let clock = ImmediateClock()
        let transport = RecordingInputTransport(clock: clock, failingKeyUsage: 0x19)
        let devicectl = PasteboardDevicectl(transport: transport, clock: clock, deviceHoldsNothing: true)
        let session = InputSession.recording(transport: transport, clock: clock, devicectl: devicectl.client)

        let error = try await #require(throws: DeviceUseError.self) {
            try await session.paste("你好", options: .restoringPasteboard)
        }

        #expect(error.description.contains("Nothing was pasted, and the device pasteboard was emptied again, as it was before"))
        #expect(transport.takeEvents() == [
            .key(usage: Self.command, isDown: true, at: .zero),
            .key(usage: Self.command, isDown: false, at: .zero),
            .barrier(at: .zero),
        ])
        let calls = devicectl.calls
        #expect(calls.map { Array($0.arguments.prefix(4)) } == [
            Self.saveCommand, Self.writeCommand + ["--device"], Self.writeCommand + ["--device"],
        ])
        #expect(calls.last?.standardInput == "")
    }

    @Test("when the text cannot be written and restoring fails too, the message says the pasteboard may hold the text")
    func failedWriteAndFailedRestoreSaysThePasteboardMayHoldTheText() async throws {
        let clock = ImmediateClock()
        let transport = RecordingInputTransport(clock: clock)
        let devicectl = PasteboardDevicectl(
            transport: transport, clock: clock, failingCommands: [Self.writeCommand, Self.restoreCommand])
        let session = InputSession.recording(transport: transport, clock: clock, devicectl: devicectl.client)

        let error = try await #require(throws: DeviceUseError.self) {
            try await session.paste("你好", options: .restoringPasteboard)
        }

        #expect(error.code == .devicectlFailed)
        #expect(error.description.contains("Nothing was pasted"))
        #expect(error.description.contains("could not be restored and may hold the pasted text"))
        #expect(transport.takeEvents().isEmpty)
        let calls = devicectl.calls
        #expect(calls.last?.arguments.starts(with: Self.restoreCommand) == true)
        #expect(!Self.macPasteboardHoldsTheSavedContents(try Self.savedPasteboardName(in: calls)))
    }
}
