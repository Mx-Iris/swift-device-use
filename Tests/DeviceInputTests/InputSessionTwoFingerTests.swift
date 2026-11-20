import Foundation
import Testing
import DeviceInput
import TestingSupport

@Suite("Two-finger gestures")
struct InputSessionTwoFingerTests {
    private let tolerance = 1e-9

    /// The two fingers of every touch, with the touch's phase and time.
    private func fingerPairs(
        _ events: [RecordingInputTransport.Event],
        sourceLocation: SourceLocation = #_sourceLocation
    ) throws -> [(primary: NormalizedPoint, secondary: NormalizedPoint, phase: TouchPhase, offset: Duration)] {
        try events.compactMap { event in
            guard case let .touch(contacts, phase, offset) = event else { return nil }
            let secondary = try #require(contacts.secondary, "every touch of a two-finger gesture has two fingers", sourceLocation: sourceLocation)
            return (contacts.primary, secondary, phase, offset)
        }
    }

    /// Distance between two points in pixels of the iPhone 11 screen.
    private func pixelDistance(_ first: NormalizedPoint, _ second: NormalizedPoint) -> Double {
        let horizontal = (second.horizontal - first.horizontal) * 828
        let vertical = (second.vertical - first.vertical) * 1792
        return (horizontal * horizontal + vertical * vertical).squareRoot()
    }

    @Test("a pinch moves two fingers symmetrically about the center and changes their distance by the scale")
    func pinchMovesTwoContactsSymmetricallyAroundTheCenter() async throws {
        let clock = ImmediateClock()
        let transport = RecordingInputTransport(clock: clock)
        let session = InputSession.recording(transport: transport, clock: clock)

        try await session.pinch(around: .normalized(x: 0.5, y: 0.4), scale: 0.5, duration: .milliseconds(64))

        let pairs = try fingerPairs(transport.takeEvents())
        #expect(pairs.map(\.phase) == [.start, .move, .move, .move, .move, .end])
        for pair in pairs {
            #expect(abs((pair.primary.horizontal + pair.secondary.horizontal) / 2 - 0.5) < tolerance)
            #expect(pair.primary.vertical == 0.4 && pair.secondary.vertical == 0.4)
        }
        let first = try #require(pairs.first)
        let last = try #require(pairs.last)
        #expect(abs(pixelDistance(last.primary, last.secondary) / pixelDistance(first.primary, first.secondary) - 0.5) < tolerance)
        #expect(last.offset == .milliseconds(64))
    }

    @Test("spreading starts the fingers closer and ends them farther apart")
    func pinchOutSpreadsTheFingers() async throws {
        let clock = ImmediateClock()
        let transport = RecordingInputTransport(clock: clock)
        let session = InputSession.recording(transport: transport, clock: clock)

        try await session.pinch(around: .normalized(x: 0.5, y: 0.5), scale: 3, duration: .milliseconds(32))

        let pairs = try fingerPairs(transport.takeEvents())
        let first = try #require(pairs.first)
        let last = try #require(pairs.last)
        #expect(abs(pixelDistance(last.primary, last.secondary) / pixelDistance(first.primary, first.secondary) - 3) < tolerance)
        #expect(last.primary.horizontal >= 0 && last.secondary.horizontal <= 1)
    }

    @Test("a rotation keeps both fingers the same pixel distance from the center and turns them by the angle")
    func rotateKeepsBothContactsAtTheSameRadius() async throws {
        let clock = ImmediateClock()
        let transport = RecordingInputTransport(clock: clock)
        let session = InputSession.recording(transport: transport, clock: clock)
        let center = NormalizedPoint(horizontal: 0.5, vertical: 0.5)

        try await session.rotate(around: .normalized(x: 0.5, y: 0.5), by: .pi / 2, duration: .milliseconds(64))

        let pairs = try fingerPairs(transport.takeEvents())
        let radius = pixelDistance(center, try #require(pairs.first).primary)
        for pair in pairs {
            #expect(abs(pixelDistance(center, pair.primary) - radius) < 1e-6)
            #expect(abs(pixelDistance(center, pair.secondary) - radius) < 1e-6)
        }
        // A quarter turn clockwise moves the right-hand finger from the right of the center to below it.
        let first = try #require(pairs.first)
        let last = try #require(pairs.last)
        #expect(first.secondary.horizontal > 0.5 && abs(first.secondary.vertical - 0.5) < tolerance)
        #expect(abs(last.secondary.horizontal - 0.5) < tolerance && last.secondary.vertical > 0.5)
    }

    @Test("a two-finger gesture at the screen edge is rejected without touching the screen")
    func rejectsGesturesAtTheEdge() async throws {
        let clock = ImmediateClock()
        let transport = RecordingInputTransport(clock: clock)
        let session = InputSession.recording(transport: transport, clock: clock)

        await #expect {
            try await session.pinch(around: .normalized(x: 0.001, y: 0.5), scale: 0.5)
        } throws: { DeviceInputError.Code.locationOutOfBounds ~= $0 }
        await #expect {
            try await session.rotate(around: .normalized(x: 0.5, y: 0.999), by: 1)
        } throws: { DeviceInputError.Code.locationOutOfBounds ~= $0 }
        #expect(transport.takeEvents().isEmpty)
    }
}
