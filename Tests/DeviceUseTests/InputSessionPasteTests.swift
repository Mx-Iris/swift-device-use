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

    /// A devicectl that accepts every pasteboard write and captures `width` × `height` screenshots.
    private static func pastingAndCapturing(width: Int = 828, height: Int = 1792) -> DevicectlClient {
        let screenshots = DevicectlClient.capturingScreenshots(width: width, height: height)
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

    @Test("a prompt on a landscape screenshot fails with locationOutOfBounds saying the text was sent, and nothing is tapped")
    func promptOnALandscapeScreenshotIsNotTapped() async throws {
        let clock = ImmediateClock()
        let transport = RecordingInputTransport(clock: clock)
        let session = InputSession.recording(
            transport: transport,
            clock: clock,
            devicectl: Self.pastingAndCapturing(width: 1792, height: 828),
            textRecognizer: RecordingTextRecognizer(lines: [Self.promptTitle, Self.allowButton]))

        let error = try await #require(throws: DeviceUseError.self) {
            try await session.paste("你好", options: .allowingPrompt)
        }

        #expect(error.code == .locationOutOfBounds)
        #expect(error.description.contains("landscape"))
        #expect(error.description.contains("Command-V was sent"))
        #expect(transport.takeEvents() == Self.commandVEvents)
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
