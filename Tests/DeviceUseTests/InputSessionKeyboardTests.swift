import Testing
import DeviceUse
import TestingSupport

@Suite("Buttons and keyboard input")
struct InputSessionKeyboardTests {
    @Test("pressing Home sends Consumer usage 0x40 down, then up 100 ms later")
    func homeButtonSendsConsumerUsageDownThenUp() async throws {
        let clock = ImmediateClock()
        let transport = RecordingInputTransport(clock: clock)
        let session = InputSession.recording(transport: transport, clock: clock)

        try await session.press(.home)

        #expect(transport.takeEvents() == [
            .button(consumerUsage: 0x40, isDown: true, at: .zero),
            .button(consumerUsage: 0x40, isDown: false, at: .milliseconds(100)),
            .barrier(at: .milliseconds(100)),
        ])
    }

    @Test("typed text holds Shift around uppercase letters and shifted symbols only")
    func typeTextWrapsShiftedCharactersInShift() async throws {
        let clock = ImmediateClock()
        let transport = RecordingInputTransport(clock: clock)
        let session = InputSession.recording(transport: transport, clock: clock)

        try await session.typeText("aB!")

        let shift: UInt16 = 0xE1
        #expect(transport.takeEvents() == [
            .key(usage: 0x04, isDown: true, at: .zero),
            .key(usage: 0x04, isDown: false, at: .milliseconds(30)),
            .key(usage: shift, isDown: true, at: .milliseconds(60)),
            .key(usage: 0x05, isDown: true, at: .milliseconds(60)),
            .key(usage: 0x05, isDown: false, at: .milliseconds(90)),
            .key(usage: shift, isDown: false, at: .milliseconds(90)),
            .key(usage: shift, isDown: true, at: .milliseconds(120)),
            .key(usage: 0x1E, isDown: true, at: .milliseconds(120)),
            .key(usage: 0x1E, isDown: false, at: .milliseconds(150)),
            .key(usage: shift, isDown: false, at: .milliseconds(150)),
            .barrier(at: .milliseconds(150)),
        ])
    }

    @Test("spaces, tabs and line breaks are typed with their own keys", arguments: [
        (" ", UInt16(0x2C)), ("\t", UInt16(0x2B)), ("\n", UInt16(0x28)),
    ])
    func typesWhitespace(text: String, expectedUsage: UInt16) async throws {
        let clock = ImmediateClock()
        let transport = RecordingInputTransport(clock: clock)
        let session = InputSession.recording(transport: transport, clock: clock)

        try await session.typeText(text)

        #expect(transport.takeEvents().first == .key(usage: expectedUsage, isDown: true, at: .zero))
    }

    @Test("text a US keyboard cannot type is rejected before any key is sent", arguments: ["héllo", "你好", "ok 😀"])
    func typeTextRejectsUnsupportedCharacters(text: String) async throws {
        let clock = ImmediateClock()
        let transport = RecordingInputTransport(clock: clock)
        let session = InputSession.recording(transport: transport, clock: clock)

        await #expect {
            try await session.typeText(text)
        } throws: { DeviceUseError.Code.unsupportedCharacter ~= $0 }
        #expect(transport.takeEvents().isEmpty)
    }

    @Test("the refusal points to pasting, by the command and by the library call, since either may have asked to type")
    func unsupportedCharacterMessagePointsToPaste() async throws {
        let clock = ImmediateClock()
        let session = InputSession.recording(transport: RecordingInputTransport(clock: clock), clock: clock)

        let error = try await #require(throws: DeviceUseError.self) {
            try await session.typeText("中文")
        }

        #expect(error.code == .unsupportedCharacter)
        #expect(error.description.contains("device-use paste"))
        #expect(error.description.contains("InputSession.paste(_:options:)"))
    }

    @Test("a shortcut holds its modifiers before the key goes down and releases them after it comes up")
    func typeKeyPressesModifiersAroundTheKey() async throws {
        let clock = ImmediateClock()
        let transport = RecordingInputTransport(clock: clock)
        let session = InputSession.recording(transport: transport, clock: clock)
        let keyV = try #require(KeyboardKey(character: "v"))

        try await session.typeKey(keyV, modifierFlags: [.command, .shift])

        let shift: UInt16 = 0xE1
        let command: UInt16 = 0xE3
        #expect(transport.takeEvents() == [
            .key(usage: shift, isDown: true, at: .zero),
            .key(usage: command, isDown: true, at: .zero),
            .key(usage: 0x19, isDown: true, at: .zero),
            .key(usage: 0x19, isDown: false, at: .milliseconds(30)),
            .key(usage: command, isDown: false, at: .milliseconds(30)),
            .key(usage: shift, isDown: false, at: .milliseconds(30)),
            .barrier(at: .milliseconds(30)),
        ])
    }

    @Test("a key exists for an unshifted character and not for a shifted one")
    func keyboardKeyForCharacter() {
        #expect(KeyboardKey(character: "a") == KeyboardKey(usage: 0x04))
        #expect(KeyboardKey(character: "/") == KeyboardKey(usage: 0x38))
        #expect(KeyboardKey(character: "A") == nil)
        #expect(KeyboardKey(character: "?") == nil)
    }

    @Test("a button press of zero duration is a programming error")
    func zeroDurationButtonPressStopsTheProcess() async {
        await #expect(processExitsWith: .failure) {
            let clock = ImmediateClock()
            let session = InputSession.recording(transport: RecordingInputTransport(clock: clock), clock: clock)
            try? await session.press(.home, forDuration: .zero)
        }
    }
}
