import Foundation
import Synchronization
import Testing
import DeviceInput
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
            throw DeviceInputError(.devicectlFailed, "devicectl exited with status 1.")
        }
        let session = InputSession.recording(transport: transport, clock: clock, devicectl: devicectl)

        await #expect {
            try await session.paste("hello")
        } throws: { DeviceInputError.Code.devicectlFailed ~= $0 }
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
        } throws: { DeviceInputError.Code.devicectlFailed ~= $0 }
        #expect(transport.takeEvents().isEmpty)
    }
}
