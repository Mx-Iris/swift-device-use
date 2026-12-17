/// An error from establishing an input session or delivering input to a device.
///
/// Match a kind of failure with the code:
///
/// ```swift
/// do {
///     try await session.typeText(text)
/// } catch DeviceUseError.Code.unsupportedCharacter {
///     try await session.paste(text)
/// }
/// ```
public struct DeviceUseError: Error, Sendable, CustomStringConvertible {
    /// The kind of failure. New kinds may be added; do not switch over them exhaustively.
    public struct Code: Hashable, Sendable, CustomStringConvertible {
        public let description: String

        private init(_ description: String) {
            self.description = description
        }

        /// No device matched the identifier.
        public static let deviceNotFound = Code("deviceNotFound")
        /// More than one device matched the identifier, or no identifier was given and several devices
        /// are connected.
        public static let multipleDevicesMatched = Code("multipleDevicesMatched")
        /// The device is paired but not connected right now.
        public static let deviceNotConnected = Code("deviceNotConnected")
        /// The device does not offer remote input: Developer Mode is off, the developer disk image is not
        /// mounted, or the device does not have the capability.
        public static let inputUnavailable = Code("inputUnavailable")
        /// A location lies outside the screen.
        public static let locationOutOfBounds = Code("locationOutOfBounds")
        /// The text contains a character that cannot be typed with a US keyboard layout.
        public static let unsupportedCharacter = Code("unsupportedCharacter")
        /// No app with the bundle identifier is installed, or a path is not an app bundle.
        public static let applicationNotFound = Code("applicationNotFound")
        /// `devicectl` failed or produced output that could not be read.
        public static let devicectlFailed = Code("devicectlFailed")
        /// The CoreDevice framework rejected a request.
        public static let coreDeviceFailed = Code("coreDeviceFailed")
        /// No recognized text on the screen reads the requested text, or it did not appear (or go away) in
        /// time.
        public static let textNotFound = Code("textNotFound")
        /// Several lines on the screen read the requested text.
        public static let multipleTextsMatched = Code("multipleTextsMatched")
        /// Vision could not recognize text on the screenshot.
        public static let textRecognitionFailed = Code("textRecognitionFailed")
        /// The screen kept changing until the timeout, so it never held still long enough.
        public static let screenNotStable = Code("screenNotStable")
        /// The command line's background process went away while it ran a command, so whether the input was
        /// sent is not known. Look at the screen before sending it again.
        public static let resultUnknown = Code("resultUnknown")

        /// Lets `catch DeviceUseError.Code.someCode` match a thrown `DeviceUseError`.
        public static func ~= (code: Code, error: any Error) -> Bool {
            (error as? DeviceUseError)?.code == code
        }
    }

    public let code: Code
    /// A human-readable explanation, including what to do about it where that is known.
    public let description: String

    package init(_ code: Code, _ description: String) {
        self.code = code
        self.description = description
    }
}
