import Foundation

/// One touch event and when to send it, measured from the start of the gesture.
package struct TimedTouch: Hashable, Sendable {
    package var offset: Duration
    package var contacts: TouchContacts
    package var phase: TouchPhase

    package init(offset: Duration, contacts: TouchContacts, phase: TouchPhase) {
        self.offset = offset
        self.contacts = contacts
        self.phase = phase
    }
}

/// Turns gestures into timed touch events. Pure: it decides what to send and when, nothing else.
package enum GesturePlanner {
    /// How long a tap keeps the finger down; long enough for every control to see a touch, short enough
    /// not to count as a long press.
    package static let tapHoldDuration = Duration.milliseconds(80)

    package static func tap(at point: NormalizedPoint) -> [TimedTouch] {
        press(at: point, duration: tapHoldDuration)
    }

    package static func press(at point: NormalizedPoint, duration: Duration) -> [TimedTouch] {
        let contacts = TouchContacts(primary: point)
        return [
            TimedTouch(offset: .zero, contacts: contacts, phase: .start),
            TimedTouch(offset: duration, contacts: contacts, phase: .end),
        ]
    }

    /// How long each touch of a double tap keeps the finger down. Xcode's device interaction uses the same.
    package static let doubleTapHoldDuration = Duration.milliseconds(50)
    /// The pause between the two touches of a double tap, so they start 150 ms apart.
    package static let doubleTapGap = Duration.milliseconds(100)

    /// Two short touches at one point: down at 0, up at 50 ms, down at 150 ms, up at 200 ms.
    package static func doubleTap(at point: NormalizedPoint) -> [TimedTouch] {
        let secondTouchStart = doubleTapHoldDuration + doubleTapGap
        return press(at: point, duration: doubleTapHoldDuration)
            + press(at: point, duration: doubleTapHoldDuration).map { touch in
                TimedTouch(offset: secondTouchStart + touch.offset, contacts: touch.contacts, phase: touch.phase)
            }
    }

    /// Moves one finger in a straight line, reporting its position once per `frameInterval`, and lifts it
    /// at the destination when `duration` has passed.
    package static func swipe(
        from origin: NormalizedPoint,
        to destination: NormalizedPoint,
        duration: Duration,
        frameInterval: Duration
    ) -> [TimedTouch] {
        movement(duration: duration, frameInterval: frameInterval) { fraction in
            TouchContacts(primary: origin.interpolated(towards: destination, fraction: fraction))
        }
    }

    /// Touches down at `origin` and stays there for `holdDuration`, reports the finger at `origin` once so
    /// a long-press recognizer sees a held touch, then moves to `destination` over `duration`, reporting once
    /// per `frameInterval`, and lifts there.
    package static func pressThenDrag(
        from origin: NormalizedPoint,
        to destination: NormalizedPoint,
        holdDuration: Duration,
        duration: Duration,
        frameInterval: Duration
    ) -> [TimedTouch] {
        let start = TouchContacts(primary: origin)
        let moves = intermediatePositions(from: holdDuration, duration: duration, frameInterval: frameInterval) { fraction in
            TouchContacts(primary: origin.interpolated(towards: destination, fraction: fraction))
        }
        return [
            TimedTouch(offset: .zero, contacts: start, phase: .start),
            TimedTouch(offset: holdDuration, contacts: start, phase: .move),
        ] + moves + [
            TimedTouch(offset: holdDuration + duration, contacts: TouchContacts(primary: destination), phase: .end),
        ]
    }

    /// Touches down at the first keyframe, moves in a straight line to each next keyframe over the earlier
    /// keyframe's duration, reporting once per `frameInterval`, stays at the last keyframe for its duration
    /// and lifts. A keyframe of zero duration jumps to the next one without intermediate positions.
    ///
    /// Every keyframe must place the same number of fingers.
    package static func keyframes(_ keyframes: [PlannedKeyframe], frameInterval: Duration) -> [TimedTouch] {
        guard let firstKeyframe = keyframes.first, let lastKeyframe = keyframes.last else {
            return []
        }
        var touches = [TimedTouch(offset: .zero, contacts: firstKeyframe.contacts, phase: .start)]
        var segmentStart = Duration.zero
        for (keyframe, nextKeyframe) in zip(keyframes, keyframes.dropFirst()) {
            if keyframe.duration == .zero {
                touches.append(TimedTouch(offset: segmentStart, contacts: nextKeyframe.contacts, phase: .move))
            } else {
                touches += intermediatePositions(
                    from: segmentStart, duration: keyframe.duration, frameInterval: frameInterval
                ) { fraction in
                    keyframe.contacts.interpolated(towards: nextKeyframe.contacts, fraction: fraction)
                }
            }
            segmentStart += keyframe.duration
        }
        touches.append(TimedTouch(offset: segmentStart + lastKeyframe.duration, contacts: lastKeyframe.contacts, phase: .end))
        return touches
    }

    /// The largest distance from the center to either finger at the start or end of a pinch, as a fraction of
    /// the screen width.
    package static let pinchOuterRadius = 0.3
    /// The distance from the center to each finger during a rotation, as a fraction of the screen width.
    package static let rotationRadius = 0.2
    /// Two-finger gestures closer to the screen edge than this, as a fraction of the screen width, have no
    /// room for the fingers.
    package static let minimumTwoFingerRadius = 0.02

    /// Places two fingers on a horizontal line through `center` and moves them apart (`scale` above 1) or
    /// together (`scale` below 1) until their distance has changed by `scale`.
    package static func pinch(
        around center: NormalizedPoint,
        scale: Double,
        duration: Duration,
        frameInterval: Duration
    ) throws -> [TimedTouch] {
        let roomToEdge = min(center.horizontal, 1 - center.horizontal)
        let outerRadius = min(pinchOuterRadius, roomToEdge)
        let startRadius = scale >= 1 ? outerRadius / scale : outerRadius
        let endRadius = startRadius * scale
        guard min(startRadius, endRadius) >= minimumTwoFingerRadius else {
            throw DeviceInputError(
                .locationOutOfBounds,
                "A pinch by \(scale) around (\(center.horizontal), \(center.vertical)) leaves no room between the fingers or to the screen edge.")
        }
        return movement(duration: duration, frameInterval: frameInterval) { fraction in
            let radius = startRadius + (endRadius - startRadius) * fraction
            return TouchContacts(
                primary: NormalizedPoint(horizontal: center.horizontal - radius, vertical: center.vertical),
                secondary: NormalizedPoint(horizontal: center.horizontal + radius, vertical: center.vertical))
        }
    }

    /// Places two fingers on opposite sides of `center` and turns them around it by `radians`, clockwise on
    /// screen for positive angles.
    ///
    /// - Parameter widthToHeightRatio: The screen's pixel width divided by its pixel height, so the fingers
    ///   follow a circle in pixels rather than an ellipse in fractions of the screen.
    package static func rotate(
        around center: NormalizedPoint,
        by radians: Double,
        widthToHeightRatio: Double,
        duration: Duration,
        frameInterval: Duration
    ) throws -> [TimedTouch] {
        let verticalRoom = min(center.vertical, 1 - center.vertical) / widthToHeightRatio
        let radius = min(rotationRadius, center.horizontal, 1 - center.horizontal, verticalRoom)
        guard radius >= minimumTwoFingerRadius else {
            throw DeviceInputError(
                .locationOutOfBounds,
                "A rotation around (\(center.horizontal), \(center.vertical)) is too close to the screen edge.")
        }
        return movement(duration: duration, frameInterval: frameInterval) { fraction in
            let angle = radians * fraction
            let horizontalOffset = radius * cos(angle)
            let verticalOffset = radius * sin(angle) * widthToHeightRatio
            return TouchContacts(
                primary: NormalizedPoint(
                    horizontal: center.horizontal - horizontalOffset, vertical: center.vertical - verticalOffset),
                secondary: NormalizedPoint(
                    horizontal: center.horizontal + horizontalOffset, vertical: center.vertical + verticalOffset))
        }
    }

    /// Touches down at `contactsAt(0)`, reports `contactsAt(fraction)` once per `frameInterval` until
    /// `duration` has passed, and lifts at `contactsAt(1)`.
    private static func movement(
        duration: Duration,
        frameInterval: Duration,
        contactsAt: (_ fraction: Double) -> TouchContacts
    ) -> [TimedTouch] {
        [TimedTouch(offset: .zero, contacts: contactsAt(0), phase: .start)]
            + intermediatePositions(from: .zero, duration: duration, frameInterval: frameInterval, contactsAt: contactsAt)
            + [TimedTouch(offset: duration, contacts: contactsAt(1), phase: .end)]
    }

    /// The `.move` events of one straight movement that starts at `startOffset`: one per `frameInterval`,
    /// the last at `startOffset + duration` with `contactsAt(1)`.
    private static func intermediatePositions(
        from startOffset: Duration,
        duration: Duration,
        frameInterval: Duration,
        contactsAt: (_ fraction: Double) -> TouchContacts
    ) -> [TimedTouch] {
        let stepCount = max(1, Int((duration / frameInterval).rounded()))
        return (1...stepCount).map { stepIndex in
            let fraction = Double(stepIndex) / Double(stepCount)
            return TimedTouch(offset: startOffset + duration * fraction, contacts: contactsAt(fraction), phase: .move)
        }
    }
}

/// One keyframe of a `touch(through:)` gesture after its locations became normalized points.
package struct PlannedKeyframe: Hashable, Sendable {
    package var contacts: TouchContacts
    /// For every keyframe but the last, how long the fingers take to reach the next keyframe; for the last,
    /// how long they stay before lifting.
    package var duration: Duration

    package init(contacts: TouchContacts, duration: Duration) {
        self.contacts = contacts
        self.duration = duration
    }
}

extension NormalizedPoint {
    package func interpolated(towards destination: NormalizedPoint, fraction: Double) -> NormalizedPoint {
        NormalizedPoint(
            horizontal: horizontal + (destination.horizontal - horizontal) * fraction,
            vertical: vertical + (destination.vertical - vertical) * fraction)
    }
}

extension TouchContacts {
    /// Moves every finger a `fraction` of the way to where it is in `destination`; both must place the same
    /// number of fingers.
    package func interpolated(towards destination: TouchContacts, fraction: Double) -> TouchContacts {
        TouchContacts(
            primary: primary.interpolated(towards: destination.primary, fraction: fraction),
            secondary: secondary.flatMap { secondaryPoint in
                destination.secondary.map { secondaryPoint.interpolated(towards: $0, fraction: fraction) }
            })
    }
}
