import AppKit
import Foundation

/// A pasteboard on the Mac, under a name of its own, that holds the device's pasteboard while device-use
/// pastes over it.
///
/// `devicectl device pasteboard transfer from` writes the device pasteboard, every item with every type, to
/// a named Mac pasteboard, and `transfer to` writes it back. A name of its own keeps the Mac's general
/// pasteboard untouched; ``release()`` removes the pasteboard from the Mac's pasteboard server afterwards.
package struct SavedPasteboard: Sendable {
    /// The prefix of every saved pasteboard's name; a UUID follows it.
    package static let namePrefix = "com.mxiris.device-use.saved-pasteboard."

    /// The name devicectl's `--host-pasteboard` takes.
    package let name: String

    /// A pasteboard under a new name, `com.mxiris.device-use.saved-pasteboard.<UUID>`.
    package init() {
        name = Self.namePrefix + UUID().uuidString
    }

    /// Removes the pasteboard and what it holds from the Mac's pasteboard server. Releasing a pasteboard
    /// nothing was written to does no harm.
    package func release() {
        NSPasteboard(name: NSPasteboard.Name(name)).releaseGlobally()
    }
}
