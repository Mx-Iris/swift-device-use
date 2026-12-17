import Testing
import DeviceUse
import TestingSupport

@Suite("Input from a cancelled task")
struct InputSessionCancellationTests {
    /// Runs `send` on a task that is already cancelled when it starts sending.
    private func sendFromACancelledTask(_ send: @escaping @Sendable () async throws -> Void) async -> (any Error)? {
        let task = Task {
            while !Task.isCancelled {
                await Task.yield()
            }
            try await send()
        }
        task.cancel()
        do {
            try await task.value
            return nil
        } catch {
            return error
        }
    }

    @Test("a tap from a cancelled task sends nothing and throws CancellationError")
    func aTapFromACancelledTaskSendsNothing() async throws {
        let clock = ImmediateClock()
        let transport = RecordingInputTransport(clock: clock)
        let session = InputSession.recording(transport: transport, clock: clock)

        let error = await sendFromACancelledTask {
            try await session.tap(at: .normalized(x: 0.5, y: 0.5))
        }

        #expect(error is CancellationError)
        #expect(transport.takeEvents().isEmpty)
    }

    @Test("a key from a cancelled task sends nothing and throws CancellationError")
    func aKeyFromACancelledTaskSendsNothing() async throws {
        let clock = ImmediateClock()
        let transport = RecordingInputTransport(clock: clock)
        let session = InputSession.recording(transport: transport, clock: clock)

        let error = await sendFromACancelledTask {
            try await session.typeKey(.return, modifierFlags: .command)
        }

        #expect(error is CancellationError)
        #expect(transport.takeEvents().isEmpty)
    }

    @Test("a button press from a cancelled task sends nothing and throws CancellationError")
    func aButtonPressFromACancelledTaskSendsNothing() async throws {
        let clock = ImmediateClock()
        let transport = RecordingInputTransport(clock: clock)
        let session = InputSession.recording(transport: transport, clock: clock)

        let error = await sendFromACancelledTask {
            try await session.press(.home)
        }

        #expect(error is CancellationError)
        #expect(transport.takeEvents().isEmpty)
    }
}
