import Testing
import DeviceInput
import TestingSupport

@Suite("Touch input")
struct InputSessionTouchTests {
    private let center = NormalizedPoint(horizontal: 0.5, vertical: 0.5)

    @Test("a tap touches down, lifts 80 ms later at the same point, then waits for the device")
    func tapSendsStartThenEndAtTheSamePointThenBarrier() async throws {
        let clock = ImmediateClock()
        let transport = RecordingInputTransport(clock: clock)
        let session = InputSession.recording(transport: transport, clock: clock)

        try await session.tap(at: .normalized(x: 0.5, y: 0.5))

        #expect(transport.takeEvents() == [
            .touch(TouchContacts(primary: center), .start, at: .zero),
            .touch(TouchContacts(primary: center), .end, at: .milliseconds(80)),
            .barrier(at: .milliseconds(80)),
        ])
    }

    @Test("a call returns only after the settle duration has passed since the barrier")
    func waitsForTheSettleDuration() async throws {
        let clock = ImmediateClock()
        let transport = RecordingInputTransport(clock: clock)
        var configuration = InputSession.Configuration()
        configuration.settleDuration = .milliseconds(250)
        let session = InputSession.recording(transport: transport, clock: clock, configuration: configuration)

        try await session.tap(at: .normalized(x: 0.5, y: 0.5))

        _ = transport.takeEvents()
        #expect(clock.elapsed == .milliseconds(80 + 250))
    }

    @Test("a long press holds the finger down for the requested duration")
    func longPressHoldsForTheRequestedDuration() async throws {
        let clock = ImmediateClock()
        let transport = RecordingInputTransport(clock: clock)
        let session = InputSession.recording(transport: transport, clock: clock)

        try await session.press(at: .normalized(x: 0.5, y: 0.5), forDuration: .seconds(1))

        #expect(transport.takeEvents() == [
            .touch(TouchContacts(primary: center), .start, at: .zero),
            .touch(TouchContacts(primary: center), .end, at: .seconds(1)),
            .barrier(at: .seconds(1)),
        ])
    }

    @Test("a swipe reports the finger's position once per frame along a straight line")
    func swipeInterpolatesPositionsAtTheFrameInterval() async throws {
        let clock = ImmediateClock()
        let transport = RecordingInputTransport(clock: clock)
        let session = InputSession.recording(transport: transport, clock: clock)

        try await session.swipe(
            from: .normalized(x: 0, y: 0.5), to: .normalized(x: 1, y: 0.5), duration: .milliseconds(64))

        func contact(_ horizontal: Double) -> TouchContacts {
            TouchContacts(primary: NormalizedPoint(horizontal: horizontal, vertical: 0.5))
        }
        #expect(transport.takeEvents() == [
            .touch(contact(0), .start, at: .zero),
            .touch(contact(0.25), .move, at: .milliseconds(16)),
            .touch(contact(0.5), .move, at: .milliseconds(32)),
            .touch(contact(0.75), .move, at: .milliseconds(48)),
            .touch(contact(1), .move, at: .milliseconds(64)),
            .touch(contact(1), .end, at: .milliseconds(64)),
            .barrier(at: .milliseconds(64)),
        ])
    }

    @Test("when a move fails the finger is still lifted where it last was")
    func liftsTheFingerWhenAMoveFails() async throws {
        let clock = ImmediateClock()
        let transport = RecordingInputTransport(clock: clock, failingTouchPhase: .move)
        let session = InputSession.recording(transport: transport, clock: clock)

        await #expect {
            try await session.swipe(
                from: .normalized(x: 0, y: 0.5), to: .normalized(x: 1, y: 0.5), duration: .milliseconds(64))
        } throws: { DeviceInputError.Code.coreDeviceFailed ~= $0 }

        let origin = TouchContacts(primary: NormalizedPoint(horizontal: 0, vertical: 0.5))
        #expect(transport.takeEvents() == [
            .touch(origin, .start, at: .zero),
            .touch(origin, .end, at: .milliseconds(16)),
            .barrier(at: .milliseconds(16)),
        ])
    }

    @Test("a location off the screen sends nothing")
    func sendsNothingForAnOffScreenLocation() async throws {
        let clock = ImmediateClock()
        let transport = RecordingInputTransport(clock: clock)
        let session = InputSession.recording(transport: transport, clock: clock)

        await #expect {
            try await session.tap(at: .pixels(x: 2000, y: 10))
        } throws: { DeviceInputError.Code.locationOutOfBounds ~= $0 }
        #expect(transport.takeEvents().isEmpty)
    }

    @Test("a press of zero duration is a programming error")
    func zeroDurationPressStopsTheProcess() async {
        await #expect(processExitsWith: .failure) {
            let clock = ImmediateClock()
            let session = InputSession.recording(transport: RecordingInputTransport(clock: clock), clock: clock)
            try? await session.press(at: .normalized(x: 0.5, y: 0.5), forDuration: .zero)
        }
    }

    @Test("a swipe of zero duration is a programming error")
    func zeroDurationSwipeStopsTheProcess() async {
        await #expect(processExitsWith: .failure) {
            let clock = ImmediateClock()
            let session = InputSession.recording(transport: RecordingInputTransport(clock: clock), clock: clock)
            try? await session.swipe(from: .normalized(x: 0, y: 0), to: .normalized(x: 1, y: 1), duration: .zero)
        }
    }
}
