import Foundation
import os.log
import FoundationToolbox

/// Sends touch, keyboard and hardware-button input to one connected iPhone or iPad.
///
/// ```swift
/// let session = try await InputSession(device: "JH's iPhone")
/// try await session.tap(at: .pixels(x: 509, y: 818))
/// try await session.swipe(from: .normalized(x: 0.85, y: 0.5), to: .normalized(x: 0.15, y: 0.5))
/// ```
///
/// Input goes through CoreDevice's remote HID capabilities, the channel Xcode's Device Hub uses. The device
/// must be connected by cable, unlocked and in Developer Mode, with the developer disk image mounted.
///
/// Every method returns once the device has the input: it ends with a barrier and waits
/// ``Configuration/settleDuration``, so a short-lived process can exit right after a call without losing
/// events. Calls on one session run one after another.
@Loggable(subsystem: loggingSubsystem)
public actor InputSession {
    public struct Configuration: Sendable {
        /// How long each method waits after its final barrier, so the device consumes every event before
        /// the call returns.
        public var settleDuration: Duration = .milliseconds(100)
        /// How often a moving finger reports its position.
        public var frameInterval: Duration = .milliseconds(16)

        public init() {}
    }

    /// The device this session drives.
    public nonisolated let device: DeviceDescription
    /// The size of the device's primary screen when the session started.
    public nonisolated let screen: ScreenGeometry

    private let transport: any InputTransport
    private let devicectl: DevicectlClient
    private let textRecognizer: any TextRecognizing
    private let configuration: Configuration
    private let clock: any Clock<Duration>

    /// Starts a session with a connected physical device.
    ///
    /// - Parameter identifier: A CoreDevice identifier, UDID, ECID, serial number or device name, matched
    ///   like `devicectl --device`. `nil` chooses the only connected physical device.
    public init(device identifier: String? = nil, configuration: Configuration = Configuration()) async throws {
        let devicectl = DevicectlClient.live
        let resolvedDevice = try DeviceResolver.resolve(identifier, among: try await devicectl.listDevices())
        guard let description = DeviceDescription(resolvedDevice) else {
            throw DeviceUseError(.devicectlFailed, "devicectl reported a device identifier that is not a UUID: \(resolvedDevice.identifier).")
        }
        // The capability list cannot be checked here: CoreDevice lists remote HID only while it has a tunnel
        // to the device, and the tunnel is often idle. A device without remote input fails on the first
        // action with `.inputUnavailable`.
        let screen = try await devicectl.primaryDisplayGeometry(ofDevice: resolvedDevice.identifier)
        let transport = try await CoreDeviceInputTransport(coreDeviceIdentifier: description.coreDeviceIdentifier)
        self.init(
            device: description,
            screen: screen,
            transport: transport,
            devicectl: devicectl,
            textRecognizer: VisionTextRecognizer(),
            configuration: configuration,
            clock: ContinuousClock())
        #log(.info, "Input session started with \(description.name, privacy: .public), screen \(screen.pixelWidth) × \(screen.pixelHeight) px")
    }

    package init(
        device: DeviceDescription,
        screen: ScreenGeometry,
        transport: any InputTransport,
        devicectl: DevicectlClient,
        textRecognizer: any TextRecognizing = VisionTextRecognizer(),
        configuration: Configuration = Configuration(),
        clock: any Clock<Duration>
    ) {
        self.device = device
        self.screen = screen
        self.transport = transport
        self.devicectl = devicectl
        self.textRecognizer = textRecognizer
        self.configuration = configuration
        self.clock = clock
    }

    /// Every physical iPhone and iPad CoreDevice knows, connected or not.
    public static func availableDevices() async throws -> [DeviceDescription] {
        try await DevicectlClient.live.listDevices()
            .filter(\.isPhysical)
            .compactMap(DeviceDescription.init)
    }

    // MARK: - Touch

    /// Touches the screen briefly at `location`.
    public func tap(at location: ScreenLocation) async throws {
        let point = try screen.normalizedPoint(for: location)
        try await perform(GesturePlanner.tap(at: point))
        #log(.info, "Tapped at \(location.description, privacy: .public)")
    }

    /// Touches `location` twice in quick succession, as a double tap.
    public func doubleTap(at location: ScreenLocation) async throws {
        let point = try screen.normalizedPoint(for: location)
        try await perform(GesturePlanner.doubleTap(at: point))
        #log(.info, "Double-tapped at \(location.description, privacy: .public)")
    }

    /// Touches the screen at `location` and holds for `duration`, as a long press.
    public func press(at location: ScreenLocation, forDuration duration: Duration) async throws {
        precondition(duration > .zero, "A press must last longer than zero.")
        let point = try screen.normalizedPoint(for: location)
        try await perform(GesturePlanner.press(at: point, duration: duration))
        #log(.info, "Pressed at \(location.description, privacy: .public) for \(duration.description, privacy: .public)")
    }

    /// Touches `start`, holds for `holdDuration`, then drags to `end` over `duration` without lifting, as
    /// for reordering a list or dragging an item.
    public func press(
        at start: ScreenLocation,
        forDuration holdDuration: Duration = .milliseconds(500),
        thenDragTo end: ScreenLocation,
        duration: Duration = .seconds(1)
    ) async throws {
        precondition(holdDuration > .zero, "The hold before a drag must last longer than zero.")
        precondition(duration > .zero, "A drag must last longer than zero.")
        let origin = try screen.normalizedPoint(for: start)
        let destination = try screen.normalizedPoint(for: end)
        try await perform(GesturePlanner.pressThenDrag(
            from: origin,
            to: destination,
            holdDuration: holdDuration,
            duration: duration,
            frameInterval: configuration.frameInterval))
        #log(.info, "Dragged from \(start.description, privacy: .public) to \(end.description, privacy: .public)")
    }

    /// Moves one or two fingers through `keyframes` in straight lines, then lifts them.
    ///
    /// The fingers touch down at the first keyframe, move to each next keyframe over the earlier keyframe's
    /// duration, and stay at the last keyframe for its duration before lifting. Every keyframe must place the
    /// same number of fingers, one or two. Throws ``DeviceUseError/Code/locationOutOfBounds`` before
    /// anything is sent when a location is off the screen.
    public func touch(through keyframes: [TouchKeyframe]) async throws {
        precondition(!keyframes.isEmpty, "A touch needs at least one keyframe.")
        let fingerCount = keyframes[0].locations.count
        precondition((1...2).contains(fingerCount), "A touch moves one or two fingers.")
        precondition(
            keyframes.allSatisfy { $0.locations.count == fingerCount },
            "Every keyframe of a touch must place the same number of fingers.")
        precondition(keyframes.allSatisfy { $0.duration >= .zero }, "A keyframe's duration cannot be negative.")
        let plannedKeyframes = try keyframes.map { keyframe in
            let points = try keyframe.locations.map { try screen.normalizedPoint(for: $0) }
            return PlannedKeyframe(
                contacts: TouchContacts(primary: points[0], secondary: points.count > 1 ? points[1] : nil),
                duration: keyframe.duration)
        }
        try await perform(GesturePlanner.keyframes(plannedKeyframes, frameInterval: configuration.frameInterval))
        #log(.info, "Touched with \(fingerCount) fingers through \(keyframes.count) keyframes")
    }

    /// Moves one finger from `start` to `end` in a straight line over `duration`.
    public func swipe(from start: ScreenLocation, to end: ScreenLocation, duration: Duration = .milliseconds(300)) async throws {
        precondition(duration > .zero, "A swipe must last longer than zero.")
        let origin = try screen.normalizedPoint(for: start)
        let destination = try screen.normalizedPoint(for: end)
        try await perform(GesturePlanner.swipe(
            from: origin, to: destination, duration: duration, frameInterval: configuration.frameInterval))
        #log(.info, "Swiped from \(start.description, privacy: .public) to \(end.description, privacy: .public)")
    }

    /// Pinches two fingers around `center`: a `scale` above 1 spreads them apart (zoom in), below 1 brings
    /// them together (zoom out).
    public func pinch(around center: ScreenLocation, scale: Double, duration: Duration = .milliseconds(400)) async throws {
        precondition(scale > 0, "A pinch scale must be greater than zero.")
        precondition(duration > .zero, "A pinch must last longer than zero.")
        let centerPoint = try screen.normalizedPoint(for: center)
        try await perform(GesturePlanner.pinch(
            around: centerPoint, scale: scale, duration: duration, frameInterval: configuration.frameInterval))
        #log(.info, "Pinched by \(scale) around \(center.description, privacy: .public)")
    }

    /// Turns two fingers around `center` by `radians`, clockwise on screen for positive angles.
    public func rotate(around center: ScreenLocation, by radians: Double, duration: Duration = .milliseconds(400)) async throws {
        precondition(duration > .zero, "A rotation must last longer than zero.")
        let centerPoint = try screen.normalizedPoint(for: center)
        try await perform(GesturePlanner.rotate(
            around: centerPoint,
            by: radians,
            widthToHeightRatio: Double(screen.pixelWidth) / Double(screen.pixelHeight),
            duration: duration,
            frameInterval: configuration.frameInterval))
        #log(.info, "Rotated by \(radians) radians around \(center.description, privacy: .public)")
    }

    // MARK: - Screen

    /// Captures the device's primary screen.
    ///
    /// The screenshot is upright as the user sees it. Its pixels are the coordinates
    /// ``ScreenLocation/pixels(x:y:orientation:)`` takes, given the orientation the interface was in. The
    /// capture goes through `devicectl` and sends no input.
    public func screenshot() async throws -> Screenshot {
        let fileManager = FileManager.default
        let destination = fileManager.temporaryDirectory.appending(path: "device-use-screenshot-\(UUID().uuidString).png")
        defer { try? fileManager.removeItem(at: destination) }
        let size = try await devicectl.captureScreenshot(ofDevice: device.coreDeviceIdentifier.uuidString, to: destination)
        let pngData: Data
        do {
            pngData = try Data(contentsOf: destination)
        } catch {
            throw DeviceUseError(
                .devicectlFailed,
                "devicectl reported a screenshot but left no file at \(destination.path(percentEncoded: false)): \(error)")
        }
        #log(.info, "Captured a \(size.width) × \(size.height) screenshot")
        return Screenshot(pngRepresentation: pngData, pixelWidth: size.width, pixelHeight: size.height)
    }

    /// How the interface is turned now, read from the device's primary display (about 0.3 seconds). It is
    /// the orientation of a screenshot taken now, the one to pass to ``ScreenLocation/pixels(x:y:orientation:)``
    /// and its siblings for coordinates read off it.
    ///
    /// - Throws: ``DeviceUseError/Code/devicectlFailed`` when the display reports an angle that is not a
    ///   quarter turn.
    public var screenOrientation: ScreenOrientation {
        get async throws {
            let geometry = try await devicectl.primaryDisplayGeometry(ofDevice: device.coreDeviceIdentifier.uuidString)
            guard let screenOrientation = geometry.screenOrientation else {
                throw DeviceUseError(
                    .devicectlFailed,
                    "devicectl reported the display turned \(geometry.rotationFromNativeOrientation) degrees, which is not a quarter turn.")
            }
            return screenOrientation
        }
    }

    /// How the interface was turned when the session started; reading it costs nothing. Portrait when the
    /// display reported an angle that is not a quarter turn.
    public nonisolated var screenOrientationAtStart: ScreenOrientation {
        screen.screenOrientation ?? .portrait
    }

    /// The device's orientation: the one it was last set to with ``setOrientation(_:)``, or else how the
    /// device is physically held.
    public var orientation: DeviceOrientation {
        get async throws {
            let name = try await devicectl.deviceOrientation(ofDevice: device.coreDeviceIdentifier.uuidString)
            guard let orientation = DeviceOrientation(rawValue: name) else {
                throw DeviceUseError(.devicectlFailed, "devicectl reported an orientation this package does not know: \(name).")
            }
            return orientation
        }
    }

    /// Makes the device report `orientation`, as if it were turned that way, so apps that follow the device
    /// rotate their interface. The device keeps reporting it until it is set again.
    ///
    /// Setting it does not change how screen locations are read: pass the orientation a screenshot was taken
    /// in to ``ScreenLocation/pixels(x:y:orientation:)`` and its siblings.
    public func setOrientation(_ orientation: DeviceOrientation) async throws {
        try await devicectl.setDeviceOrientation(orientation.rawValue, ofDevice: device.coreDeviceIdentifier.uuidString)
        #log(.info, "Set the orientation to \(orientation.rawValue, privacy: .public)")
    }

    // MARK: - Text

    /// How long a wait for text pauses between one reading of the screen and the next.
    private static let textPollingInterval: Duration = .milliseconds(250)

    /// Why text to look for must not be empty: empty text matches no line, so it would never be found and
    /// would always have disappeared.
    private static let emptyTextMessage = "The text to look for cannot be empty or only whitespace."

    /// Takes a screenshot and returns the one line that reads `text`.
    ///
    /// Lines that equal `text` win over lines that only contain it; whitespace, letter case and character
    /// width are ignored (see ``Swift/Collection/matching(_:)``). The line's frame is in the screenshot's
    /// pixels: pass the orientation the screenshot was taken in to ``RecognizedText/location(orientation:)``.
    ///
    /// `text` must hold something other than whitespace.
    ///
    /// - Throws: ``DeviceUseError/Code/textNotFound`` when no line reads it,
    ///   ``DeviceUseError/Code/multipleTextsMatched`` when several do.
    public func locateText(
        _ text: String,
        languages: [Locale.Language] = TextRecognitionLanguages.standard
    ) async throws -> RecognizedText {
        precondition(text.contains { !$0.isWhitespace }, Self.emptyTextMessage)
        let line = try onlyLine(reading: text, in: try await readTextOnScreen(languages: languages))
        #log(.info, "Located text at \(line.frame.midX), \(line.frame.midY)")
        return line
    }

    /// Takes screenshots until one line reads `text`, at least once and until `timeout` has passed.
    ///
    /// The screen is always read once, however short the timeout, so a first recognition that is slow to
    /// start does not count against it.
    ///
    /// `text` must hold something other than whitespace.
    ///
    /// - Throws: ``DeviceUseError/Code/textNotFound`` when no line reads it in time,
    ///   ``DeviceUseError/Code/multipleTextsMatched`` as soon as several do.
    public func waitForText(
        _ text: String,
        timeout: Duration = .seconds(10),
        languages: [Locale.Language] = TextRecognitionLanguages.standard
    ) async throws -> RecognizedText {
        precondition(text.contains { !$0.isWhitespace }, Self.emptyTextMessage)
        precondition(timeout >= .zero, "A timeout cannot be negative.")
        let foundLine = try await repeatUntilFound(timeout: timeout) {
            try onlyLine(of: try await linesOnScreen(reading: text, languages: languages), reading: text)
        }
        guard let foundLine else {
            throw DeviceUseError(.textNotFound, "\"\(text)\" did not appear on the screen of \(device.name) within \(timeout).")
        }
        #log(.info, "Text appeared at \(foundLine.frame.midX), \(foundLine.frame.midY)")
        return foundLine
    }

    /// Takes screenshots until no line reads `text`, at least once and until `timeout` has passed.
    ///
    /// The screen is always read once, however short the timeout, so a first recognition that is slow to
    /// start does not count against it.
    ///
    /// `text` must hold something other than whitespace.
    ///
    /// - Throws: ``DeviceUseError/Code/textNotFound`` when a line still reads it after `timeout`.
    public func waitForTextToDisappear(
        _ text: String,
        timeout: Duration = .seconds(10),
        languages: [Locale.Language] = TextRecognitionLanguages.standard
    ) async throws {
        precondition(text.contains { !$0.isWhitespace }, Self.emptyTextMessage)
        precondition(timeout >= .zero, "A timeout cannot be negative.")
        let disappeared = try await repeatUntilFound(timeout: timeout) { () async throws -> Bool? in
            try await linesOnScreen(reading: text, languages: languages).isEmpty ? true : nil
        }
        guard disappeared != nil else {
            throw DeviceUseError(.textNotFound, "\"\(text)\" is still on the screen of \(device.name) after \(timeout).")
        }
        #log(.info, "Text disappeared")
    }

    // MARK: - Still screen

    /// How much a channel of a pixel may differ, in levels of 255, and the pixel still count as unchanged.
    /// Translucent materials render with noise below one level from frame to frame.
    private static let stableScreenChannelTolerance: UInt8 = 2

    /// How many of every 10,000 pixels of a screenshot may change while the screen still counts as
    /// unchanged: 0.03%. A blinking text cursor changes about 0.012% and the status bar clock about 0.013% of
    /// an iPhone screen.
    private static let stableScreenChangedPixelsPerTenThousand = 3

    /// The least time from one screenshot to the next. A screenshot takes about 0.55 seconds on a device, so
    /// this only paces screenshots that come back faster.
    private static let stableScreenPollingInterval: Duration = .milliseconds(250)

    /// Takes screenshots until the screen stays unchanged for `stableDuration`, and returns the last one.
    ///
    /// Each screenshot is compared with the first of the current still period, so a slow fade adds up to
    /// a change. A pixel counts as changed when a channel differs by more than 2 of 255 levels; the screen
    /// counts as unchanged while at most 0.03% of the screenshot's pixels changed, so a blinking text cursor,
    /// the status bar clock and rendering noise in translucent materials do not count. `region`, a rectangle
    /// of whole pixels on the screenshot measured from its top-left corner, limits the comparison to that
    /// rectangle; the threshold stays a share of the whole screenshot. A screenshot of another size (the
    /// interface turned) counts as a change. Times are taken when screenshots start, so a screenshot that
    /// started just before `timeout` is still looked at, and the call can return up to one screenshot's time
    /// (about 0.55 seconds on a device) after `timeout`.
    ///
    /// - Precondition: `stableDuration` is positive, `timeout` is at least `stableDuration`, and `region`
    ///   is a non-empty rectangle of whole pixels.
    /// - Throws: ``DeviceUseError/Code/screenNotStable`` when the screen still changed after `timeout`,
    ///   ``DeviceUseError/Code/locationOutOfBounds`` when `region` reaches past a screenshot.
    public func waitForStableScreen(
        for stableDuration: Duration = .seconds(1),
        timeout: Duration = .seconds(10),
        in region: CGRect? = nil
    ) async throws -> Screenshot {
        precondition(stableDuration > .zero, "The screen has to hold still for a positive duration.")
        precondition(timeout >= stableDuration, "The timeout cannot be shorter than the time the screen has to hold still.")
        let elapsedTime = startStopwatch()

        // Every time is taken when a screenshot starts, counted from the first one: a screenshot takes about
        // 0.55 seconds on a device, and measuring a still period from one screenshot's start to another's end
        // would accept less stillness than asked for. So the screen has held still for the duration once a
        // screenshot that started that long after the first of the still period matches it, and the wait
        // gives up at the first screenshot that started at or after the timeout without completing a still
        // period. The last screenshot can therefore end up to one screenshot's time after the timeout. With
        // both measured from the same first start, a screen that never moved always completes its still
        // period no later than the timeout, which is at least the still duration.
        let firstCaptureStarted = elapsedTime()
        var lastCaptureStarted = firstCaptureStarted
        var reference = try await stableScreenSample(in: region)
        var stillSince = firstCaptureStarted
        var lastChange: CGRect?
        while true {
            let sinceLastCapture = elapsedTime() - lastCaptureStarted
            if sinceLastCapture < Self.stableScreenPollingInterval {
                try await clock.sleep(for: Self.stableScreenPollingInterval - sinceLastCapture)
            }
            lastCaptureStarted = elapsedTime()
            let latest = try await stableScreenSample(in: region)

            let change = Self.change(from: reference, to: latest, in: region)
            if let change {
                reference = latest
                stillSince = lastCaptureStarted
                lastChange = change
            } else if lastCaptureStarted - stillSince >= stableDuration {
                #log(.info, "The screen held still for \(String(describing: stableDuration), privacy: .public) after \(String(describing: elapsedTime()), privacy: .public)")
                return latest.screenshot
            }
            guard lastCaptureStarted - firstCaptureStarted < timeout else {
                let changeLocation = lastChange.map { change in
                    "; the last change was inside pixels \(change.regionDescription) (x, y, width, height)"
                } ?? ""
                throw DeviceUseError(
                    .screenNotStable,
                    "The screen of \(device.name) kept changing for \(timeout)\(changeLocation). Watch only the region that matters, or wait longer.")
            }
        }
    }

    /// A screenshot and its pixels, for comparing with the next.
    private struct StableScreenSample {
        var screenshot: Screenshot
        var pixels: ScreenshotPixels
    }

    /// Takes a screenshot, checks that `region` lies on it and decodes its pixels.
    private func stableScreenSample(in region: CGRect?) async throws -> StableScreenSample {
        let screenshot = try await screenshot()
        if let region {
            try screenshot.checkContains(region)
        }
        return StableScreenSample(screenshot: screenshot, pixels: try ScreenshotPixels(decoding: screenshot))
    }

    /// Where `latest` changed from `reference` inside `region`, or `nil` when the change is too small to
    /// count. A screenshot of another size changed everywhere.
    private static func change(from reference: StableScreenSample, to latest: StableScreenSample, in region: CGRect?) -> CGRect? {
        let latestPixels = latest.pixels
        guard latestPixels.pixelWidth == reference.pixels.pixelWidth,
              latestPixels.pixelHeight == reference.pixels.pixelHeight
        else {
            return CGRect(x: 0, y: 0, width: latestPixels.pixelWidth, height: latestPixels.pixelHeight)
        }
        let difference = latestPixels.difference(
            from: reference.pixels, within: region, channelTolerance: stableScreenChannelTolerance)
        // In whole numbers, so 24 of 80,000 pixels is exactly the 0.03% that still counts as unchanged.
        let pixelCount = latestPixels.pixelWidth * latestPixels.pixelHeight
        let changedTooMuch = difference.changedPixelCount * 10_000 > pixelCount * stableScreenChangedPixelsPerTenThousand
        return changedTooMuch ? difference.changedBounds : nil
    }

    /// Takes a screenshot, reads the orientation the interface is in and recognizes the lines of text on the
    /// screenshot, so their frames can be converted to the native portrait orientation.
    ///
    /// For about a second after the interface turns, the display reports the new orientation while the
    /// screenshot still shows the old one. When the screenshot's shape disagrees with the orientation, the
    /// session waits ``interfaceTurnRetryDelay`` and takes both again; text is recognized only on a screenshot
    /// that agrees.
    ///
    /// - Throws: ``DeviceUseError/Code/locationOutOfBounds`` when they still disagree, and
    ///   ``DeviceUseError/Code/devicectlFailed`` when the display reports an angle that is not a quarter turn.
    package func readTextOnScreenInInterfaceOrientation(
        languages: [Locale.Language] = TextRecognitionLanguages.standard
    ) async throws -> OrientedTextOnScreen {
        do {
            return try await orient(try await screenshot(), recognizedLines: nil, languages: languages)
        } catch let turning as InterfaceTurning {
            throw DeviceUseError(.locationOutOfBounds, "The interface is turning (\(turning.detail)); try again.")
        }
    }

    /// How long to wait before taking the screenshot again when its shape disagrees with the orientation the
    /// display reports. The screenshot catches up with the display within about a second of a turn.
    private static let interfaceTurnRetryDelay: Duration = .seconds(1)

    /// A screenshot whose shape still disagrees with the orientation the display reports after the retry.
    private struct InterfaceTurning: Error {
        var screenshot: Screenshot
        var orientation: ScreenOrientation

        /// Such as "the screenshot is 828 × 1792 but the display reports landscape-left".
        var detail: String {
            "the screenshot is \(screenshot.pixelWidth) × \(screenshot.pixelHeight) but the display reports \(orientation)"
        }
    }

    /// `screenshot`, its lines and the orientation the interface is in, read now. When the screenshot's shape
    /// disagrees with the orientation, waits ``interfaceTurnRetryDelay`` and takes a new screenshot and reads
    /// the orientation again. The lines are recognized unless `recognizedLines` already holds the lines of
    /// `screenshot` and it was kept.
    ///
    /// - Throws: ``InterfaceTurning`` when the retried screenshot and orientation still disagree.
    private func orient(
        _ screenshot: Screenshot,
        recognizedLines: [RecognizedText]?,
        languages: [Locale.Language]
    ) async throws -> OrientedTextOnScreen {
        var screenshot = screenshot
        var recognizedLines = recognizedLines
        var orientation = try await screenOrientation
        if !shapeOf(screenshot, agreesWith: orientation) {
            #log(.info, "Screenshot \(screenshot.pixelWidth) × \(screenshot.pixelHeight) disagrees with \(orientation.description, privacy: .public); retrying")
            try await clock.sleep(for: Self.interfaceTurnRetryDelay)
            screenshot = try await self.screenshot()
            recognizedLines = nil
            orientation = try await screenOrientation
            guard shapeOf(screenshot, agreesWith: orientation) else {
                throw InterfaceTurning(screenshot: screenshot, orientation: orientation)
            }
        }
        let lines: [RecognizedText]
        if let recognizedLines {
            lines = recognizedLines
        } else {
            lines = try await textRecognizer.recognizeText(in: screenshot, languages: languages)
        }
        return OrientedTextOnScreen(textOnScreen: TextOnScreen(screenshot: screenshot, lines: lines), orientation: orientation)
    }

    /// Whether `screenshot` is turned a quarter from the native screen exactly when `orientation` is.
    private nonisolated func shapeOf(_ screenshot: Screenshot, agreesWith orientation: ScreenOrientation) -> Bool {
        isTurnedAQuarter(screenshot) == orientation.isLandscape
    }

    /// Whether `screenshot`'s width and height are swapped from the native screen's.
    private nonisolated func isTurnedAQuarter(_ screenshot: Screenshot) -> Bool {
        (screenshot.pixelWidth > screenshot.pixelHeight) != (screen.pixelWidth > screen.pixelHeight)
    }

    /// Takes a screenshot and recognizes the lines of text on it, returning both.
    ///
    /// For callers that need the screenshot the text was read from as well as the text: to save it, or to
    /// tell from its shape whether it is landscape before using the lines' frames.
    package func readTextOnScreen(languages: [Locale.Language] = TextRecognitionLanguages.standard) async throws -> TextOnScreen {
        let screenshot = try await screenshot()
        let lines = try await textRecognizer.recognizeText(in: screenshot, languages: languages)
        return TextOnScreen(screenshot: screenshot, lines: lines)
    }

    /// The one line of `textOnScreen` that reads `text`, as ``locateText(_:languages:)`` picks it.
    ///
    /// For callers that read the screen with ``readTextOnScreen(languages:)`` because they need the
    /// screenshot too.
    ///
    /// - Throws: ``DeviceUseError/Code/textNotFound`` when no line reads it,
    ///   ``DeviceUseError/Code/multipleTextsMatched`` when several do.
    package nonisolated func onlyLine(reading text: String, in textOnScreen: TextOnScreen) throws -> RecognizedText {
        guard let line = try onlyLine(of: textOnScreen.lines.matching(text), reading: text) else {
            throw DeviceUseError(.textNotFound, "No text on the screen of \(device.name) reads \"\(text)\".")
        }
        return line
    }

    /// The lines on a fresh screenshot that read `text`.
    private func linesOnScreen(reading text: String, languages: [Locale.Language]) async throws -> [RecognizedText] {
        try await readTextOnScreen(languages: languages).lines.matching(text)
    }

    /// The only line of `matches`, `nil` when there is none.
    ///
    /// - Throws: ``DeviceUseError/Code/multipleTextsMatched`` when there are several, listing each.
    private nonisolated func onlyLine(of matches: [RecognizedText], reading text: String) throws -> RecognizedText? {
        guard matches.count <= 1 else {
            let lineList = matches.map(\.description).joined(separator: ", ")
            throw DeviceUseError(
                .multipleTextsMatched,
                "\(matches.count) lines on the screen of \(device.name) read \"\(text)\": \(lineList). Use a screen location or longer text.")
        }
        return matches.first
    }

    /// Runs `attempt` until it returns a value, at least once and until `timeout` has passed on the session's
    /// clock, pausing ``textPollingInterval`` between attempts. Returns `nil` when time runs out.
    ///
    /// The last attempt starts once the timeout has passed, so the full timeout is always tried.
    private func repeatUntilFound<Found>(
        timeout: Duration,
        _ attempt: () async throws -> Found?
    ) async throws -> Found? {
        let elapsedTime = startStopwatch()
        while true {
            if let found = try await attempt() {
                return found
            }
            let elapsed = elapsedTime()
            guard elapsed < timeout else {
                return nil
            }
            try await clock.sleep(for: min(Self.textPollingInterval, timeout - elapsed))
        }
    }

    /// A function that tells how much time has passed on the session's clock since this call.
    ///
    /// For callers that report how long a wait on the session took, timed the way the session times it.
    package nonisolated func startStopwatch() -> () -> Duration {
        // Passed through a local constant: the compiler does not open the existential stored property itself.
        let sessionClock = clock
        return Self.stopwatch(startingOn: sessionClock)
    }

    /// A function that tells how much time has passed on `stopwatchClock` since this call.
    private static func stopwatch<StopwatchClock: Clock<Duration>>(startingOn stopwatchClock: StopwatchClock) -> () -> Duration {
        let start = stopwatchClock.now
        return { start.duration(to: stopwatchClock.now) }
    }

    // MARK: - Apps

    /// Installs a built app bundle, a `.app` folder built and signed for this device, and returns its bundle
    /// identifier. An installed copy of the same app is replaced.
    ///
    /// Throws ``DeviceUseError/Code/applicationNotFound`` before contacting the device when the path is not
    /// an app bundle.
    @discardableResult
    public func installApplication(at applicationURL: URL) async throws -> String {
        let bundleIdentifier = try ApplicationBundle.bundleIdentifier(ofApplicationAt: applicationURL)
        try await devicectl.installApplication(at: applicationURL, ofDevice: device.coreDeviceIdentifier.uuidString)
        #log(.info, "Installed \(bundleIdentifier, privacy: .public)")
        return bundleIdentifier
    }

    /// Launches an installed app in the foreground and returns its process identifier.
    ///
    /// - Parameters:
    ///   - arguments: The app's command-line arguments.
    ///   - environment: Variables added to the app's environment.
    ///   - terminatingExisting: Ends a running instance first, so the app starts fresh. Otherwise a running
    ///     app is brought to the foreground.
    /// - Throws: ``DeviceUseError/Code/applicationNotFound`` when no app with the bundle identifier is
    ///   installed.
    @discardableResult
    public func launchApplication(
        bundleIdentifier: String,
        arguments: [String] = [],
        environment: [String: String] = [:],
        terminatingExisting: Bool = false
    ) async throws -> Int32 {
        let coreDeviceIdentifier = device.coreDeviceIdentifier.uuidString
        let processIdentifier: Int32
        do {
            processIdentifier = try await devicectl.launchApplication(
                bundleIdentifier: bundleIdentifier,
                arguments: arguments,
                environment: environment,
                terminatingExisting: terminatingExisting,
                ofDevice: coreDeviceIdentifier)
        } catch {
            // devicectl reports a missing app only in prose; look it up rather than parse the message.
            if let installedApplications = try? await devicectl.applications(withBundleIdentifier: bundleIdentifier, ofDevice: coreDeviceIdentifier),
               installedApplications.isEmpty {
                throw DeviceUseError(.applicationNotFound, "No app with bundle identifier \(bundleIdentifier) is installed on \(device.name).")
            }
            throw error
        }
        #log(.info, "Launched \(bundleIdentifier, privacy: .public) as process \(processIdentifier)")
        return processIdentifier
    }

    /// Ends the running instance of an app with SIGTERM. Returns `false` when it was not running.
    ///
    /// - Throws: ``DeviceUseError/Code/applicationNotFound`` when no app with the bundle identifier is
    ///   installed.
    @discardableResult
    public func terminateApplication(bundleIdentifier: String) async throws -> Bool {
        let coreDeviceIdentifier = device.coreDeviceIdentifier.uuidString
        let installedApplications = try await devicectl.applications(withBundleIdentifier: bundleIdentifier, ofDevice: coreDeviceIdentifier)
        guard !installedApplications.isEmpty else {
            throw DeviceUseError(.applicationNotFound, "No app with bundle identifier \(bundleIdentifier) is installed on \(device.name).")
        }
        let bundleLocations = installedApplications.compactMap(\.url).map(Self.comparableFileLocation)
        let applicationProcesses = try await devicectl.runningProcesses(ofDevice: coreDeviceIdentifier).filter { process in
            guard let executable = process.executable.map(Self.comparableFileLocation) else {
                return false
            }
            return bundleLocations.contains { executable.hasPrefix($0) }
        }
        for process in applicationProcesses {
            try await devicectl.terminateProcess(process.processIdentifier, ofDevice: coreDeviceIdentifier)
        }
        #log(.info, "Terminated \(applicationProcesses.count) processes of \(bundleIdentifier, privacy: .public)")
        return !applicationProcesses.isEmpty
    }

    /// Removes an installed app, and its data, from the device.
    ///
    /// - Throws: ``DeviceUseError/Code/applicationNotFound`` when no app with the bundle identifier is
    ///   installed.
    public func uninstallApplication(bundleIdentifier: String) async throws {
        let coreDeviceIdentifier = device.coreDeviceIdentifier.uuidString
        let installedApplications = try await devicectl.applications(withBundleIdentifier: bundleIdentifier, ofDevice: coreDeviceIdentifier)
        guard !installedApplications.isEmpty else {
            throw DeviceUseError(.applicationNotFound, "No app with bundle identifier \(bundleIdentifier) is installed on \(device.name).")
        }
        try await devicectl.uninstallApplication(bundleIdentifier: bundleIdentifier, ofDevice: coreDeviceIdentifier)
        #log(.info, "Uninstalled \(bundleIdentifier, privacy: .public)")
    }

    /// Opens `url` on the device with the app registered for its scheme, bringing that app to the
    /// foreground: a web page opens in the default browser, a custom scheme or universal link in its app.
    ///
    /// Sends no touches or keys. Fails with ``DeviceUseError/Code/devicectlFailed`` when no app handles the
    /// URL or the device refuses.
    public func open(_ url: URL) async throws {
        try await devicectl.openURL(url, ofDevice: device.coreDeviceIdentifier.uuidString)
        #log(.info, "Opened a URL with scheme \(url.scheme ?? "", privacy: .public)")
    }

    /// A file URL string with a trailing slash and without the `/private` that iOS puts in front of `/var`,
    /// so a bundle's location is a prefix of its executable's however devicectl spells either.
    private static func comparableFileLocation(_ fileURLString: String) -> String {
        var location = fileURLString
        if location.hasPrefix("file:///private/") {
            location = "file:///" + location.dropFirst("file:///private/".count)
        }
        return location.hasSuffix("/") ? location : location + "/"
    }

    // MARK: - Hardware buttons

    /// Presses a physical button and releases it after `duration`.
    public func press(_ button: HardwareButton, forDuration duration: Duration = .milliseconds(100)) async throws {
        precondition(duration > .zero, "A button press must last longer than zero.")
        // A cancelled task sends nothing: once the button went down, the release below always follows.
        try Task.checkCancellation()
        do {
            try await transport.sendButton(consumerUsage: button.consumerUsage, isDown: true)
            do {
                try await clock.sleep(for: duration)
            } catch {
                try? await transport.sendButton(consumerUsage: button.consumerUsage, isDown: false)
                throw error
            }
            try await transport.sendButton(consumerUsage: button.consumerUsage, isDown: false)
        } catch {
            await settle()
            throw error
        }
        await settle()
        #log(.info, "Pressed the \(button.description, privacy: .public) button")
    }

    // MARK: - Keyboard

    /// Types text by pressing the keys a US keyboard layout would use, holding Shift where needed.
    ///
    /// The device feeds the keys to its active input method, so the text appears as typed only while a
    /// US English keyboard is active. Characters a US keyboard cannot type throw
    /// ``DeviceUseError/Code/unsupportedCharacter`` before any key is sent; use ``paste(_:options:)`` for them.
    public func typeText(_ text: String) async throws {
        let keystrokes = try TextKeystrokes.keystrokes(for: text)
        try await perform(KeystrokePlanner.text(keystrokes))
        #log(.info, "Typed \(text.count) characters")
    }

    /// Enters text exactly as given, whatever the device's input method, by writing it to the device's
    /// pasteboard and pressing Command-V.
    ///
    /// This replaces the contents of the device's general pasteboard. A text field must have the keyboard
    /// focus for the paste to land.
    ///
    /// The first time an app pastes what device-use wrote, iOS may ask whether to allow it, and the text
    /// appears only once someone taps Allow. With ``PasteOptions/allowingPrompt``, the session reads the
    /// screen half a second after Command-V and taps Allow when the prompt is there. Before tapping, the
    /// session reads the orientation the interface is in to tell where Allow is, as
    /// ``readTextOnScreenInInterfaceOrientation(languages:)`` does: landscape, or upside down on an iPad,
    /// which a screenshot's shape cannot tell from portrait. Without a prompt, the orientation is not read.
    ///
    /// With ``PasteOptions/restoringPasteboard``, the session first saves the device pasteboard, every item
    /// and type, to a Mac pasteboard of its own (never the Mac's general pasteboard), reads the screen for
    /// the prompt after Command-V, and writes the saved pasteboard back 0.3 seconds after the paste went
    /// through: when there was no prompt, or once Allow was tapped. A prompt that comes up late would read
    /// the restored pasteboard once allowed, so when the first reading finds none the screen is read again
    /// half a second later, and only a second reading without the prompt counts as no prompt. While the
    /// prompt still waits for Allow, the app has not read the pasteboard yet, so it is left holding the
    /// pasted text and ``PasteOutcome/pasteboardRestored`` is `false`. When writing the text or sending
    /// Command-V fails, nothing was pasted, so the saved pasteboard is written back before the error is
    /// thrown. The Mac pasteboard is removed in every case. A device pasteboard that was empty cannot be
    /// written back, since devicectl writes nothing from an empty Mac pasteboard; it is emptied instead, as
    /// far as devicectl can (one plain-text item with no characters), and
    /// ``PasteOutcome/pasteboardWasEmpty`` says so.
    ///
    /// - Throws: With ``PasteOptions/allowingPrompt``, after the text was written and Command-V sent:
    ///   ``DeviceUseError/Code/textNotFound`` when the prompt is on the screen but no line reads a known
    ///   Allow label, ``DeviceUseError/Code/multipleTextsMatched`` when several do, and
    ///   ``DeviceUseError/Code/locationOutOfBounds`` when the screenshot with the prompt still disagrees with
    ///   the orientation the display reports a second later, as while the interface turns, so where Allow is
    ///   cannot be told. Nothing is tapped then;
    ///   each message says the text was sent. With ``PasteOptions/restoringPasteboard``, every failure keeps
    ///   its code, and its message says whether anything was pasted and whether the pasteboard was restored.
    @discardableResult
    public func paste(_ text: String, options: PasteOptions = []) async throws -> PasteOutcome {
        let deviceIdentifier = device.coreDeviceIdentifier.uuidString
        let savedPasteboard = options.contains(.restoringPasteboard) ? SavedPasteboard() : nil
        // The saved copy stays on the Mac's pasteboard server until it is released, whatever happens below.
        defer { savedPasteboard?.release() }
        var savedPasteboardWasEmpty = false
        if let savedPasteboard {
            do {
                let savedItemCount = try await devicectl.transferPasteboardToHost(named: savedPasteboard.name, ofDevice: deviceIdentifier)
                savedPasteboardWasEmpty = savedItemCount == 0
            } catch let error as DeviceUseError {
                throw DeviceUseError(error.code, "Could not save the device pasteboard, so nothing was pasted: \(error.description)")
            }
        }
        do {
            try await devicectl.copyToPasteboard(text, ofDevice: deviceIdentifier)
            try await perform(KeystrokePlanner.keystroke(Self.pasteKeyUsage, modifiers: KeyModifierFlags.command.usages))
        } catch {
            guard let savedPasteboard else {
                throw error
            }
            // Nothing was pasted, so the app cannot read the saved contents instead of the text: put them back.
            throw await restoreAfterFailedPaste(
                savedPasteboard, wasEmpty: savedPasteboardWasEmpty, failure: error, ofDevice: deviceIdentifier)
        }
        var outcome = PasteOutcome()
        if options.contains(.allowingPrompt) || savedPasteboard != nil {
            do {
                outcome = try await checkPastePrompt(
                    pasting: text, tappingAllow: options.contains(.allowingPrompt), readingTwice: savedPasteboard != nil)
            } catch let error as DeviceUseError {
                let restoreNote = savedPasteboard == nil ? "" : " The device pasteboard was not restored and holds the pasted text."
                throw DeviceUseError(
                    error.code, "The text was written to the pasteboard and Command-V was sent, but \(error.description)\(restoreNote)")
            }
        }
        if let savedPasteboard, !outcome.promptAppeared || outcome.promptAllowed {
            do {
                try await clock.sleep(for: Self.pasteboardRestoreDelay)
                try await writeBack(savedPasteboard, wasEmpty: savedPasteboardWasEmpty, ofDevice: deviceIdentifier)
            } catch let error as DeviceUseError {
                throw DeviceUseError(
                    error.code,
                    "The text was pasted, but the device pasteboard could not be restored and may hold the pasted text: \(error.description)")
            }
            outcome.pasteboardRestored = true
            outcome.pasteboardWasEmpty = savedPasteboardWasEmpty
        }
        #log(.info, "Pasted \(text.count) characters; prompt appeared: \(outcome.promptAppeared), allowed: \(outcome.promptAllowed), pasteboard restored: \(outcome.pasteboardRestored), was empty: \(savedPasteboardWasEmpty)")
        return outcome
    }

    /// Puts back what the device pasteboard held before the paste: the saved Mac pasteboard, or, when the
    /// device pasteboard `wasEmpty`, an empty one as far as devicectl can make it.
    private func writeBack(_ savedPasteboard: SavedPasteboard, wasEmpty: Bool, ofDevice deviceIdentifier: String) async throws {
        if wasEmpty {
            try await devicectl.emptyPasteboard(ofDevice: deviceIdentifier)
        } else {
            try await devicectl.transferPasteboardFromHost(named: savedPasteboard.name, ofDevice: deviceIdentifier)
        }
    }

    /// Writes `savedPasteboard` back after writing the text or sending Command-V failed with `failure`, and
    /// returns the error to throw: `failure` with its code kept, saying what the pasteboard holds now.
    private func restoreAfterFailedPaste(
        _ savedPasteboard: SavedPasteboard,
        wasEmpty: Bool,
        failure: any Error,
        ofDevice deviceIdentifier: String
    ) async -> any Error {
        guard let failure = failure as? DeviceUseError else {
            // Cancellation and the like: put the pasteboard back as well as can be, and pass the error on.
            try? await writeBack(savedPasteboard, wasEmpty: wasEmpty, ofDevice: deviceIdentifier)
            return failure
        }
        do {
            try await writeBack(savedPasteboard, wasEmpty: wasEmpty, ofDevice: deviceIdentifier)
        } catch {
            let restoreFailure = (error as? DeviceUseError)?.description ?? String(describing: error)
            #log(.error, "Restoring the pasteboard after a failed paste failed too")
            return DeviceUseError(
                failure.code,
                "Nothing was pasted, but the device pasteboard could not be restored and may hold the pasted text: \(failure.description) Restoring failed: \(restoreFailure)")
        }
        #log(.info, "Restored the pasteboard after a failed paste")
        let restoredState = wasEmpty ? "emptied again, as it was before" : "restored"
        return DeviceUseError(failure.code, "Nothing was pasted, and the device pasteboard was \(restoredState): \(failure.description)")
    }

    /// The V key, for Command-V.
    private static let pasteKeyUsage: UInt16 = 0x19

    /// How long after Command-V the screen is read for the paste prompt.
    private static let pastePromptDelay: Duration = .milliseconds(500)

    /// How long after a first reading without the paste prompt the screen is read again, when restoring the
    /// pasteboard depends on the prompt not being there.
    private static let pastePromptSecondReadingDelay: Duration = .milliseconds(500)

    /// How long after the paste went through (no prompt, or Allow tapped) the saved pasteboard is written
    /// back, so the app has read the pasted text first. Nothing tells when an app reads the pasteboard.
    private static let pasteboardRestoreDelay: Duration = .milliseconds(300)

    /// What appears in the paste prompt's title in every language: the service devicectl writes the
    /// pasteboard through, as in “Notes” would like to paste from “dtpasteboardd”.
    private static let pastePromptMarker = "dtpasteboardd"

    /// The paste prompt's Allow button in English, Chinese (Simplified and Traditional), Japanese and
    /// Korean. Matched as whole lines only: each Don't Allow label contains its Allow label.
    private static let pastePromptAllowLabels = ["Allow Paste", "允许粘贴", "允許貼上", "ペーストを許可", "붙여넣기 허용"]

    /// Waits ``pastePromptDelay`` and reads the screen for the paste prompt. When it is there and
    /// `tappingAllow` is `true`, taps Allow; otherwise leaves it waiting. Allow is tapped in the orientation
    /// the interface is in, read after the screenshot; without a prompt to allow, the orientation is not read.
    ///
    /// With `readingTwice`, a first reading without the prompt is followed by a second one
    /// ``pastePromptSecondReadingDelay`` later, and the prompt is taken to be absent only when neither
    /// shows it.
    private func checkPastePrompt(pasting text: String, tappingAllow: Bool, readingTwice: Bool) async throws -> PasteOutcome {
        try await clock.sleep(for: Self.pastePromptDelay)
        var textOnScreen = try await readTextOnScreen()
        if readingTwice, !Self.showsPastePrompt(textOnScreen, pasting: text) {
            try await clock.sleep(for: Self.pastePromptSecondReadingDelay)
            textOnScreen = try await readTextOnScreen()
        }
        guard Self.showsPastePrompt(textOnScreen, pasting: text) else {
            return PasteOutcome()
        }
        guard tappingAllow else {
            return PasteOutcome(promptAppeared: true)
        }
        // The screenshot's shape cannot tell portrait from upside down, so the orientation is read whenever
        // Allow is to be tapped.
        let orientation: ScreenOrientation
        do {
            let orientedTextOnScreen = try await orient(
                textOnScreen.screenshot, recognizedLines: textOnScreen.lines, languages: TextRecognitionLanguages.standard)
            textOnScreen = orientedTextOnScreen.textOnScreen
            orientation = orientedTextOnScreen.orientation
        } catch let turning as InterfaceTurning {
            throw DeviceUseError(
                .locationOutOfBounds,
                "the interface was turning when the screen was read for the paste prompt (\(turning.detail)), so where its Allow button is cannot be told. Tap Allow yourself.")
        }
        let allowLines = textOnScreen.lines.matchingExactly(anyOf: Self.pastePromptAllowLabels)
        let labelList = Self.pastePromptAllowLabels.joined(separator: ", ")
        guard let allowLine = allowLines.first else {
            throw DeviceUseError(
                .textNotFound,
                "the paste prompt on the screen of \(device.name) has no line that reads an Allow label (\(labelList)). Tap Allow yourself.")
        }
        guard allowLines.count == 1 else {
            let lineList = allowLines.map(\.description).joined(separator: ", ")
            throw DeviceUseError(
                .multipleTextsMatched,
                "\(allowLines.count) lines on the screen of \(device.name) read an Allow label of the paste prompt: \(lineList). Tap Allow yourself.")
        }
        try await tap(at: allowLine.location(orientation: orientation))
        return PasteOutcome(promptAppeared: true, promptAllowed: true)
    }

    /// Whether a line of `textOnScreen` names the service of the paste prompt's title. When the pasted
    /// `text` names it too, it may be that text on the screen, so only an Allow button proves the prompt.
    private static func showsPastePrompt(_ textOnScreen: TextOnScreen, pasting text: String) -> Bool {
        guard !textOnScreen.lines.matching(pastePromptMarker).isEmpty else {
            return false
        }
        // Compared as the screen side is, without whitespace and regardless of case and width.
        let pastedTextWithoutWhitespace = String(text.filter { character in !character.isWhitespace })
        guard pastedTextWithoutWhitespace.range(of: pastePromptMarker, options: [.caseInsensitive, .widthInsensitive]) != nil else {
            return true
        }
        return !textOnScreen.lines.matchingExactly(anyOf: pastePromptAllowLabels).isEmpty
    }

    /// Presses one key while holding the modifiers, as for a keyboard shortcut.
    public func typeKey(_ key: KeyboardKey, modifierFlags: KeyModifierFlags = []) async throws {
        try await perform(KeystrokePlanner.keystroke(key.usage, modifiers: modifierFlags.usages))
        #log(.info, "Typed key usage 0x\(String(key.usage, radix: 16), privacy: .public) with modifiers \(modifierFlags.rawValue)")
    }

    // MARK: - Delivery

    private func perform(_ keyEvents: [TimedKeyEvent]) async throws {
        // A cancelled task sends nothing: once a key went down, the release below always follows.
        try Task.checkCancellation()
        var elapsed = Duration.zero
        var heldUsages: [UInt16] = []
        do {
            for event in keyEvents {
                if event.offset > elapsed {
                    try await clock.sleep(for: event.offset - elapsed)
                    elapsed = event.offset
                }
                try await transport.sendKey(usage: event.usage, isDown: event.isDown)
                if event.isDown {
                    heldUsages.append(event.usage)
                } else {
                    heldUsages.removeAll { $0 == event.usage }
                }
            }
        } catch {
            // Never leave a key held down: release whatever went down, last first.
            for usage in heldUsages.reversed() {
                try? await transport.sendKey(usage: usage, isDown: false)
            }
            await settle()
            throw error
        }
        await settle()
    }

    private func perform(_ touches: [TimedTouch]) async throws {
        // A cancelled task sends nothing: once a finger went down, the lift below always follows.
        try Task.checkCancellation()
        var elapsed = Duration.zero
        var lastSentTouch: TimedTouch?
        do {
            for touch in touches {
                if touch.offset > elapsed {
                    try await clock.sleep(for: touch.offset - elapsed)
                    elapsed = touch.offset
                }
                try await transport.sendTouch(touch.contacts, phase: touch.phase)
                lastSentTouch = touch
            }
        } catch {
            // Never leave a finger on the screen: a touch that started must end, even when the gesture failed.
            if let lastSentTouch, lastSentTouch.phase != .end {
                try? await transport.sendTouch(lastSentTouch.contacts, phase: .end)
            }
            await settle()
            throw error
        }
        await settle()
    }

    /// Makes sure the device has everything sent so far before the caller continues.
    private func settle() async {
        await transport.sendBarrier()
        try? await clock.sleep(for: configuration.settleDuration)
    }
}

