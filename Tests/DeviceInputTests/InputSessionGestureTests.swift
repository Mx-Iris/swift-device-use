import Testing
import DeviceInput
import TestingSupport

@Suite("Double tap, drag and keyframe touches")
struct InputSessionGestureTests {
    private func onFinger(_ horizontal: Double) -> TouchContacts {
        TouchContacts(primary: NormalizedPoint(horizontal: horizontal, vertical: 0.5))
    }

    private func onTwoFingers(_ firstHorizontal: Double, _ secondHorizontal: Double) -> TouchContacts {
        TouchContacts(
            primary: NormalizedPoint(horizontal: firstHorizontal, vertical: 0.5),
            secondary: NormalizedPoint(horizontal: secondHorizontal, vertical: 0.5))
    }

    @Test("a double tap is two 50 ms touches at one point, starting 150 ms apart")
    func doubleTapSendsTwoShortTouchesAtOnePoint() async throws {
        let clock = ImmediateClock()
        let transport = RecordingInputTransport(clock: clock)
        let session = InputSession.recording(transport: transport, clock: clock)

        try await session.doubleTap(at: .normalized(x: 0.5, y: 0.5))

        #expect(transport.takeEvents() == [
            .touch(onFinger(0.5), .start, at: .zero),
            .touch(onFinger(0.5), .end, at: .milliseconds(50)),
            .touch(onFinger(0.5), .start, at: .milliseconds(150)),
            .touch(onFinger(0.5), .end, at: .milliseconds(200)),
            .barrier(at: .milliseconds(200)),
        ])
    }

    @Test("a drag holds still, reports the start once, then moves frame by frame and lifts at the end")
    func pressThenDragHoldsReportsTheStartThenMovesAndLifts() async throws {
        let clock = ImmediateClock()
        let transport = RecordingInputTransport(clock: clock)
        let session = InputSession.recording(transport: transport, clock: clock)

        try await session.press(
            at: .normalized(x: 0, y: 0.5),
            forDuration: .milliseconds(100),
            thenDragTo: .normalized(x: 1, y: 0.5),
            duration: .milliseconds(64))

        #expect(transport.takeEvents() == [
            .touch(onFinger(0), .start, at: .zero),
            .touch(onFinger(0), .move, at: .milliseconds(100)),
            .touch(onFinger(0.25), .move, at: .milliseconds(116)),
            .touch(onFinger(0.5), .move, at: .milliseconds(132)),
            .touch(onFinger(0.75), .move, at: .milliseconds(148)),
            .touch(onFinger(1), .move, at: .milliseconds(164)),
            .touch(onFinger(1), .end, at: .milliseconds(164)),
            .barrier(at: .milliseconds(164)),
        ])
    }

    @Test("keyframes move in straight lines over each keyframe's duration and hold the last before lifting")
    func keyframesMoveInStraightLinesAndHoldTheLastFrame() async throws {
        let clock = ImmediateClock()
        let transport = RecordingInputTransport(clock: clock)
        let session = InputSession.recording(transport: transport, clock: clock)

        try await session.touch(through: [
            TouchKeyframe(.normalized(x: 0, y: 0.5), duration: .milliseconds(32)),
            TouchKeyframe(.normalized(x: 1, y: 0.5), duration: .milliseconds(100)),
        ])

        #expect(transport.takeEvents() == [
            .touch(onFinger(0), .start, at: .zero),
            .touch(onFinger(0.5), .move, at: .milliseconds(16)),
            .touch(onFinger(1), .move, at: .milliseconds(32)),
            .touch(onFinger(1), .end, at: .milliseconds(132)),
            .barrier(at: .milliseconds(132)),
        ])
    }

    @Test("two-finger keyframes move both fingers together")
    func twoFingerKeyframesMoveBothFingers() async throws {
        let clock = ImmediateClock()
        let transport = RecordingInputTransport(clock: clock)
        let session = InputSession.recording(transport: transport, clock: clock)

        try await session.touch(through: [
            TouchKeyframe(.normalized(x: 0.25, y: 0.5), .normalized(x: 0.75, y: 0.5), duration: .milliseconds(32)),
            TouchKeyframe(.normalized(x: 0.375, y: 0.5), .normalized(x: 0.625, y: 0.5), duration: .zero),
        ])

        #expect(transport.takeEvents() == [
            .touch(onTwoFingers(0.25, 0.75), .start, at: .zero),
            .touch(onTwoFingers(0.3125, 0.6875), .move, at: .milliseconds(16)),
            .touch(onTwoFingers(0.375, 0.625), .move, at: .milliseconds(32)),
            .touch(onTwoFingers(0.375, 0.625), .end, at: .milliseconds(32)),
            .barrier(at: .milliseconds(32)),
        ])
    }

    @Test("a keyframe of zero duration jumps to the next one without positions in between")
    func zeroDurationKeyframeJumpsWithoutIntermediateFrames() async throws {
        let clock = ImmediateClock()
        let transport = RecordingInputTransport(clock: clock)
        let session = InputSession.recording(transport: transport, clock: clock)

        try await session.touch(through: [
            TouchKeyframe(.normalized(x: 0, y: 0.5), duration: .zero),
            TouchKeyframe(.normalized(x: 1, y: 0.5), duration: .milliseconds(32)),
            TouchKeyframe(.normalized(x: 0.5, y: 0.5), duration: .zero),
        ])

        #expect(transport.takeEvents() == [
            .touch(onFinger(0), .start, at: .zero),
            .touch(onFinger(1), .move, at: .zero),
            .touch(onFinger(0.75), .move, at: .milliseconds(16)),
            .touch(onFinger(0.5), .move, at: .milliseconds(32)),
            .touch(onFinger(0.5), .end, at: .milliseconds(32)),
            .barrier(at: .milliseconds(32)),
        ])
    }

    @Test("when a keyframe move fails, every finger is lifted where it last was")
    func touchLiftsEveryFingerWhenSendingFails() async throws {
        let clock = ImmediateClock()
        let transport = RecordingInputTransport(clock: clock, failingTouchPhase: .move)
        let session = InputSession.recording(transport: transport, clock: clock)

        await #expect {
            try await session.touch(through: [
                TouchKeyframe(.normalized(x: 0.25, y: 0.5), .normalized(x: 0.75, y: 0.5), duration: .milliseconds(32)),
                TouchKeyframe(.normalized(x: 0.375, y: 0.5), .normalized(x: 0.625, y: 0.5), duration: .zero),
            ])
        } throws: { DeviceInputError.Code.coreDeviceFailed ~= $0 }

        #expect(transport.takeEvents() == [
            .touch(onTwoFingers(0.25, 0.75), .start, at: .zero),
            .touch(onTwoFingers(0.25, 0.75), .end, at: .milliseconds(16)),
            .barrier(at: .milliseconds(16)),
        ])
    }

    @Test("a keyframe off the screen sends nothing")
    func offScreenKeyframeSendsNothing() async throws {
        let clock = ImmediateClock()
        let transport = RecordingInputTransport(clock: clock)
        let session = InputSession.recording(transport: transport, clock: clock)

        await #expect {
            try await session.touch(through: [
                TouchKeyframe(.pixels(x: 100, y: 100), duration: .milliseconds(100)),
                TouchKeyframe(.pixels(x: 100, y: 5000), duration: .zero),
            ])
        } throws: { DeviceInputError.Code.locationOutOfBounds ~= $0 }
        #expect(transport.takeEvents().isEmpty)
    }

    @Test("keyframes with different numbers of fingers are a programming error")
    func mixedFingerCountsStopTheProcess() async {
        await #expect(processExitsWith: .failure) {
            let clock = ImmediateClock()
            let session = InputSession.recording(transport: RecordingInputTransport(clock: clock), clock: clock)
            try? await session.touch(through: [
                TouchKeyframe(.normalized(x: 0.25, y: 0.5), .normalized(x: 0.75, y: 0.5), duration: .milliseconds(32)),
                TouchKeyframe(.normalized(x: 0.5, y: 0.5), duration: .zero),
            ])
        }
    }

    @Test("a drag without a hold is a programming error")
    func zeroHoldDragStopsTheProcess() async {
        await #expect(processExitsWith: .failure) {
            let clock = ImmediateClock()
            let session = InputSession.recording(transport: RecordingInputTransport(clock: clock), clock: clock)
            try? await session.press(
                at: .normalized(x: 0, y: 0), forDuration: .zero, thenDragTo: .normalized(x: 1, y: 1))
        }
    }
}
