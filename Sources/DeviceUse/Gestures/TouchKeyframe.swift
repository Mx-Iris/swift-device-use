/// Where the fingers are at one moment of a ``InputSession/touch(through:)`` gesture, and how long until
/// the next moment.
///
/// ```swift
/// // Two fingers pinching in over half a second, then resting for 0.2 seconds before lifting.
/// try await session.touch(through: [
///     TouchKeyframe(.pixels(x: 300, y: 900), .pixels(x: 528, y: 900), duration: .milliseconds(500)),
///     TouchKeyframe(.pixels(x: 380, y: 900), .pixels(x: 448, y: 900), duration: .milliseconds(200)),
/// ])
/// ```
public struct TouchKeyframe: Hashable, Sendable {
    /// One location per finger: one for one finger, two for two.
    public var locations: [ScreenLocation]
    /// For every keyframe but the last, how long the fingers take to move on to the next keyframe; for the
    /// last, how long they stay before lifting. Zero moves on, or lifts, at once.
    public var duration: Duration

    public init(_ locations: ScreenLocation..., duration: Duration) {
        self.init(locations: locations, duration: duration)
    }

    public init(locations: [ScreenLocation], duration: Duration) {
        self.locations = locations
        self.duration = duration
    }
}