/// What ``InputSession/paste(_:options:)`` does besides pasting.
public struct PasteOptions: OptionSet, Hashable, Sendable {
    public let rawValue: Int

    public init(rawValue: Int) {
        self.rawValue = rawValue
    }

    /// After pasting, recognize the system's “Allow Paste” prompt on the screen and tap Allow.
    public static let allowingPrompt = PasteOptions(rawValue: 1 << 0)

    /// Save the device pasteboard before pasting and write it back afterwards, unless a paste prompt is
    /// still waiting for Allow. Reads the screen for the prompt even without ``allowingPrompt``.
    public static let restoringPasteboard = PasteOptions(rawValue: 1 << 1)
}

/// What happened around a paste.
public struct PasteOutcome: Hashable, Sendable {
    /// The system asked whether the app may paste. Only looked for with ``PasteOptions/allowingPrompt`` or
    /// ``PasteOptions/restoringPasteboard``; `false` otherwise.
    public var promptAppeared: Bool
    /// The prompt appeared and the session tapped Allow.
    public var promptAllowed: Bool
    /// The device pasteboard holds what it held before the paste again. Only with
    /// ``PasteOptions/restoringPasteboard``, and not while the prompt waits for Allow.
    public var pasteboardRestored: Bool
    /// The device pasteboard was empty before the paste, so restoring it emptied it instead: it now holds
    /// one plain-text item with no characters, the closest to empty devicectl can leave it. Only `true`
    /// along with ``pasteboardRestored``.
    public var pasteboardWasEmpty: Bool

    package init(promptAppeared: Bool = false, promptAllowed: Bool = false, pasteboardRestored: Bool = false, pasteboardWasEmpty: Bool = false) {
        self.promptAppeared = promptAppeared
        self.promptAllowed = promptAllowed
        self.pasteboardRestored = pasteboardRestored
        self.pasteboardWasEmpty = pasteboardWasEmpty
    }
}
