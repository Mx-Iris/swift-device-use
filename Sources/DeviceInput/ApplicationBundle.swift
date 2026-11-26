import Foundation

/// Reads an app bundle on this Mac before it is installed on a device.
package enum ApplicationBundle {
    /// The bundle identifier in the `Info.plist` of the `.app` directory at `applicationURL`.
    ///
    /// Throws ``DeviceInputError/Code/applicationNotFound`` when the path is not a directory ending in `.app`
    /// with a bundle identifier in its `Info.plist`.
    package static func bundleIdentifier(ofApplicationAt applicationURL: URL) throws -> String {
        let path = applicationURL.path(percentEncoded: false)
        var isDirectory: ObjCBool = false
        guard applicationURL.pathExtension == "app",
              FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory),
              isDirectory.boolValue
        else {
            throw DeviceInputError(.applicationNotFound, "\(path) is not an app bundle: give the path of a .app folder built for the device.")
        }
        let informationPropertyListURL = applicationURL.appending(path: "Info.plist")
        guard let propertyListData = try? Data(contentsOf: informationPropertyListURL),
              let propertyList = try? PropertyListSerialization.propertyList(from: propertyListData, format: nil) as? [String: Any],
              let bundleIdentifier = propertyList["CFBundleIdentifier"] as? String,
              !bundleIdentifier.isEmpty
        else {
            throw DeviceInputError(.applicationNotFound, "\(path) has no bundle identifier in its Info.plist.")
        }
        return bundleIdentifier
    }
}
