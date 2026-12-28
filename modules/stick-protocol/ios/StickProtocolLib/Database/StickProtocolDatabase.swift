//
//  StickProtocolDatabase.swift
//  StickProtocol
//
//  Opens the Stick protocol key database encrypted at rest.
//
//  The database holds the user's keys, sessions and sender keys. Before 1.3.0 integrators opened it with a plain
//  `YapDatabase(path:)`; this type keeps a random key spec in the Keychain, encrypts an existing database in place
//  on first open, opens YapDatabase with the key spec, and excludes the database files from backups.
//
//  The first 32 bytes of the file, the SQLite header, stay in plaintext (`cipher_plaintext_header_size`). iOS
//  terminates a suspended app that holds a lock on a file in a shared container unless it recognises the file as
//  a SQLite database, which it does by that header; a SQLCipher file with an encrypted header is not recognised and
//  the app is killed with 0xdead10cc whenever it is suspended. See YapDatabaseCryptoUtils.h in the Signal fork.
//  With a plaintext header SQLCipher cannot keep its salt in the file, so the key spec stored in the Keychain is
//  the 32-byte key followed by the 16-byte salt.
//

import Darwin
import Foundation
import Security
import SQLCipher
import SimpleKeychain
import YapDatabase

public enum StickProtocolDatabaseError: Error, Equatable {
    /// The file is encrypted but no key is available, because the Keychain item is gone (keychain reset, device
    /// migration). Nothing can read the file any more; the integrator deletes it and the user logs in again, which
    /// restores the keys from the server backup. `openOrReset` does exactly that.
    case keyMissingForEncryptedDatabase
    /// The Keychain refused to read or write the key, or holds a key of the wrong shape. Configuration problem.
    case keychain(String)
    /// The in-place encryption of a plaintext database failed. The plaintext file is left untouched, so the next
    /// launch retries.
    case migrationFailed(String)
    /// SQLCipher refused to open the file with the stored key, or YapDatabase refused the file. The file is left
    /// as it is; this is never turned into a reset, because YapDatabase also fails when a second instance for the
    /// same file exists in this process.
    case openFailed
    /// The file could not be read or classified (locked by another process, I/O error, corrupt). Not a reset
    /// condition; retry later.
    case unreadable(String)
    /// A database file could not be deleted.
    case deleteFailed(String)
    /// No container exists for the given app group.
    case noContainer(String)
    /// `openExisting` found the file still in plain SQLite: the app's open encrypts it in place; a caller that must
    /// not do that work (an app extension) stops here and tries again later.
    case migrationPending
    /// `openExisting` found no database: creating one, and its key, is the app's to do.
    case databaseMissing
}

/// Where the database key spec lives. Production uses the Keychain; tests inject a store.
public protocol StickProtocolDatabaseKeyStore {
    func loadKeySpecHex() throws -> String?
    func saveKeySpecHex(_ hex: String) throws
}

/// The key spec as a Keychain item: `afterFirstUnlockThisDeviceOnly` so a background launch can open the database
/// but a backup or a device migration cannot carry the key along, not synchronisable, and in the app-group access
/// group so an extension of the same app can open the database too.
public final class KeychainDatabaseKeyStore: StickProtocolDatabaseKeyStore {
    static let itemKey = "stick-protocol-database-key-spec"
    private let keychain: SimpleKeychain

    public init(service: String, accessGroup: String?) {
        keychain = SimpleKeychain(service: service, accessGroup: accessGroup,
                                  accessibility: .afterFirstUnlockThisDeviceOnly, synchronizable: false)
    }

    public func loadKeySpecHex() throws -> String? {
        do {
            guard try keychain.hasItem(forKey: KeychainDatabaseKeyStore.itemKey) else { return nil }
            return try keychain.string(forKey: KeychainDatabaseKeyStore.itemKey)
        } catch {
            throw StickProtocolDatabaseError.keychain("\(error)")
        }
    }

    public func saveKeySpecHex(_ hex: String) throws {
        do {
            try keychain.set(hex, forKey: KeychainDatabaseKeyStore.itemKey)
        } catch {
            throw StickProtocolDatabaseError.keychain("\(error)")
        }
    }
}

