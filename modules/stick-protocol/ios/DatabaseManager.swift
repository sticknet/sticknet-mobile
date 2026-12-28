import Foundation
import StickProtocolLib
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
        } catch StickProtocolDatabaseError.migrationFailed(let detail) {
            // The in-place encryption of a file that is still plain SQLite failed and left it untouched; the next
            // launch retries. Until then the plaintext file opens as it always did. Only this case falls back: the
            // library has classified the file as plaintext, so the plain open cannot touch an encrypted store.
            NSLog("StickProtocol database: in-place encryption failed (%@); using the plaintext file until the next launch", detail)
            guard let url = StickProtocolDatabase.databaseURL(appGroup: appGroup), let database = YapDatabase(path: url.path) else {
                fatalError("Stick protocol database could not be opened after a failed migration")
            }
            _database = database
            return database
        } catch {
            // A wrongly keyed, unreadable or locked encrypted file, or a Keychain refusal: nothing here may open the
            // file without its key or replace it. The app stops rather than lose or expose the keys; the file is
            // left for the next launch, and a login restores the keys from the server if it stays unreadable.
            fatalError("Stick protocol database could not be opened: \(error)")
        }
    }

    private override init() {
        super.init()
    }

    @objc public func setDatabase(_ db: YapDatabase) {
        _database = db
    }
}
