import ArgumentParser
import DeviceUse
import Foundation

/// Where a screenshot is written, checked before the session starts.
///
/// `screenshot <path>` and `--screenshot <path>` share it, so both follow the same rules: the folder must
/// exist, an existing file is replaced, and the file is written atomically.
struct ScreenshotDestination: Equatable {
    var path: String

    private var url: URL {
        URL(filePath: path)
    }

    /// Takes a screenshot through `session`, writes it to ``path`` and reports what was saved.
    func capture(from session: InputSession) async throws -> ScreenshotRecord {
        try save(try await session.screenshot(), of: session.screen)
    }

    /// Writes `screenshot`, already taken of `screen`, to ``path`` and reports what was saved.
    func save(_ screenshot: Screenshot, of screen: ScreenGeometry) throws -> ScreenshotRecord {
        try screenshot.pngRepresentation.write(to: url, options: .atomic)
        return ScreenshotRecord(
            path: path,
            pixelWidth: screenshot.pixelWidth,
            pixelHeight: screenshot.pixelHeight,
            landscape: screenshot.isLandscape(on: screen))
    }
}

extension ScreenshotDestination {
    /// A destination at `path`; a usage error when its folder does not exist or the path names a folder (it
    /// is one, or it ends in a slash), so none of these turns up only after a step's input was sent.
    init(validating path: String) throws {
        let fileManager = FileManager.default
        guard !path.isEmpty else {
            throw ValidationError("The screenshot path is empty; give the path of the PNG file to write, such as /tmp/screen.png.")
        }
        guard !path.hasSuffix("/") else {
            throw ValidationError("\(path) ends in a slash, which names a folder; give the path of the PNG file to write, such as \(path)screen.png.")
        }
        let folder = URL(filePath: path).deletingLastPathComponent()
        var isFolder: ObjCBool = false
        guard fileManager.fileExists(atPath: folder.path(percentEncoded: false), isDirectory: &isFolder),
              isFolder.boolValue
        else {
            throw ValidationError("The folder for \(path) does not exist.")
        }
        var pathIsFolder: ObjCBool = false
        if fileManager.fileExists(atPath: path, isDirectory: &pathIsFolder), pathIsFolder.boolValue {
            throw ValidationError("\(path) is a folder; give the path of the PNG file to write, such as \(URL(filePath: path).appending(path: "screen.png").path(percentEncoded: false)).")
        }
        self.init(path: path)
    }
}

extension Screenshot {
    /// Whether the screenshot came out landscape on `screen`, a portrait screen.
    func isLandscape(on screen: ScreenGeometry) -> Bool {
        let screenIsPortrait = screen.pixelHeight > screen.pixelWidth
        return screenIsPortrait && pixelWidth > pixelHeight
    }

    /// Throws `.locationOutOfBounds` when `orientation`, the `--orientation` a command was given, disagrees
    /// with the screenshot's shape: a turned orientation whose shape is not the screenshot's, such as
    /// landscape-left for a portrait screenshot, or portrait for a landscape screenshot unless
    /// `allowingPortraitForLandscape`. Locations on the screenshot converted with a disagreeing orientation
    /// would be wrong.
    func checkOrientation(_ orientation: ScreenOrientation, allowingPortraitForLandscape: Bool) throws {
        let screenshotIsLandscape = pixelWidth > pixelHeight
        guard orientation != .portrait else {
            if screenshotIsLandscape, !allowingPortraitForLandscape {
                throw DeviceUseError(
                    .locationOutOfBounds,
                    "The screenshot is landscape (\(pixelWidth) × \(pixelHeight) pixels); pass --orientation landscape-left or landscape-right.")
            }
            return
        }
        let orientationIsLandscape = orientation == .landscapeLeft || orientation == .landscapeRight
        guard orientationIsLandscape != screenshotIsLandscape else { return }
        let screenshotShape = screenshotIsLandscape ? "landscape" : "portrait"
        let orientationShape = orientationIsLandscape ? "landscape" : "portrait"
        throw DeviceUseError(
            .locationOutOfBounds,
            "The screenshot is \(screenshotShape) (\(pixelWidth) × \(pixelHeight) pixels), but --orientation \(orientation) is a \(orientationShape) orientation; pass the orientation the device is in.")
    }
}

/// What a saved screenshot reports, in results and JSON.
struct ScreenshotRecord: Encodable, Equatable {
    var path: String
    var pixelWidth: Int
    var pixelHeight: Int
    /// Whether the screenshot came out landscape on a portrait screen. Results report it on their own, so
    /// it is not part of the JSON object.
    var landscape: Bool

    private enum CodingKeys: String, CodingKey {
        case path
        case pixelWidth
        case pixelHeight
    }

    /// What was saved, such as "Saved the screenshot (828 × 1792 pixels) to /tmp/screen.png".
    var detail: String {
        "Saved the screenshot (\(pixelWidth) × \(pixelHeight) pixels) to \(path)"
    }

    /// The hint that follows the result when ``landscape`` is true, `nil` otherwise.
    var landscapeNote: String? {
        landscape ? Self.landscapeHint : nil
    }

    /// The sentence that follows the result when the screenshot is landscape: coordinates read off it are
    /// converted with the orientation the interface is in, so `--orientation` is needed only once the
    /// interface has turned away from the screenshot.
    static let landscapeHint =
        "The screenshot is landscape: coordinates read off it are converted to portrait on their own; pass --orientation landscape-left or landscape-right only when the interface has turned since."
}

extension ScreenshotRequest {
    /// Waits ``delay`` on `clock`, then saves the screenshot through `session`. Call it after the step's input
    /// was delivered; `actionDetail` describes that input, so a failure here can say it was delivered.
    func capture(
        afterInputDescribedAs actionDetail: String,
        from session: InputSession,
        clock: any Clock<Duration>
    ) async throws(ScreenshotAfterInputFailure) -> ScreenshotRecord {
        do {
            try await clock.sleep(for: delay)
            return try await destination.capture(from: session)
        } catch {
            throw ScreenshotAfterInputFailure(actionDetail: actionDetail, underlyingError: error)
        }
    }
}

/// A step whose input reached the device but whose screenshot after it failed. Results tell the caller the
/// input was delivered, so it is not sent again.
struct ScreenshotAfterInputFailure: Error {
    /// What the step did, such as "Tapped pixel (509.0, 818.0)".
    var actionDetail: String
    /// Why the screenshot failed; its code is the code the failure reports.
    var underlyingError: any Error
}
