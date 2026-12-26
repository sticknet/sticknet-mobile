import Foundation
import YapDatabase

/// The Stick protocol key database, shared by the module and the notification service extension through the app
/// group. Opened through `StickProtocolDatabase`, which encrypts the file at rest with a key kept in the Keychain and
/// encrypts a plaintext file from a version before 1.3.0 in place on the first open. `multiProcess` is on because
/// the notification service extension opens the same file.
@objc public class DatabaseManager: NSObject {
    @objc public static let shared = DatabaseManager()

    /// The Keychain service of the database key; the extension uses the same one for the same bundle id.
    @objc public static func keychainService(forBundleId bundleId: String) -> String {
        return bundleId + ".database"
    }

    private var _database: YapDatabase?

    /// True when the open found an encrypted file whose key was gone (a device migration or a Keychain reset) and
    /// started a fresh one. The app sees a logged-out device (`checkRegistration` is false) and sends the user to
    /// login, which restores the keys from the server backup.
    @objc public private(set) var didReset = false

    @objc public var database: YapDatabase {
        if let database = _database { return database }
        let bundleId = Bundle.main.bundleIdentifier!
        let appGroup = "group." + bundleId
        do {
            let opened = try StickProtocolDatabase.openOrReset(appGroup: appGroup, keychainService: DatabaseManager.keychainService(forBundleId: bundleId), multiProcess: true)
            didReset = opened.didReset
            _database = opened.database
            return opened.database
        } catch {
            // A failed in-place encryption leaves the plaintext file for the next launch to retry; until then the
            // file still opens as it always did. Any other failure is a configuration problem and has no fallback.
            NSLog("StickProtocol database: open failed (%@); falling back to the plain file", String(describing: error))
            guard let url = StickProtocolDatabase.databaseURL(appGroup: appGroup), let database = YapDatabase(path: url.path) else {
                fatalError("Stick protocol database could not be opened: \(error)")
            }
            _database = database
            return database
        }
    }

    private override init() {
        super.init()
    }

    @objc public func setDatabase(_ db: YapDatabase) {
        _database = db
    }
}
