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

    /// Moves one finger in a straight line, reporting its position once per `frameInterval`, and lifts it
    /// at the destination when `duration` has passed.
    package static func swipe(
        from origin: NormalizedPoint,
        to destination: NormalizedPoint,
        duration: Duration,
        frameInterval: Duration
    ) -> [TimedTouch] {
        let stepCount = max(1, Int((duration / frameInterval).rounded()))
        var touches = [TimedTouch(offset: .zero, contacts: TouchContacts(primary: origin), phase: .start)]
        for stepIndex in 1...stepCount {
            let fraction = Double(stepIndex) / Double(stepCount)
            touches.append(TimedTouch(
                offset: duration * fraction,
                contacts: TouchContacts(primary: origin.interpolated(towards: destination, fraction: fraction)),
                phase: .move))
        }
        touches.append(TimedTouch(offset: duration, contacts: TouchContacts(primary: destination), phase: .end))
        return touches
    }
}

extension NormalizedPoint {
    package func interpolated(towards destination: NormalizedPoint, fraction: Double) -> NormalizedPoint {
        NormalizedPoint(
            horizontal: horizontal + (destination.horizontal - horizontal) * fraction,
            vertical: vertical + (destination.vertical - vertical) * fraction)
    }
}