@objc public final class StickProtocolDatabase: NSObject {
    public static let fileName = "database.sqlite"
    /// 32-byte key followed by the 16-byte salt, as SQLCipher's raw key spec wants them.
    static let keySpecLength = 48
    static let plaintextHeaderLength = 32
    static let sqliteHeader = Data("SQLite format 3\0".utf8)
    static let sidecarSuffixes = ["", "-wal", "-shm"]

    enum FileKind { case plaintext, encrypted }

    /// `<app group container>/database.sqlite`, the path integrators have always used.
    @objc public static func databaseURL(appGroup: String) -> URL? {
        guard let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup) else {
            return nil
        }
        return container.appendingPathComponent(fileName)
    }

    /// Opens (creating or migrating as needed) the database of the app group, keyed from the Keychain.
    ///
    /// `multiProcess` must be true in every process when an app extension opens the same database, so that
    /// YapDatabase invalidates its caches when the other process writes; Sticknet's extensions do not open it.
    @objc public static func open(appGroup: String, keychainService: String, multiProcess: Bool = false) throws -> YapDatabase {
        guard let url = databaseURL(appGroup: appGroup) else {
            throw StickProtocolDatabaseError.noContainer(appGroup)
        }
        let store = KeychainDatabaseKeyStore(service: keychainService, accessGroup: appGroup)
        return try open(at: url, keyStore: store, multiProcess: multiProcess)
    }

    /// Like `open`, but never creates or migrates the database or its key: a plaintext file is not encrypted in place
    /// (`migrationPending`), a missing database is not created (`databaseMissing`), and a stranded migration copy
    /// is not touched. The only file it may create is the lock file beside the database that serialises every open
    /// across the app and its extensions. For a process that must leave the real work to the app, such as an app
    /// extension; the app itself opens with `open` or `openOrReset`.
    @objc public static func openExisting(appGroup: String, keychainService: String, multiProcess: Bool = false) throws -> YapDatabase {
        guard let url = databaseURL(appGroup: appGroup) else {
            throw StickProtocolDatabaseError.noContainer(appGroup)
        }
        let store = KeychainDatabaseKeyStore(service: keychainService, accessGroup: appGroup)
        return try openExisting(at: url, keyStore: store, multiProcess: multiProcess)
    }

    /// Like `open`, but when the file is encrypted and its key is gone, deletes the file and starts a fresh one.
    /// Returns whether that happened, so the integrator can send the user to login (the keys come back from the
    /// server backup). Every other failure is thrown unchanged: a failed migration leaves the plaintext file intact
    /// for a retry, an unreadable or wrongly keyed file is left in place, and a configuration error should not
    /// destroy data.
    public static func openOrReset(appGroup: String, keychainService: String, multiProcess: Bool = false) throws -> (database: YapDatabase, didReset: Bool) {
        guard let url = databaseURL(appGroup: appGroup) else {
            throw StickProtocolDatabaseError.noContainer(appGroup)
        }
        let store = KeychainDatabaseKeyStore(service: keychainService, accessGroup: appGroup)
        return try withLock(for: url) {
            do {
                return (try openLocked(at: url, keyStore: store, multiProcess: multiProcess), false)
            } catch StickProtocolDatabaseError.keyMissingForEncryptedDatabase {
                _ = try deleteDatabaseLocked(at: url)
                return (try openLocked(at: url, keyStore: store, multiProcess: multiProcess), true)
            }
        }
    }

    /// Removes the database, its WAL and SHM files and any staged migration copy. Returns false when nothing was
    /// there. Throws when a file exists but cannot be removed.
    @discardableResult public static func deleteDatabase(appGroup: String) throws -> Bool {
        guard let url = databaseURL(appGroup: appGroup) else { return false }
        return try deleteDatabase(at: url)
    }

    // MARK: - Testable core

    public static func open(at url: URL, keyStore: StickProtocolDatabaseKeyStore, multiProcess: Bool = false) throws -> YapDatabase {
        return try withLock(for: url) { try openLocked(at: url, keyStore: keyStore, multiProcess: multiProcess) }
    }

    public static func openExisting(at url: URL, keyStore: StickProtocolDatabaseKeyStore, multiProcess: Bool = false) throws -> YapDatabase {
        return try withLock(for: url) { try openLocked(at: url, keyStore: keyStore, multiProcess: multiProcess, migrate: false) }
    }

    @discardableResult static func deleteDatabase(at url: URL) throws -> Bool {
        return try withLock(for: url) { try deleteDatabaseLocked(at: url) }
    }

    private static func openLocked(at url: URL, keyStore: StickProtocolDatabaseKeyStore, multiProcess: Bool, migrate: Bool = true) throws -> YapDatabase {
        if migrate { try recoverStrandedMigration(at: url) }
        let kind: FileKind? = FileManager.default.fileExists(atPath: url.path) ? try classify(at: url) : nil
        if !migrate {
            if kind == nil { throw StickProtocolDatabaseError.databaseMissing }
            if kind == .plaintext { throw StickProtocolDatabaseError.migrationPending }
        }
        let keySpecHex: String
        if let stored = try keyStore.loadKeySpecHex() {
            guard isValidKeySpecHex(stored) else {
                throw StickProtocolDatabaseError.keychain("stored database key spec is malformed")
            }
            keySpecHex = stored
        } else {
            if kind == .encrypted {
                throw StickProtocolDatabaseError.keyMissingForEncryptedDatabase
            }
            keySpecHex = generateKeySpecHex()
            try keyStore.saveKeySpecHex(keySpecHex)
        }
        if kind == .plaintext {
            try encryptInPlace(at: url, keySpecHex: keySpecHex)
        }
        let options = YapDatabaseOptions()
        options.cipherKeySpecBlock = { data(fromHex: keySpecHex) }
        options.cipherUnencryptedHeaderLength = UInt(plaintextHeaderLength)
        // The default, rename-and-recreate, would answer a wrong key with an empty database and the user's keys
        // moved aside under another name.
        options.corruptAction = .fail
        options.enableMultiProcessSupport = multiProcess
        guard let database = YapDatabase(path: url.path, options: options) else {
            throw StickProtocolDatabaseError.openFailed
        }
        excludeFromBackup(at: url)
        return database
    }

    private static func deleteDatabaseLocked(at url: URL) throws -> Bool {
        var removed = false
        for path in allFiles(for: url) where FileManager.default.fileExists(atPath: path) {
            do {
                try FileManager.default.removeItem(atPath: path)
            } catch {
                throw StickProtocolDatabaseError.deleteFailed("\(path.suffix(40)): \(error)")
            }
            removed = true
        }
        return removed
    }

    /// The database, its sidecars, and the staged migration copy with its sidecars.
    static func allFiles(for url: URL) -> [String] {
        let temp = migrationTempURL(for: url)
        return sidecarSuffixes.map { url.path + $0 } + sidecarSuffixes.map { temp.path + $0 }
    }

    /// Serialises open, migration, recovery and deletion across processes with a lock file next to the database,
    /// so an app and its extension cannot both see a missing key and save different ones, or one delete the
    /// other's staged copy. The lock is held only for the duration of the call.
    static func withLock<T>(for url: URL, _ body: () throws -> T) throws -> T {
        let lockPath = url.path + ".lock"
        let fd = Darwin.open(lockPath, O_CREAT | O_RDWR, 0o600)
        guard fd >= 0 else { throw StickProtocolDatabaseError.unreadable("lock: \(String(cString: strerror(errno)))") }
        defer { Darwin.close(fd) }
        guard flock(fd, LOCK_EX) == 0 else { throw StickProtocolDatabaseError.unreadable("lock: \(String(cString: strerror(errno)))") }
        defer { flock(fd, LOCK_UN) }
        return try body()
    }

    // MARK: - Classification

    /// Decides whether an existing file is plain SQLite or SQLCipher by opening it without a key and reading the
    /// schema. A header check cannot do this once encrypted files keep a plaintext header.
    ///
    /// SQLite answers an encrypted file with "not a database" when the header is encrypted, and with "unsupported
    /// file format" or a corruption error when the header is plaintext and the first page is not: encrypted pages
    /// and a corrupt file are indistinguishable by inspection, so both count as `encrypted`. With a stored key,
    /// YapDatabase then either opens the file or refuses it (`corruptAction = .fail`), never replaces it. Without
    /// a key, a file in either state cannot be read by anyone. Everything else (a lock held by another process, an
    /// I/O error, a file that cannot be opened) is `unreadable`, which never leads to a reset.
    static func classify(at url: URL) throws -> FileKind {
        var handle: OpaquePointer?
        guard sqlite3_open_v2(url.path, &handle, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK, let db = handle else {
            let message = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "unknown"
            if let db = handle { sqlite3_close(db) }
            throw StickProtocolDatabaseError.unreadable("open: \(message)")
        }
        defer { sqlite3_close(db) }
        var errorMessage: UnsafeMutablePointer<CChar>?
        let status = sqlite3_exec(db, "SELECT count(*) FROM sqlite_master;", nil, nil, &errorMessage)
        let message = errorMessage.map { String(cString: $0) } ?? ""
        sqlite3_free(errorMessage)
        switch status {
        case SQLITE_OK: return .plaintext
        case SQLITE_NOTADB, SQLITE_CORRUPT: return .encrypted
        case SQLITE_ERROR where message.contains("unsupported file format"): return .encrypted
        default: throw StickProtocolDatabaseError.unreadable("probe: \(message)")
        }
    }

    static func migrationTempURL(for url: URL) -> URL {
        return URL(fileURLWithPath: url.path + ".encrypting")
    }

    /// The swap in `encryptInPlace` is atomic, but a crash between the export and the swap leaves a finished
    /// encrypted copy next to the plaintext file; a crash in any other window leaves a partial copy. A finished
    /// copy with no original left (should never happen with an atomic replace, kept for safety) is moved into
    /// place; anything else is deleted and the migration runs again from the plaintext file.
    static func recoverStrandedMigration(at url: URL) throws {
        let temp = migrationTempURL(for: url)
        guard FileManager.default.fileExists(atPath: temp.path) else { return }
        if !FileManager.default.fileExists(atPath: url.path), (try? classify(at: temp)) == .encrypted {
            do {
                try FileManager.default.moveItem(at: temp, to: url)
                return
            } catch {
                throw StickProtocolDatabaseError.migrationFailed("recover: \(error)")
            }
        }
        for path in sidecarSuffixes.map({ temp.path + $0 }) where FileManager.default.fileExists(atPath: path) {
            try? FileManager.default.removeItem(atPath: path)
        }
    }

    // MARK: - Key spec

    static func isValidKeySpecHex(_ hex: String) -> Bool {
        return hex.count == keySpecLength * 2 && hex.allSatisfy { $0.isHexDigit }
    }

    static func generateKeySpecHex() -> String {
        var bytes = [UInt8](repeating: 0, count: keySpecLength)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        precondition(status == errSecSuccess, "SecRandomCopyBytes failed: \(status)")
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    static func data(fromHex hex: String) -> Data {
        var data = Data(capacity: hex.count / 2)
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            data.append(UInt8(hex[index..<next], radix: 16)!)
            index = next
        }
        return data
    }

    /// SQLCipher takes `x'<64 hex key><32 hex salt>'` as the raw key spec: no PBKDF2 at open, and the salt that
    /// the plaintext header can no longer hold.
    static func rawKeySpec(_ keySpecHex: String) -> Data {
        return Data("x'\(keySpecHex)'".utf8)
    }

    // MARK: - Migration

    /// Encrypts a plaintext database in place with `sqlcipher_export`: checkpoint the source so its main file is
    /// complete, attach an empty encrypted database, copy everything into it, then swap the files. A failure
    /// before the swap leaves the original untouched.
    static func encryptInPlace(at url: URL, keySpecHex: String) throws {
        let temp = migrationTempURL(for: url)
        for path in sidecarSuffixes.map({ temp.path + $0 }) where FileManager.default.fileExists(atPath: path) {
            try? FileManager.default.removeItem(atPath: path)
        }
        var handle: OpaquePointer?
        // CREATE is needed for the ATTACH below: an attached database is created with the main connection's flags.
        guard sqlite3_open_v2(url.path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK,
              let db = handle else {
            let message = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "unknown"
            if let db = handle { sqlite3_close(db) }
            throw StickProtocolDatabaseError.migrationFailed("open: \(message)")
        }
        do {
            // Everything committed must be in the main file before its sidecars can go. A checkpoint that cannot
            // complete means another connection is active; stop and retry later.
            try checkpoint(db)
            // Path and key spec are bound, never spliced into SQL, and never appear in an error message.
            try attach(db, path: temp.path, keySpec: rawKeySpec(keySpecHex))
            try exec(db, "PRAGMA encrypted.cipher_plaintext_header_size = \(plaintextHeaderLength);", step: "header")
            try exec(db, "SELECT sqlcipher_export('encrypted');", step: "export")
            try exec(db, "DETACH DATABASE encrypted;", step: "detach")
        } catch {
            sqlite3_close(db)
            for path in sidecarSuffixes.map({ temp.path + $0 }) where FileManager.default.fileExists(atPath: path) {
                try? FileManager.default.removeItem(atPath: path)
            }
            throw error
        }
        sqlite3_close(db)
        guard FileManager.default.fileExists(atPath: temp.path), (try? classify(at: temp)) == .encrypted else {
            try? FileManager.default.removeItem(at: temp)
            throw StickProtocolDatabaseError.migrationFailed("export produced no encrypted file")
        }
        // Checkpointed and closed, so the plaintext main file is complete and its sidecars carry nothing.
        for suffix in sidecarSuffixes where !suffix.isEmpty {
            try? FileManager.default.removeItem(atPath: url.path + suffix)
        }
        do {
            _ = try FileManager.default.replaceItemAt(url, withItemAt: temp)
        } catch {
            try? FileManager.default.removeItem(at: temp)
            throw StickProtocolDatabaseError.migrationFailed("swap: \(error)")
        }
    }

    private static func checkpoint(_ db: OpaquePointer) throws {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, "PRAGMA wal_checkpoint(TRUNCATE);", -1, &statement, nil) == SQLITE_OK, let stmt = statement else {
            throw StickProtocolDatabaseError.migrationFailed("checkpoint: \(String(cString: sqlite3_errmsg(db)))")
        }
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_step(stmt) == SQLITE_ROW else {
            throw StickProtocolDatabaseError.migrationFailed("checkpoint: \(String(cString: sqlite3_errmsg(db)))")
        }
        // Column 0 is 1 when the checkpoint could not complete because another connection holds the database.
        guard sqlite3_column_int(stmt, 0) == 0 else {
            throw StickProtocolDatabaseError.migrationFailed("checkpoint: database in use")
        }
    }

    private static func attach(_ db: OpaquePointer, path: String, keySpec: Data) throws {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, "ATTACH DATABASE ? AS encrypted KEY ?;", -1, &statement, nil) == SQLITE_OK,
              let stmt = statement else {
            throw StickProtocolDatabaseError.migrationFailed("attach: \(String(cString: sqlite3_errmsg(db)))")
        }
        defer { sqlite3_finalize(stmt) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)   // SQLITE_TRANSIENT
        guard sqlite3_bind_text(stmt, 1, path, -1, transient) == SQLITE_OK,
              keySpec.withUnsafeBytes({ sqlite3_bind_blob(stmt, 2, $0.baseAddress, Int32(keySpec.count), transient) }) == SQLITE_OK else {
            throw StickProtocolDatabaseError.migrationFailed("attach: bind failed")
        }
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw StickProtocolDatabaseError.migrationFailed("attach: \(String(cString: sqlite3_errmsg(db)))")
        }
    }

    private static func exec(_ db: OpaquePointer, _ sql: String, step: String) throws {
        var errorMessage: UnsafeMutablePointer<CChar>?
        guard sqlite3_exec(db, sql, nil, nil, &errorMessage) == SQLITE_OK else {
            let message = errorMessage.map { String(cString: $0) } ?? "unknown"
            sqlite3_free(errorMessage)
            throw StickProtocolDatabaseError.migrationFailed("\(step): \(message)")
        }
    }

    // MARK: - Backup

    /// The database holds key material, so it must not travel in device backups; the files are restored from the
    /// server bundle on a new device anyway. Applied to the WAL and SHM files too, which exist once YapDatabase has
    /// opened the file.
    static func excludeFromBackup(at url: URL) {
        for suffix in sidecarSuffixes {
            var file = URL(fileURLWithPath: url.path + suffix)
            guard FileManager.default.fileExists(atPath: file.path) else { continue }
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? file.setResourceValues(values)
        }
    }

    static func isExcludedFromBackup(at url: URL) -> Bool {
        return (try? url.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup) ?? false
    }
}
