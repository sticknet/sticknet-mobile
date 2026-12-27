//
//  StickProtocol.swift
//  STiiiCK
//
//  Created by Omar Basem on 10/01/2021.
//  Copyright © 2018-2026 Sticknet. All rights reserved.
//

import Foundation
import SimpleKeychain
import CommonCrypto
import CryptoSwift
import SignalArgon2

public class SP {

    let db: YapDatabase
    let service: String
    let accessGroup: String

    public init(service: String, accessGroup: String, db: YapDatabase) {
        self.db = db
        self.service = service
        self.accessGroup = accessGroup
    }

    // MARK: - Shared plumbing

    private var defaults: UserDefaults {
        return UserDefaults(suiteName: accessGroup) ?? .standard
    }

    /// Serialises every operation that advances or replaces one of this account's own sender-key chains:
    /// encryption, explicit ratcheting, session creation and re-establishment. Each call builds its own
    /// SignalContext, whose lock protects nothing across calls; re-establishment reads the chain, decides, then
    /// writes it, and an encryption between those steps would be undone by the write.
    private static let chainLock = NSLock()

    /// The one place the password Keychain item is described. It is synchronisable, so a user who restores a
    /// device keeps their password; it is readable only while the device is unlocked, since every reader runs in
    /// a foreground flow (login, key generation, Vault decryption).
    private func passwordKeychain(synchronizable: Bool = true) -> SimpleKeychain {
        return SimpleKeychain(service: service, accessGroup: accessGroup,
                              accessibility: .whenUnlocked, synchronizable: synchronizable)
    }

    private func passwordKey(_ userId: String) -> String {
        return userId + "-password"
    }

    // MARK: - Key backup format v2 (server/KEY_BACKUP.md)

    /// Key encryption keys, one per password, salt and Argon2id parameter set met in this process (a password
    /// change derives the new password's key for a fresh salt, and a write under the old password must not find
    /// it), derived once and kept in memory only: Argon2id at 64 MiB is paid once per unlock, not once per key. Cleared on
    /// `resetDatabase()`.
    private static var kekCache = [String: Data]()
    private static let kekLock = NSLock()
    /// The fresh backup target of a password change in progress, until it is committed or abandoned.
    private var pendingPasswordChange: (digest: String, target: BackupTarget)?
    private let passwordChangeLock = NSLock()

    /// The salt, parameter set and derived kek a set of rows is sealed under.
    private struct BackupTarget {
        let salt: Data
        let parameterSet: UInt8
        let kek: Data
    }

    private func kek(password: String, salt: Data, parameterSet: UInt8) throws -> Data {
        let key = KeyBackup.cacheKey(password: password, salt: salt, parameterSet: parameterSet)
        Self.kekLock.lock()
        let cached = Self.kekCache[key]
        Self.kekLock.unlock()
        if let cached = cached { return cached }
        let derived = try KeyBackup.deriveKek(password: password, salt: salt, parameterSet: parameterSet)
        Self.kekLock.lock()
        Self.kekCache[key] = derived
        Self.kekLock.unlock()
        return derived
    }

    /// Records a target as the account's backup, so later single-key writes (prekey refills, rotations) use it.
    private func remember(_ target: BackupTarget) {
        defaults.set(target.salt.base64EncodedString(), forKey: SPDefaultsKey.backupSalt)
        defaults.set(Int(target.parameterSet), forKey: SPDefaultsKey.backupParameterSet)
    }

    private var rememberedParameterSet: UInt8? {
        let set = defaults.integer(forKey: SPDefaultsKey.backupParameterSet)
        return set > 0 && set <= Int(UInt8.max) && KeyBackup.isKnownParameterSet(UInt8(set)) ? UInt8(set) : nil
    }

    /// A fresh salt, as a password change or a registration needs; the parameter set is the account's, or measured.
    private func freshBackupTarget(password: String) throws -> BackupTarget {
        let set = rememberedParameterSet ?? KeyBackup.chooseParameterSet()
        let salt = try PasswordCrypto.randomBytes(KeyBackup.saltLength)
        return BackupTarget(salt: salt, parameterSet: set, kek: try kek(password: password, salt: salt, parameterSet: set))
    }

    /// The account's current backup salt and set when known (from its v2 rows or a previous write), else a fresh one.
    private func accountBackupTarget(password: String) throws -> BackupTarget {
        guard let saltBase64 = defaults.string(forKey: SPDefaultsKey.backupSalt), let salt = Data(base64Encoded: saltBase64),
              salt.count == KeyBackup.saltLength, let set = rememberedParameterSet else {
            return try freshBackupTarget(password: password)
        }
        return BackupTarget(salt: salt, parameterSet: set, kek: try kek(password: password, salt: salt, parameterSet: set))
    }

    private func sealedEntry(_ target: BackupTarget, _ privateKey: Data, _ keyType: String, _ keyId: UInt32, userId: String) throws -> (cipher: String, salt: String) {
        let sealed = try KeyBackup.seal(kek: target.kek, parameterSet: target.parameterSet, plaintext: privateKey,
                                        aad: KeyBackup.keyAad(userId: userId, keyType: keyType, keyId: keyId))
        return (sealed.base64EncodedString(), target.salt.base64EncodedString())
    }

    /// Seals a private key in backup format v2 under the account's backup salt and set (a fresh one for an account
    /// that has none yet), bound to its slot. Returns the stored `cipher` and `salt`.
    private func sealPrivateKey(_ privateKey: Data, keyType: String, keyId: UInt32, password: String, userId: String) throws -> (cipher: String, salt: String) {
        let target = try accountBackupTarget(password: password)
        remember(target)
        return try sealedEntry(target, privateKey, keyType, keyId, userId: userId)
    }

    /// Opens a stored private key in whichever format its row is in: v1 through the per-key Argon2id derivation,
    /// v2 through the account kek for the row's salt and set, with the slot as associated data.
    private func openPrivateKey(cipher: String, salt: String, password: String, userId: String, keyType: String, keyId: UInt32) throws -> Data {
        switch KeyBackup.format(of: cipher) {
        case .v1:
            return try PasswordCrypto.decrypt(cipherBase64: cipher, saltBase64: salt, password: password)
        case .v2(let parameterSet):
            guard let saltData = Data(base64Encoded: salt), saltData.count == KeyBackup.saltLength,
                  let cipherData = Data(base64Encoded: cipher) else {
                throw SPError.malformedInput("\(keyType) \(keyId): salt or cipher is not base64")
            }
            let kek = try kek(password: password, salt: saltData, parameterSet: parameterSet)
            return try KeyBackup.open(kek: kek, cipher: cipherData, aad: KeyBackup.keyAad(userId: userId, keyType: keyType, keyId: keyId))
        case .unknown:
            throw SPError.malformedInput("\(keyType) \(keyId): cipher is in no known backup format")
        }
    }

    private var myUserId: String {
        return defaults.string(forKey: SPDefaultsKey.userId) ?? ""
    }

    /// Whether the last login returned a key in backup format v1, so `upgradeKeyCiphers` should run.
    public func needsBackupUpgrade() -> Bool {
        return defaults.bool(forKey: SPDefaultsKey.backupUpgradeNeeded)
    }

    /// Derives and caches the account's key encryption key from the stored password, so the first key operation of
    /// the session does not pay for it. False when the account has no v2 backup yet or no stored password.
    @discardableResult
    public func unlock() -> Bool {
        guard let password = storedPassword(), let saltBase64 = defaults.string(forKey: SPDefaultsKey.backupSalt),
              let salt = Data(base64Encoded: saltBase64), let set = rememberedParameterSet else { return false }
        return (try? kek(password: password, salt: salt, parameterSet: set)) != nil
    }

    /// Encrypts other data of the integrator (a Vault secret, a note) in backup format v2 under the account kek,
    /// bound to the account and a `purpose` the integrator chooses per kind of data. Readable with `decryptData`,
    /// which also reads data written with `pbEncrypt` (format v1).
    public func encryptData(_ plaintext: Data, purpose: String) throws -> (cipher: String, salt: String) {
        guard let password = storedPassword() else { throw SPError.storage("no stored password") }
        let target = try accountBackupTarget(password: password)
        remember(target)
        let sealed = try KeyBackup.seal(kek: target.kek, parameterSet: target.parameterSet, plaintext: plaintext,
                                        aad: KeyBackup.dataAad(userId: myUserId, purpose: purpose))
        return (sealed.base64EncodedString(), target.salt.base64EncodedString())
    }

    /// Decrypts data written by `encryptData` (v2) or `pbEncrypt` (v1), deciding by the cipher.
    public func decryptData(cipher: String, salt: String, purpose: String) throws -> Data {
        guard let password = storedPassword() else { throw SPError.storage("no stored password") }
        return try openData(cipher: cipher, salt: salt, purpose: purpose, password: password)
    }

    private func openData(cipher: String, salt: String, purpose: String, password: String) throws -> Data {
        if let raw = Data(base64Encoded: cipher), raw.count >= 2 + KeyBackup.nonceLength + KeyBackup.tagLength,
           raw[raw.startIndex] == KeyBackup.version2, KeyBackup.isKnownParameterSet(raw[raw.startIndex + 1]),
           let saltData = Data(base64Encoded: salt), saltData.count == KeyBackup.saltLength {
            // Looks like v2. A v1 cipher starts with these two bytes once in 32768 times and then fails the tag,
            // so a failed open falls through to the v1 path; a v2 cipher that fails the tag fails there too.
            do {
                let kek = try kek(password: password, salt: saltData, parameterSet: raw[raw.startIndex + 1])
                return try KeyBackup.open(kek: kek, cipher: raw, aad: KeyBackup.dataAad(userId: myUserId, purpose: purpose))
            } catch SPError.cryptoFailure(let why) where raw.count % 16 == 0 {
                spLog("decryptData: not v2 (\(why)), trying v1")
            }
        }
        return try PasswordCrypto.decrypt(cipherBase64: cipher, saltBase64: salt, password: password)
    }

    /// Stores the password. An existing item is updated in place, value and accessibility class together, so there
    /// is never a moment without a stored password; an item is added only when none exists. Returns false when the
    /// Keychain refused the write, which the initialisation methods report as their own failure.
    @discardableResult
    private func storePassword(_ password: String, for userId: String) -> Bool {
        let key = passwordKey(userId)
        let status = PasswordItem.update(service: service, accessGroup: accessGroup, account: key,
                                         data: Data(password.utf8), accessibility: PasswordItem.accessibility)
        if status == errSecSuccess { return true }
        if status != errSecItemNotFound {
            spLog("password item not updated: \(status)")
            return false
        }
        do {
            try passwordKeychain().set(password, forKey: key)
            return true
        } catch {
            spLog("password item not added: \(error)")
            return false
        }
    }

    private func encryptionManager() throws -> EncryptionManager {
        return try EncryptionManager(accessGroup: accessGroup, databaseConnection: db.newConnection())
    }

    /// The password of the logged-in user, from the Keychain.
    private func storedPassword() -> String? {
        guard let myId = defaults.string(forKey: SPDefaultsKey.userId) else { return nil }
        return recoverPassword(userId: myId)
    }

    private func address(_ name: String) -> SignalAddress {
        return SignalAddress(name: name, deviceId: 0)
    }

    /****************************** START OF INITIALIZATION METHODS ******************************/

    /***
     * The StickProtocol initialization method. To be called for every user once at registration time.
     *
     * @param userId - String, unique userId
     * @param password - String, user's plaintext password
     * @param progressEvent - an optional callback function to provide progress
     *                      feedback to the user while the keys are being generated.
     * @return Dictionary - contains the following, or is empty when a key could not be generated:
     *                          * 1 Identity key
     *                          * 1 Signed prekey
     *                          * 10 prekeys
     *                          * localId
     *                          * oneTimeId
     *                          * initial password hash
     *                          * password salt
     */
    public func initialize(userId: String, password: String, progressEvent: (([String: Any]) -> Void)?) -> [String: Any] {
        guard storePassword(password, for: userId) else {
            spLog("initialize: password not stored; without it no later key can be encrypted")
            return [:]
        }
        do {
            let passwordSalt = try PasswordCrypto.randomBytes(PasswordCrypto.saltLength)
            let passwordHash = try PasswordCrypto.passwordHash(password: password, salt: passwordSalt)

            defaults.set(userId, forKey: SPDefaultsKey.userId)
            let backup = try freshBackupTarget(password: password)
            remember(backup)
            let manager = try encryptionManager()
            guard let keyHelper = manager.keyHelper() else { throw SPError.storage("no key helper") }

            let localId = keyHelper.generateRegistrationId()
            defaults.set(localId, forKey: SPDefaultsKey.localId)

            let identityKey = manager.storage.generateIdentityKeyPair().identityKeyPair
            guard let signedPreKey = keyHelper.generateSignedPreKey(withIdentity: identityKey, signedPreKeyId: 0),
                  let signedPreKeyPair = signedPreKey.keyPair,
                  let signedPreKeyData = signedPreKey.serializedData() else {
                throw SPError.cryptoFailure("signed prekey generation failed")
            }
            let currentTime = Date().timestamp
            defaults.set(signedPreKey.preKeyId, forKey: SPDefaultsKey.activeSignedPreKeyId)
            defaults.set(currentTime, forKey: SPDefaultsKey.activeSignedPreKeyTimestamp)
            guard manager.storage.storeSignedPreKey(signedPreKeyData, signedPreKeyId: signedPreKey.preKeyId) else {
                throw SPError.storage("signed prekey not stored")
            }
            guard let preKeys = manager.generatePreKeys(0, count: 10) else {
                throw SPError.cryptoFailure("prekey generation failed")
            }

            var preKeysArray = [[String: Any]]()
            for (index, preKey) in preKeys.enumerated() {
                guard let keyPair = preKey.keyPair else { throw SPError.cryptoFailure("prekey without key pair") }
                let encrypted = try sealedEntry(backup, keyPair.privateKey, "pk", preKey.preKeyId, userId: userId)
                preKeysArray.append(["id": preKey.preKeyId,
                                     "public": keyPair.publicKey.base64EncodedString(),
                                     "cipher": encrypted.cipher,
                                     "salt": encrypted.salt])
                progressEvent?(["progress": index + 1, "total": preKeys.count])
            }

            let signedEncrypted = try sealedEntry(backup, signedPreKeyPair.privateKey, "spk", signedPreKey.preKeyId, userId: userId)
            let signedMap: [String: Any] = ["id": signedPreKey.preKeyId,
                                            "public": signedPreKeyPair.publicKey.base64EncodedString(),
                                            "signature": signedPreKey.signature.base64EncodedString(),
                                            "cipher": signedEncrypted.cipher,
                                            "salt": signedEncrypted.salt,
                                            "timestamp": signedPreKey.unixTimestamp]

            let identityEncrypted = try sealedEntry(backup, identityKey.privateKey, "ik", UInt32(clamping: defaults.integer(forKey: SPDefaultsKey.activeIdentityKeyId)), userId: userId)
            let identityMap: [String: Any] = ["id": defaults.integer(forKey: SPDefaultsKey.activeIdentityKeyId),
                                              "public": identityKey.publicKey.base64EncodedString(),
                                              "cipher": identityEncrypted.cipher,
                                              "salt": identityEncrypted.salt,
                                              "timestamp": defaults.integer(forKey: SPDefaultsKey.activeIdentityKeyTimestamp)]

            return ["identityKey": identityMap,
                    "signedPreKey": signedMap,
                    "preKeys": preKeysArray,
                    "oneTimeId": UUID().uuidString.lowercased(),
                    "localId": localId,
                    "passwordHash": passwordHash,
                    "passwordSalt": passwordSalt.base64EncodedString()]
        } catch {
            spLog("initialize failed: \(error)")
            return [:]
        }
    }

    /***
     * The StickProtocol Re-Initialize method to decrypt the user's keys and re-establish the sticky
     * sessions. Needs to be called once, at login time.
     *
     * @param bundle - Dictionary that needs to contain the following:
     *               * An array of identity keys
     *               * An array of signed prekeys
     *               * An array of prekeys
     *               * An array of sender keys (EncryptionSenderKeys)
     *               * localId
     * @param password - String, user's plaintext password
     * @param userId - String, user's unique id
     * @param progressEvent - an optional callback function to provide progress
     *                        feedback to the user while the keys are being decrypted and the sessions
     *                        re-established.
     * @return whether every key in the bundle was decrypted and stored. False means the login failed: a refused
     *         bundle (wrong password, malformed, altered) leaves the device exactly as it was; a storage failure
     *         after the checks resets the device, so it never holds a partial account.
     *         A sticky session that cannot be re-established is logged and skipped, not reported here: it is
     *         re-fetched when it is next needed.
     */
    @discardableResult
    public func reInitialize(bundle: Dictionary<String, Any>, password: String, userId: String,
                             progressEvent: (([String: Any]) -> Void)?) -> Bool {
        guard let localId = spUInt32(bundle["localId"]),
              let identityKeyEntries = bundle["identityKeys"] as? [[String: Any]],
              let signedPreKeyEntries = bundle["signedPreKeys"] as? [[String: Any]],
              let preKeyEntries = bundle["preKeys"] as? [[String: Any]] else {
            spLog("reInitialize: bundle is missing localId or a key array")
            return false
        }
        let senderKeys = bundle["senderKeys"] as? [[String: Any]] ?? []
        let totalKeys = identityKeyEntries.count + signedPreKeyEntries.count + preKeyEntries.count + senderKeys.count
        var count = 0
        func report() {
            count += 1
            progressEvent?(["progress": count, "total": totalKeys])
        }

        // Phase 1: parse, decrypt and check every key before anything is written or published, so a malformed
        // bundle or a wrong password changes nothing on the device.
        let identityKeys: [RestoredKey]
        let signedPreKeys: [RestoredKey]
        let preKeys: [RestoredKey]
        do {
            identityKeys = try identityKeyEntries.map { try RestoredKey(entry: $0, keyType: "ik", password: password, userId: userId, open: openPrivateKey) }
            signedPreKeys = try signedPreKeyEntries.map { try RestoredKey(entry: $0, keyType: "spk", password: password, userId: userId, open: openPrivateKey) }
            preKeys = try preKeyEntries.map { try RestoredKey(entry: $0, keyType: "pk", password: password, userId: userId, open: openPrivateKey) }
            // The account has exactly one active identity key and one active signed prekey; without them a later
            // lookup would generate an identity the server has never seen.
            guard identityKeys.filter({ $0.active }).count == 1 else { throw SPError.malformedInput("bundle has \(identityKeys.filter { $0.active }.count) active identity keys") }
            guard signedPreKeys.filter({ $0.active }).count == 1 else { throw SPError.malformedInput("bundle has \(signedPreKeys.filter { $0.active }.count) active signed prekeys") }
            guard identityKeys.allSatisfy({ $0.id <= KeyLimits.maxIdentityKeyId }) else { throw SPError.malformedInput("identity key id out of range") }
            guard signedPreKeys.allSatisfy({ $0.signature != nil }) else { throw SPError.malformedInput("signed prekey without signature") }
        } catch {
            spLog("reInitialize: \(error)")
            return false
        }
        count = identityKeys.count + signedPreKeys.count + preKeys.count
        progressEvent?(["progress": count, "total": totalKeys])

        // Phase 2: publish the account and store the keys. A failure here is a storage failure, and the device is
        // reset: a half-written set of keys, or old rows beside a partial new set, is worse than no account, and
        // the caller treats false as a failed login either way.
        defaults.set(userId, forKey: SPDefaultsKey.userId)
        do {
            guard storePassword(password, for: userId) else { throw SPError.storage("password not stored") }
            let manager = try encryptionManager()
            guard let keyHelper = manager.keyHelper() else { throw SPError.storage("no key helper") }
            manager.storage.setLocalRegistrationId(localId: localId)

            for key in identityKeys {
                let identityKeyPair = try IdentityKeyPair(publicKey: key.publicKey, privateKey: key.privateKey)
                guard manager.storage.storeIdentityKey(identityKeyId: key.id, timestamp: key.timestamp, identityKeyPair: identityKeyPair) else {
                    throw SPError.storage("identity key \(key.id) not stored")
                }
                if key.active {
                    _ = manager.storage.setActiveIdentityKeyPair(keyPair: identityKeyPair)
                    defaults.set(key.id, forKey: SPDefaultsKey.activeIdentityKeyId)
                    defaults.set(key.timestamp, forKey: SPDefaultsKey.activeIdentityKeyTimestamp)
                }
            }
            for key in signedPreKeys {
                let keyPair = try KeyPair(publicKey: key.publicKey, privateKey: key.privateKey)
                guard let signature = key.signature,
                      let signedPreKey = keyHelper.createSignedPreKey(withKeyId: key.id, keyPair: keyPair, signature: signature, timestamp: UInt64(key.timestamp)),
                      let data = signedPreKey.serializedData() else {
                    throw SPError.cryptoFailure("signed prekey \(key.id) did not build")
                }
                guard manager.storage.storeSignedPreKey(data, signedPreKeyId: signedPreKey.preKeyId) else {
                    throw SPError.storage("signed prekey \(key.id) not stored")
                }
                if key.active {
                    defaults.set(signedPreKey.preKeyId, forKey: SPDefaultsKey.activeSignedPreKeyId)
                    defaults.set(key.timestamp, forKey: SPDefaultsKey.activeSignedPreKeyTimestamp)
                }
            }
            for key in preKeys {
                try store(preKey: key, manager: manager, keyHelper: keyHelper)
            }
            // The account's backup: the salt and set its v2 rows carry; a v1 row means the account should upgrade.
            let backup = KeyBundleReencryption.backupState(of: bundle)
            if let salt = backup.saltBase64 {
                defaults.set(salt, forKey: SPDefaultsKey.backupSalt)
                defaults.set(Int(backup.parameterSet), forKey: SPDefaultsKey.backupParameterSet)
            }
            defaults.set(backup.anyV1, forKey: SPDefaultsKey.backupUpgradeNeeded)
        } catch {
            spLog("reInitialize failed, device reset: \(error)")
            resetDatabase()
            return false
        }

        // Phase 3: the account's own sticky sessions. One that cannot be re-established is fetched again when it
        // is next needed, so it does not fail the login.
        for key in senderKeys {
            if !reinitMyStickySession(userId: userId, senderKey: key) {
                spLog("reInitialize: sticky session \(key["stickId"] ?? "?") not re-established; it is fetched again when needed")
            }
            report()
        }
        return true
    }

    /// One key of a server bundle, decrypted and checked: a 32-byte private scalar that belongs to the entry's
    /// 33-byte public key, a non-negative timestamp, and an id. The check against the public key is what turns a
    /// wrong password into a reported failure instead of a store full of unusable keys.
    private struct RestoredKey {
        let id: UInt32
        let publicKey: Data
        let privateKey: Data
        let timestamp: Int64
        let signature: Data?
        let active: Bool

        /// `open` recovers the private key in whatever backup format the row is in (v1 or v2).
        init(entry: [String: Any], keyType: String, password: String, userId: String,
             open: (String, String, String, String, String, UInt32) throws -> Data) throws {
            let kind = keyType
            guard let id = spUInt32(entry["id"]), let publicKey = spBase64(entry["public"]),
                  let cipher = entry["cipher"] as? String, let salt = entry["salt"] as? String else {
                throw SPError.malformedInput("\(kind) entry is missing a field")
            }
            guard publicKey.count == KeyLimits.publicKeyLength else {
                throw SPError.malformedInput("\(kind) \(id): public key has unexpected length")
            }
            let timestamp = spInt64(entry["timestamp"]) ?? 0
            guard timestamp >= 0 else { throw SPError.malformedInput("\(kind) \(id): negative timestamp") }
            let privateKey = try open(cipher, salt, password, userId, keyType, id)
            guard privateKey.count == KeyLimits.privateKeyLength else {
                throw SPError.cryptoFailure("\(kind) \(id): recovered key has unexpected length")
            }
            guard KeyPair.privateKey(privateKey, matchesPublicKey: publicKey) else {
                throw SPError.cryptoFailure("\(kind) \(id): recovered key does not belong to its public key")
            }
            self.id = id
            self.publicKey = publicKey
            self.privateKey = privateKey
            self.timestamp = timestamp
            self.signature = spBase64(entry["signature"])
            self.active = spBool(entry["active"]) ?? false
        }
    }

    private func store(preKey key: RestoredKey, manager: EncryptionManager, keyHelper: KeyHelper) throws {
        let keyPair = try KeyPair(publicKey: key.publicKey, privateKey: key.privateKey)
        guard let preKey = keyHelper.createPreKey(withKeyId: key.id, keyPair: keyPair), let data = preKey.serializedData() else {
            throw SPError.cryptoFailure("prekey \(key.id) did not build")
        }
        guard manager.storage.storePreKey(data, preKeyId: preKey.preKeyId) else {
            throw SPError.storage("prekey \(key.id) not stored")
        }
    }

    /***
     * This method is used to decrypt an array of prekeys. Can be useful to make the above reInitialize method finish faster
     * by decrypting only a limited number of prekeys in the reInitialize method at login, then decrypt
     * the rest of the prekeys in the background after login.
     *
     * @param preKeys - dictionary array
     * @return the number of prekeys stored; less than the count given when an entry was malformed or did not
     *         decrypt, or when no password is stored for the logged-in user.
     */
    @discardableResult
    public func decryptPreKeys(preKeys: [Dictionary<String, Any>]) -> Int {
        guard let password = storedPassword() else {
            spLog("decryptPreKeys: no stored password")
            return 0
        }
        guard let manager = try? encryptionManager(), let keyHelper = manager.keyHelper() else { return 0 }
        var stored = 0
        for entry in preKeys {
            do {
                try store(preKey: try RestoredKey(entry: entry, keyType: "pk", password: password, userId: myUserId, open: openPrivateKey), manager: manager, keyHelper: keyHelper)
                stored += 1
            } catch {
                spLog("decryptPreKeys: \(error)")
            }
        }
        return stored
    }

    /***
     * This method is used to create the initial password hash using Argon2, from a provided password
     * and salt, at login.
     *
     * @param password - String, plaintext password
     * @param salt - String, the salt that was used to create the initial password hash at registration time.
     *
     * @return initial password hash - String, empty when the salt is not base64
     */
    public func createPasswordHash(password: String, salt: String) -> String {
        guard let saltData = Data(base64Encoded: salt), !saltData.isEmpty else {
            spLog("createPasswordHash: salt is not base64")
            return ""
        }
        do {
            return try PasswordCrypto.passwordHash(password: password, salt: saltData)
        } catch {
            spLog("createPasswordHash: \(error)")
            return ""
        }
    }

    /***
     * This method is used to create a new password hash, for example when changing password.
     *
     * @param password - String, plaintext password
     *
     * @return Dictionary containing hash and salt, empty on failure
     */
    public func createNewPasswordHash(password: String) -> [String: String] {
        do {
            let salt = try PasswordCrypto.randomBytes(PasswordCrypto.saltLength)
            return ["salt": salt.base64EncodedString(), "hash": try PasswordCrypto.passwordHash(password: password, salt: salt)]
        } catch {
            spLog("createNewPasswordHash: \(error)")
            return [:]
        }
    }

    /****************************** END OF INITIALIZATION METHODS ******************************/

    /************** START OF PAIRWISE SESSION METHODS REQUIRED BY STICKY SESSIONS *****************/

    /***
     * This method is used to initialize a Signal pairwise session.
     *
     * @param bundle - Dictionary that should contain the following:
     *               * userId - String
     *               * localId - int
     *               * identityKey (public) - String
     *               * signedPreKey (public) - String
     *               * signedPreKeyId - int
     *               * signature - String
     *               * preKey (public) - String, optional
     *               * preKeyId - int, with preKey
     * @return whether the session was established
     */
    @discardableResult
    public func initPairwiseSession(bundle: Dictionary<String, Any>) -> Bool {
        guard let userId = bundle["userId"] as? String, let localId = spUInt32(bundle["localId"]),
              let signedPreKey = spBase64(bundle["signedPreKey"]), let signedPreKeyId = spUInt32(bundle["signedPreKeyId"]),
              let identityKey = spBase64(bundle["identityKey"]), let signature = spBase64(bundle["signature"]) else {
            spLog("initPairwiseSession: bundle is missing a field")
            return false
        }
        do {
            let manager = try encryptionManager()
            let sessionBuilder = SessionBuilder(address: address(userId), context: manager.signalContext)
            let preKeyBundle: PreKeyBundle
            if let preKey = spBase64(bundle["preKey"]) {
                guard let preKeyId = spInt(bundle["preKeyId"]), preKeyId >= 0, preKeyId <= Int(Int32.max) else {
                    spLog("initPairwiseSession: preKey without a usable preKeyId")
                    return false
                }
                preKeyBundle = try PreKeyBundle(registrationId: localId, deviceId: 0, preKeyId: Int32(preKeyId), preKeyPublic: preKey,
                                                signedPreKeyId: signedPreKeyId, signedPreKeyPublic: signedPreKey,
                                                signature: signature, identityKey: identityKey)
            } else {
                preKeyBundle = try PreKeyBundle(registrationId: localId, deviceId: 0, signedPreKeyId: signedPreKeyId,
                                                signedPreKeyPublic: signedPreKey, signature: signature, identityKey: identityKey)
            }
            try sessionBuilder.processPreKeyBundle(preKeyBundle)
            return true
        } catch {
            spLog("initPairwiseSession: \(error)")
            return false
        }
    }

    /***
     * This method is used to encrypt text in a pairwise session. Used to encrypt sender keys (sticky keys).
     *
     * @param userId - String
     * @param text - plaintext string to be encrypted
     */
    public func encryptTextPairwise(userId: String, text: String) -> String? {
        do {
            let manager = try encryptionManager()
            let sessionCipher = SessionCipher(address: address(userId), context: manager.signalContext)
            let cipher = try sessionCipher.encryptData(Data(text.utf8))
            return cipher.data.base64EncodedString()
        } catch {
            spLog("encryptTextPairwise: \(error)")
            return nil
        }
    }

    /***
    * This method is used to decrypt text in a pairwise session. Used to decrypt sender keys (sticky keys).
    *
    * @param senderId - String, the userId of the sender
    * @param isStickyKey - boolean, indicates whether the cipher text is a sticky key
    * @param cipher - String, ciphertext to be decrypted
    * @return plaintext - String
    */
    public func decryptTextPairwise(senderId: String, isStickyKey: Bool, cipher: String) -> String? {
        return decryptTextPairwise(senderId: senderId, isStickyKey: isStickyKey, cipher: cipher, identityKeyId: nil)
    }

    /// As above, with the protocol store bound to the identity key `identityKeyId` (nil: the active one): a prekey
    /// message encrypted to an older identity key of this account opens only with that key. Nil when the account
    /// does not hold that key.
    private func decryptTextPairwise(senderId: String, isStickyKey: Bool, cipher: String, identityKeyId: UInt32?) -> String? {
        guard let cipherData = Data(base64Encoded: cipher) else {
            spLog("decryptTextPairwise: cipher is not base64")
            return nil
        }
        do {
            let manager = try encryptionManager()
            if let identityKeyId = identityKeyId {
                guard manager.storage.loadIdentityKey(withId: identityKeyId) != nil else {
                    spLog("decryptTextPairwise: identity key \(identityKeyId) is not stored")
                    return nil
                }
                manager.storage.boundIdentityKeyId = identityKeyId
            }
            let sessionCipher = SessionCipher(address: address(senderId), context: manager.signalContext)
            // A 1.4.0 client may prefix the Signal message type (3 prekey message, 2 whisper message; a serialized
            // Signal message itself starts with the version byte 0x33, so the two cannot be confused). Without the
            // prefix the kind is inferred as before.
            var body = cipherData
            var type = isStickyKey ? SignalCiphertextType.preKeyMessage : SignalCiphertextType.unknown
            if let first = cipherData.first, first == 3 || first == 2 {
                type = first == 3 ? .preKeyMessage : .message
                body = cipherData.dropFirst()
            }
            let decryptedBytes = try sessionCipher.decryptCiphertext(SignalCiphertext(data: body, type: type))
            return String(decoding: decryptedBytes, as: UTF8.self)
        } catch {
            spLog("decryptTextPairwise: \(error)")
            return nil
        }
    }

    /*************** END OF PAIRWISE SESSION METHODS REQUIRED BY STICKY SESSIONS ********************/

    /****************************** START OF STICKY SESSION METHODS ******************************/

    /***
     * This method is used to create a sticky session and get the EncryptionSenderKey of a user for a party.
     *
     * @param userId
     * @param stickId - String, the stickId of the sticky session
     * @return Dictionary - contains the following:
     *                          * id - int, the sender key id
     *                          * key - encrypted sender key (chainKey || private signature key || public signature key)
     */
    public func createStickySession(userId: String, stickId: String) -> Dictionary<String, Any>? {
        do {
            let manager = try encryptionManager()
            let senderKeyName = SenderKeyName(groupId: stickId, address: address(userId))
            SP.chainLock.lock()
            defer { SP.chainLock.unlock() }
            let distributionMessage = try GroupSessionBuilder(context: manager.signalContext).createSession(with: senderKeyName)
            db.newConnection().readWrite { transaction in
                transaction.setObject(distributionMessage.serializedData().base64EncodedString(), forKey: stickId, inCollection: SPCollection.stickyKey)
            }
            guard let senderKeyData = manager.storage.loadSenderKey(for: senderKeyName) else {
                throw SPError.storage("sender key not stored")
            }
            let senderKey = try SenderKeyRecord(data: senderKeyData, context: manager.signalContext)
            let key = senderKey.getSKSChainKey().base64EncodedString()
                + senderKey.getSKSPrivateKey().base64EncodedString()
                + senderKey.getSKSPublicKey().base64EncodedString()
            guard let encryptedKey = encryptTextPairwise(userId: userId, text: key) else {
                throw SPError.cryptoFailure("sticky key not encrypted to self")
            }
            return ["id": senderKey.getSKSId(), "key": encryptedKey]
        } catch {
            spLog("createStickySession: \(error)")
            return nil
        }
    }

    /***
     * This method is used to get a user's sender key (DecryptionSenderKey) of a sticky session (or a standard group session)
     * in order to share it with other members of a party.
     *
     * @param senderId - userId (or oneTimeId)
     * @param targetId - target userId (or oneTimeId)
     * @param stickId - the id of the sticky session (or standard session)
     * @param isSticky - boolean, indicates whether the sender key is for a sticky session or a standard group session
     * @return encrypted sender key to the target - String
     */
    public func getSenderKey(senderId: String, targetId: String, stickId: String, isSticky: Bool) -> String? {
        var distributionMessage: String?
        if isSticky {
            db.newConnection().read { transaction in
                distributionMessage = transaction.object(forKey: stickId, inCollection: SPCollection.stickyKey) as? String
            }
        } else {
            do {
                let manager = try encryptionManager()
                let senderKeyName = SenderKeyName(groupId: stickId, address: address(senderId))
                distributionMessage = try GroupSessionBuilder(context: manager.signalContext)
                    .createSession(with: senderKeyName).serializedData().base64EncodedString()
            } catch {
                spLog("getSenderKey: \(error)")
                return nil
            }
        }
        guard let message = distributionMessage else {
            spLog("getSenderKey: no distribution message for \(stickId)")
            return nil
        }
        return encryptTextPairwise(userId: targetId, text: message)
    }

    /**
     * This method is used to create a sticky session from a sender key that was encrypted to the user.
     *
     * @param senderId        - userId of the sender
     * @param stickId         - id of the sticky session
     * @param cipherSenderKey - encrypted sender key
     * @param identityKeyId   - the identity key id of the target user that was used to encrypt the sender key
     */
    public func initStickySession(senderId: String, stickId: String, cipherSenderKey: String?, identityKeyId: Int) {
        guard let cipherSenderKey = cipherSenderKey else { return }
        guard let senderKey = decryptStickKey(senderId: senderId, cipher: cipherSenderKey, identityKeyId: identityKeyId) else { return }
        processDistributionMessage(senderKey, senderId: senderId, groupId: stickId, caller: "initStickySession")
    }

    private func processDistributionMessage(_ base64: String, senderId: String, groupId: String, caller: String) {
        guard let data = Data(base64Encoded: base64) else {
            spLog("\(caller): sender key is not base64")
            return
        }
        do {
            let manager = try encryptionManager()
            let senderKeyName = SenderKeyName(groupId: groupId, address: address(senderId))
            let message = try SenderKeyDistributionMessage(data: data, context: manager.signalContext)
            try GroupSessionBuilder(context: manager.signalContext).processSession(with: senderKeyName, senderKeyDistributionMessage: message)
        } catch {
            spLog("\(caller): \(error)")
        }
    }

    /***
     * This method is used to make an encryption in a sticky session.
     *
     * @param senderId - userId (or oneTimeId)
     * @param stickId - id of the sticky session
     * @param text - plaintext to be encrypted
     * @param isSticky - boolean indicating whether this encryption is for a sticky session
     * @return ciphertext
     */
    public func encryptText(userId: String, stickId: String, text: String, isSticky: Bool) -> String? {
        do {
            let manager = try encryptionManager()
            let senderKeyName = SenderKeyName(groupId: stickId, address: address(userId))
            let groupCipher = GroupCipher(senderKeyName: senderKeyName, context: manager.signalContext)
            SP.chainLock.lock()
            defer { SP.chainLock.unlock() }
            let cipher = try groupCipher.encryptData(Data(text.utf8), isSticky: isSticky)
            return cipher.data.base64EncodedString()
        } catch {
            spLog("encryptText: \(error)")
            return nil
        }
    }

    /***
     * This method is used to make a decryption in a sticky session
     *
     * @param senderId - id of the sender
     * @param stickId - id of the sticky session
     * @param cipher - ciphertext to be decrypted
     * @param isSticky - boolean indicating whether this decryption is for a sticky session
     */
    public func decryptText(senderId: String, stickId: String, cipher: String, isSticky: Bool) -> String? {
        guard cipher.count >= 4, let cipherData = Data(base64Encoded: cipher) else {
            return nil
        }
        do {
            let isSelf = defaults.string(forKey: SPDefaultsKey.userId) == senderId
            let manager = try encryptionManager()
            let senderKeyName = SenderKeyName(groupId: stickId, address: address(senderId))
            let groupCipher = GroupCipher(senderKeyName: senderKeyName, context: manager.signalContext)
            let cipherText = SignalCiphertext(data: cipherData, type: SignalCiphertextType.senderKeyMessage)
            let decryptedBytes = try groupCipher.decryptCiphertext(cipherText, isSticky: isSticky, isSelf: isSelf)
            return String(decoding: decryptedBytes, as: UTF8.self)
        } catch {
            spLog("decryptText: \(error)")
            return nil
        }
    }

    /***
     * This method is used to encrypt files in a sticky session
     *
     * @param senderId - userId
     * @param stickId - id of the sticky session
     * @param filePath - path of the file to be encrypted
     * @param isSticky - boolean indicating whether this encryption is for a sticky session
     * @return Dictionary - contains the following, or is empty on failure:
     *                          * uri: path of the encrypted file
     *                          * cipher: (fileKey||fileHash) encrypted
     */
    public func encryptFile(senderId: String, stickId: String, filePath: String, isSticky: Bool) -> [String: String] {
        guard let blob = encryptBlob(filePath: filePath) else { return [:] }
        return wrapEncryptedBlob(blob) { encryptText(userId: senderId, stickId: stickId, text: $0, isSticky: isSticky) }
    }

    public func encryptFile(senderId: String, stickId: String, fileData: Data, isSticky: Bool) -> [String: String] {
        guard let blob = encryptBlob(fileData: fileData) else { return [:] }
        return wrapEncryptedBlob(blob) { encryptText(userId: senderId, stickId: stickId, text: $0, isSticky: isSticky) }
    }

    private func wrapEncryptedBlob(_ blob: [String: String], encryptSecret: (String) -> String?) -> [String: String] {
        guard let uri = blob["uri"], let secret = blob["secret"], let cipher = encryptSecret(secret) else {
            spLog("encryptFile: secret not encrypted")
            return [:]
        }
        return ["uri": uri, "cipher": cipher]
    }

    /***
     * This method is used to decrypt files in a sticky session
     *
     * @param senderId - id of the sender
     * @param stickId - id of the sticky session
     * @param filePath - path of the encrypted file
     * @param cipher - (fileKey||fileHash) encrypted
     * @param size - unpadded size
     * @param outputPath - path to decrypt the file at
     * @param isSticky - boolean indicating whether this decryption is for a sticky session
     * @return absolute path of the decrypted file
     */
    public func decryptFile(senderId: String, stickId: String, filePath: String, cipher: String, size: NSInteger, outputPath: String, isSticky: Bool) -> String? {
        guard let secret = decryptText(senderId: senderId, stickId: stickId, cipher: cipher, isSticky: isSticky) else { return nil }
        return decryptBlob(filePath: filePath, secret: secret, size: size, outputPath: outputPath)
    }

    /***
     * This method is used to check if a sticky session exists.
     *
     * @param senderId - id of the sender
     * @param stickId - id of the sticky session
     * @return boolean
     */
    public func sessionExists(senderId: String, stickId: String) -> Bool {
        do {
            let manager = try encryptionManager()
            let senderKeyName = SenderKeyName(groupId: stickId, address: address(senderId))
            guard let senderKeyData = manager.storage.loadSenderKey(for: senderKeyName) else { return false }
            let senderKey = try SenderKeyRecord(data: senderKeyData, context: manager.signalContext)
            return !senderKey.isEmpty()
        } catch {
            spLog("sessionExists: \(error)")
            return false
        }
    }

    /***
     * This method is used to get the current chain step of a sticky session.
     *
     * @param userId
     * @param stickId - id of the sticky session
     * @return the chain step - int, nil when there is no such session
     */
    public func getChainStep(userId: String, stickId: String) -> UInt32? {
        do {
            let manager = try encryptionManager()
            let senderKeyName = SenderKeyName(groupId: stickId, address: address(userId))
            guard let senderKeyData = manager.storage.loadSenderKey(for: senderKeyName) else { return nil }
            let senderKey = try SenderKeyRecord(data: senderKeyData, context: manager.signalContext)
            guard !senderKey.isEmpty() else { return nil }
            return senderKey.getChainStep()
        } catch {
            spLog("getChainStep: \(error)")
            return nil
        }
    }

    /***
    * This method is used to ratchet the chain of a sticky session, in order to be matching across all devices.
    *
    * @param userId
    * @param stickId - id of the sticky sesison
    * @param steps - number of steps
    */
    public func ratchetChain(userId: String, stickId: String, steps: Int32) {
        guard let manager = try? encryptionManager() else { return }
        let senderKeyName = SenderKeyName(groupId: stickId, address: address(userId))
        SP.chainLock.lock()
        defer { SP.chainLock.unlock() }
        GroupCipher(senderKeyName: senderKeyName, context: manager.signalContext).ratchetChain(steps)
    }

    /**
    * This method is used to re-establish a user's own sticky session.
    *
    * @param userId
    * @param senderKey - Dictionary, contains the following:
    *                      * id - int, id of the key
    *                      * key - encrypted sender key (chainKey || signaturePrivateKey || signaturePublicKey)
    *                      * stickId - String, id of the sticky session
    *                      * identityKeyId - int, id of the identity key used to encrypt the sender key
    *                      * step - represents the age of the sticky session
    * @return whether the local session now matches the server's record. When this device already holds the chain
    *         at or beyond the server's step, the local state is kept and true is returned: resetting to the
    *         server's step would re-use message keys.
    */
    @discardableResult
    public func reinitMyStickySession(userId: String, senderKey: Dictionary<String, Any>) -> Bool {
        guard let stickId = senderKey["stickId"] as? String, let cipher = senderKey["key"] as? String,
              let identityKeyId = spInt(senderKey["identityKeyId"]), let keyId = spUInt32(senderKey["id"]),
              let serverStep = spUInt32(senderKey["step"]) else {
            spLog("reinitMyStickySession: sender key entry is missing a field")
            return false
        }
        do {
            let manager = try encryptionManager()
            let senderKeyName = SenderKeyName(groupId: stickId, address: address(userId))
            // Held from the read of the local chain to its replacement, so an encryption on another thread cannot
            // advance the chain between the decision and the write that would undo it.
            SP.chainLock.lock()
            defer { SP.chainLock.unlock() }

            // Decided before the decrypt below, which costs a pairwise decryption.
            if let localData = manager.storage.loadSenderKey(for: senderKeyName),
               let local = try? SenderKeyRecord(data: localData, context: manager.signalContext), !local.isEmpty(),
               ChainSync.keepLocal(localKeyId: local.getSKSId(), localIteration: local.getSKSIteration(),
                                   serverKeyId: keyId, serverStep: serverStep) {
                return true
            }

            guard let key = decryptStickKey(senderId: userId, cipher: cipher, identityKeyId: identityKeyId) else {
                return false
            }
            guard let material = StickyKeyMaterial.parse(key) else {
                throw SPError.malformedInput("sticky key material has unexpected shape")
            }
            let signatureKey = try KeyPair(publicKey: material.signaturePublicKey, privateKey: material.signaturePrivateKey)
            let record = try SenderKeyRecord(context: manager.signalContext)
            record.setSenderKeyStateWithKeyId(keyId, chainKey: material.chainKey, sigKeyPair: signatureKey)
            guard let serialized = record.serializedData(),
                  manager.storage.storeSenderKey(serialized, senderKeyName: senderKeyName) else {
                throw SPError.storage("sender key not stored")
            }

            // Store the initial distribution message, which getSenderKey hands to new members.
            let distributionMessage = try GroupSessionBuilder(context: manager.signalContext).createSession(with: senderKeyName)
            db.newConnection().readWrite { transaction in
                transaction.setObject(distributionMessage.serializedData().base64EncodedString(), forKey: stickId, inCollection: SPCollection.stickyKey)
            }

            GroupCipher(senderKeyName: senderKeyName, context: manager.signalContext).ratchetChain(Int32(clamping: serverStep))
            return true
        } catch {
            spLog("reinitMyStickySession: \(error)")
            return false
        }
    }

    /***
     * This method is used to decrypt a sticky key (sender key) that was encrypted to the identity key
     * `identityKeyId` of this account, which may be an older one. The protocol store used for the decryption is
     * bound to that key; nothing global changes, so rotations and other decryptions running at the same time are
     * unaffected. Before 1.4.0 the active identity key was swapped for the duration of the call, which let a
     * concurrent rotation sign with, or a concurrent decryption use, the wrong key.
     *
     * @param senderId - userId of the sender
     * @param cipher - the encrypted key
     * @param identityKeyId - the identity key id of the target user that was used to encrypt the sender key
     * @return the decrypted key, or nil when it does not decrypt or the identity key is not stored
     */
    public func decryptStickKey(senderId: String, cipher: String, identityKeyId: Int) -> String? {
        guard let keyId = UInt32(exactly: identityKeyId) else {
            spLog("decryptStickKey: identity key id out of range")
            return nil
        }
        return decryptTextPairwise(senderId: senderId, isStickyKey: true, cipher: cipher, identityKeyId: keyId)
    }

    /**
     * The identity public key of the other side of the pairwise session with `oneTimeId`, base64 of the serialized
     * key, or nil when there is no session. It names the key the session was built against, which a
     * standard-session sender key upload sends so the recipient can open the key with that identity key after a
     * rotation (server library 1.4.0, `identity_key_public`).
     */
    public func remoteIdentityKey(oneTimeId: String) -> String? {
        guard let manager = try? encryptionManager() else { return nil }
        return SessionCipher(address: address(oneTimeId), context: manager.signalContext).remoteIdentityKey()?.base64EncodedString()
    }

    /****************************** END OF STICKY SESSION METHODS ******************************/

    /****************************** START OF IDENTITY TRUST METHODS ******************************/

    private func verifier(_ manager: EncryptionManager) -> IdentityChain.Verify {
        return { signature, data, publicKey in SignalContext.verifySignature(signature, of: data, withPublicKey: publicKey) }
    }

    /**
     * Judges the identity key chain the server presents for `userId` (a bundle's `identityKeyChain`, or the answer
     * of `fetch-ik-chain`) against what this device trusts, and records the outcome: `pinned` (first contact: the
     * chain's start becomes the root, its end the key in use), `trusted` (the chain ends at the key in use, or
     * extends it through valid links from the root; the key in use moves to the chain's end), `changed` (the
     * chain does not reach the root: an identity change the user must judge, see `acceptIdentity`) or `invalid`
     * (the chain is malformed). The identity mode the server serves decides what the integrator does with
     * `changed` and `invalid`.
     */
    public func trustIdentity(userId: String, chain: [[String: Any]]) -> String {
        guard let manager = try? encryptionManager(), let entries = try? IdentityChain.parse(chain) else { return IdentityChain.Status.invalid.rawValue }
        let record = manager.storage.contactIdentityRecord(forAddressName: userId)
        let status = IdentityChain.evaluate(root: record?.root, lastSeen: record?.lastSeen, lastSeenId: record?.lastSeenId, pending: record?.pending, chain: entries, verify: verifier(manager))
        if let last = entries.last {
            switch status {
            case .pinned:
                manager.storage.storeContactIdentity(.init(root: entries[0].publicKey, lastSeen: last.publicKey, lastSeenId: last.id), forAddressName: userId)
            case .trusted:
                if var record = record, record.lastSeen != last.publicKey || record.pending != nil || record.lastSeenId == nil {
                    record.lastSeen = last.publicKey
                    record.lastSeenId = last.id
                    record.pending = nil
                    manager.storage.storeContactIdentity(record, forAddressName: userId)
                }
            case .changed, .invalid: break
            }
        }
        return status.rawValue
    }

    /**
     * The user accepted that `userId` has a new identity (a reinstall, or a change they verified out of band):
     * the chain's start becomes the new root and its end the key in use. False when the chain is malformed.
     */
    public func acceptIdentity(userId: String, chain: [[String: Any]]) -> Bool {
        guard let manager = try? encryptionManager(), let entries = try? IdentityChain.parse(chain), let last = entries.last,
              IdentityChain.verify(entries, verify: verifier(manager)) else { return false }
        manager.storage.storeContactIdentity(.init(root: entries[0].publicKey, lastSeen: last.publicKey, lastSeenId: last.id), forAddressName: userId)
        return true
    }

    /// Contacts whose messages arrived under an identity key other than the one in use, not yet judged against the
    /// chain: `[{userId, key}]` with the key base64. The handlers fetch each chain and call `trustIdentity`.
    public func pendingIdentityChanges() -> [[String: Any]] {
        guard let manager = try? encryptionManager() else { return [] }
        return manager.storage.pendingContactIdentities().compactMap { name, record in
            record.pending.map { ["userId": name, "key": $0.base64EncodedString()] }
        }
    }

    /// What this device trusts about `userId`: `{root, lastSeen, pending?, verified}` with keys base64, or nil.
    public func trustedIdentity(userId: String) -> [String: Any]? {
        guard let manager = try? encryptionManager(), let record = manager.storage.contactIdentityRecord(forAddressName: userId) else { return nil }
        var out: [String: Any] = ["root": record.root.base64EncodedString(), "lastSeen": record.lastSeen.base64EncodedString(), "verified": record.verified]
        if let pending = record.pending { out["pending"] = pending.base64EncodedString() }
        return out
    }

    /// Records that the user compared the safety number with `userId` (or withdrew that).
    public func setIdentityVerified(userId: String, verified: Bool) {
        guard let manager = try? encryptionManager(), var record = manager.storage.contactIdentityRecord(forAddressName: userId) else { return }
        record.verified = verified
        manager.storage.storeContactIdentity(record, forAddressName: userId)
    }

    /**
     * The safety number between this account and `userId`: this account's root identity key and the contact's
     * pinned root, each reduced to 30 digits and joined in lexical order. The own root is the start of `ownChain`,
     * the chain the server serves for this account, accepted only when the chain verifies and starts at a key this
     * device holds under that id, so the server cannot put another root in front of the account's keys. Nil when
     * the contact is not pinned or the own chain is not this device's.
     */
    public func safetyNumber(ownChain: [[String: Any]], userId: String) -> String? {
        return safetyNumber(ownChain: ownChain, userId: userId, theirRoot: nil)
    }

    /**
     * The safety number for a root other than the pinned one: `theirRoot` (base64), the start of the chain the
     * server serves for the contact now. Shown beside the pinned number when the contact's identity changed, so the
     * user can compare the new code with the contact before accepting it. Nil `theirRoot` means the pinned root.
     */
    public func safetyNumber(ownChain: [[String: Any]], userId: String, theirRoot: String?) -> String? {
        guard let manager = try? encryptionManager(), let own = try? IdentityChain.parse(ownChain), let first = own.first else { return nil }
        let root: Data
        if let theirRoot = theirRoot {
            guard let decoded = Data(base64Encoded: theirRoot), decoded.count == KeyLimits.publicKeyLength else { return nil }
            root = decoded
        } else {
            guard let record = manager.storage.contactIdentityRecord(forAddressName: userId) else { return nil }
            root = record.root
        }
        let held = manager.storage.loadIdentityKey(withId: first.id)?.publicKey
        guard let myRoot = IdentityChain.ownRoot(own, heldPublicKeyOfFirst: held, verify: verifier(manager)) else { return nil }
        return IdentityChain.safetyNumber(myRoot: myRoot, myUserId: myUserId, theirRoot: root, theirUserId: userId)
    }

    /****************************** END OF IDENTITY TRUST METHODS ******************************/

    /****************************** START OF USER KEYS METHODS ******************************/

    /**
     * Prepares an identity key rotation: a new identity key and a new signed prekey signed by it, both stored but
     * not yet active. The caller uploads the result to the server, which activates both in one transaction (server
     * library 1.4.0), and then calls `commitIdentityKeyRotation()` to activate them here. Nothing on the device
     * changes until then: a failed upload leaves the active keys as they were, the server never learns of the new
     * ones, and the next call discards them and prepares fresh ones. Before 1.4.0 the new key went active locally
     * first, so a failed upload left the device one key ahead of the server.
     *
     * @param identityKeyAge - lifetime of an identity key in millis
     * @return nil when the active key is young enough or no password is stored, else a Dictionary containing:
     *            * id - int, id of the identity key
     *            * public - String, public part of the key
     *            * cipher - String, private part encrypted
     *            * salt - String, salt used to encrypt the private part
     *            * timestamp - Long, unix timestamp
     *            * signedPreKey - Dictionary, the new signed prekey (id, public, signature, cipher, salt, timestamp)
     */
    public func refreshIdentityKey(identityKeyAge: UInt64) -> [String: Any]? {
        let activeTimestamp = Int64(defaults.integer(forKey: SPDefaultsKey.activeIdentityKeyTimestamp))
        guard activeTimestamp >= 0, Date().timestamp - activeTimestamp > Int64(clamping: identityKeyAge) else { return nil }
        guard let password = storedPassword() else {
            spLog("refreshIdentityKey: no stored password")
            return nil
        }
        do {
            let manager = try encryptionManager()
            guard let keyHelper = manager.keyHelper() else { throw SPError.storage("no key helper") }
            discardPendingRotation(manager: manager)

            let activeId = defaults.integer(forKey: SPDefaultsKey.activeIdentityKeyId)
            guard activeId >= 0, UInt32(clamping: activeId) <= KeyLimits.maxIdentityKeyId else { throw SPError.storage("identity key ids exhausted") }
            let identityKeyId = UInt32(activeId) + 1
            let timestamp = Date().timestamp
            // The key being replaced signs the new one (server/IDENTITY_CHAIN.md), so peers who pinned it accept
            // the rotation without a second verification.
            let previous = manager.storage.loadIdentityKey(withId: UInt32(activeId))
            guard let identityKey = keyHelper.generateIdentityKeyPair() else { throw SPError.cryptoFailure("identity key generation failed") }
            var chainFields: [String: Any] = [:]
            if let previous = previous {
                let message = IdentityChain.rotationMessage(keyId: identityKeyId, publicKey: identityKey.publicKey, timestamp: String(timestamp))
                guard let signature = manager.signalContext.sign(message, withPrivateKey: previous.privateKey) else {
                    throw SPError.cryptoFailure("rotation signature failed")
                }
                chainFields = ["prevKeyId": activeId, "signature": signature.base64EncodedString()]
            }
            guard manager.storage.storeIdentityKey(identityKeyId: identityKeyId, timestamp: timestamp, identityKeyPair: identityKey) else {
                throw SPError.storage("identity key \(identityKeyId) not stored")
            }
            let activeSpkId = defaults.integer(forKey: SPDefaultsKey.activeSignedPreKeyId)
            guard activeSpkId >= 0, activeSpkId < Int(UInt32.max) else { throw SPError.storage("active signed prekey id out of range") }
            guard let signedPreKey = keyHelper.generateSignedPreKey(withIdentity: identityKey, signedPreKeyId: UInt32(activeSpkId) + 1),
                  let spkPair = signedPreKey.keyPair, let spkData = signedPreKey.serializedData() else {
                throw SPError.cryptoFailure("signed prekey generation failed")
            }
            guard manager.storage.storeSignedPreKey(spkData, signedPreKeyId: signedPreKey.preKeyId) else {
                throw SPError.storage("signed prekey not stored")
            }
            defaults.set(Int(identityKeyId), forKey: SPDefaultsKey.pendingIdentityKeyId)
            defaults.set(Int(signedPreKey.preKeyId), forKey: SPDefaultsKey.pendingSignedPreKeyId)

            let encrypted = try sealPrivateKey(identityKey.privateKey, keyType: "ik", keyId: identityKeyId, password: password, userId: myUserId)
            let spkEncrypted = try sealPrivateKey(spkPair.privateKey, keyType: "spk", keyId: signedPreKey.preKeyId, password: password, userId: myUserId)
            let signedPreKeyMap: [String: Any] = ["id": signedPreKey.preKeyId,
                                                  "public": spkPair.publicKey.base64EncodedString(),
                                                  "signature": signedPreKey.signature.base64EncodedString(),
                                                  "cipher": spkEncrypted.cipher,
                                                  "salt": spkEncrypted.salt,
                                                  "timestamp": signedPreKey.unixTimestamp]
            var result: [String: Any] = ["id": identityKeyId,
                                         "public": identityKey.publicKey.base64EncodedString(),
                                         "cipher": encrypted.cipher,
                                         "salt": encrypted.salt,
                                         "timestamp": timestamp,
                                         "signedPreKey": signedPreKeyMap]
            chainFields.forEach { result[$0.key] = $0.value }
            return result
        } catch {
            spLog("refreshIdentityKey: \(error)")
            return nil
        }
    }

    /**
     * Activates the identity key and signed prekey the last `refreshIdentityKey` prepared, once the server accepted
     * them. False when no rotation is pending or its keys are gone.
     */
    @discardableResult
    public func commitIdentityKeyRotation() -> Bool {
        let identityKeyId = defaults.integer(forKey: SPDefaultsKey.pendingIdentityKeyId)
        let signedPreKeyId = defaults.integer(forKey: SPDefaultsKey.pendingSignedPreKeyId)
        guard identityKeyId > 0, signedPreKeyId > 0, let manager = try? encryptionManager(),
              let identityKey = manager.storage.loadIdentityKey(withId: UInt32(identityKeyId)),
              let signedPreKeyData = manager.storage.loadSignedPreKey(withId: UInt32(signedPreKeyId)),
              let signedPreKey = try? SignedPreKey(serializedData: signedPreKeyData) else {
            spLog("commitIdentityKeyRotation: no pending rotation, or its keys are gone")
            defaults.removeObject(forKey: SPDefaultsKey.pendingIdentityKeyId)
            defaults.removeObject(forKey: SPDefaultsKey.pendingSignedPreKeyId)
            return false
        }
        _ = manager.storage.setActiveIdentityKeyPair(keyPair: identityKey)
        defaults.set(identityKeyId, forKey: SPDefaultsKey.activeIdentityKeyId)
        defaults.set(Date().timestamp, forKey: SPDefaultsKey.activeIdentityKeyTimestamp)
        defaults.set(signedPreKeyId, forKey: SPDefaultsKey.activeSignedPreKeyId)
        defaults.set(UInt64(signedPreKey.unixTimestamp) ?? UInt64(Date().timestamp), forKey: SPDefaultsKey.activeSignedPreKeyTimestamp)
        defaults.removeObject(forKey: SPDefaultsKey.pendingIdentityKeyId)
        defaults.removeObject(forKey: SPDefaultsKey.pendingSignedPreKeyId)
        return true
    }

    /// Forgets the keys of a rotation the server never accepted, so the next attempt starts fresh. The records stay
    /// in the store under their ids; the ids are never reused, since the next rotation counts from the active ids.
    private func discardPendingRotation(manager: EncryptionManager) {
        defaults.removeObject(forKey: SPDefaultsKey.pendingIdentityKeyId)
        defaults.removeObject(forKey: SPDefaultsKey.pendingSignedPreKeyId)
    }

    /**
     * This method is used to refresh the signed prekey creating a new signed key and setting it as
     * active.
     *
     * @param signedPreKeyAge - lifetime of a signed prekey in millis
     * @return signed prekey as a Dictionary containing the following, or nil when the key is young enough or
     *         no password is stored:
     *            * id - int, id of the identity key
     *            * public - String, public part of the key
     *            * cipher - String, private part encrypted
     *            * salt - String, salt used to encrypt the private part
     *            * signature - String
     *            * timestamp - Long, unix timestamp
     */
    public func refreshSignedPreKey(signedPreKeyAge: Int) -> [String: Any]? {
        let activeTimestamp = Int64(defaults.integer(forKey: SPDefaultsKey.activeSignedPreKeyTimestamp))
        guard activeTimestamp >= 0, Date().timestamp - activeTimestamp > Int64(signedPreKeyAge) else { return nil }
        guard let password = storedPassword() else {
            spLog("refreshSignedPreKey: no stored password")
            return nil
        }
        do {
            let manager = try encryptionManager()
            guard let keyHelper = manager.keyHelper() else { throw SPError.storage("no key helper") }
            let activeId = defaults.integer(forKey: SPDefaultsKey.activeSignedPreKeyId)
            guard activeId >= 0, activeId < Int(UInt32.max) else { throw SPError.storage("active signed prekey id out of range") }
            let identityKey = manager.storage.getIdentityKeyPair()
            guard let signedPreKey = keyHelper.generateSignedPreKey(withIdentity: identityKey, signedPreKeyId: UInt32(activeId) + 1),
                  let keyPair = signedPreKey.keyPair, let data = signedPreKey.serializedData() else {
                throw SPError.cryptoFailure("signed prekey generation failed")
            }
            guard manager.storage.storeSignedPreKey(data, signedPreKeyId: signedPreKey.preKeyId) else {
                throw SPError.storage("signed prekey not stored")
            }
            defaults.set(signedPreKey.preKeyId, forKey: SPDefaultsKey.activeSignedPreKeyId)
            defaults.set(UInt64(signedPreKey.unixTimestamp) ?? UInt64(Date().timestamp), forKey: SPDefaultsKey.activeSignedPreKeyTimestamp)
            let encrypted = try sealPrivateKey(keyPair.privateKey, keyType: "spk", keyId: signedPreKey.preKeyId, password: password, userId: myUserId)
            return ["id": signedPreKey.preKeyId,
                    "public": keyPair.publicKey.base64EncodedString(),
                    "signature": signedPreKey.signature.base64EncodedString(),
                    "cipher": encrypted.cipher,
                    "salt": encrypted.salt,
                    "timestamp": signedPreKey.unixTimestamp]
        } catch {
            spLog("refreshSignedPreKey: \(error)")
            return nil
        }
    }

    /***
     * This method is used to generate prekeys to be uploaded to the server whenever the available prekeys
     * go below a certain threshold.
     *
     * @param nextPreKeyId - int, id of the next prekey
     * @param count - int, number of prekeys to generate
     * @return Array of prekeys, empty when no password is stored or generation failed
     */
    public func generatePreKeys(nextPreKeyId: UInt, count: UInt) -> [[String: Any]] {
        guard let password = storedPassword() else {
            spLog("generatePreKeys: no stored password")
            return []
        }
        do {
            let manager = try encryptionManager()
            guard let preKeys = manager.generatePreKeys(nextPreKeyId, count: count) else {
                throw SPError.cryptoFailure("prekey generation failed")
            }
            var preKeysArray = [[String: Any]]()
            for preKey in preKeys {
                guard let keyPair = preKey.keyPair else { throw SPError.cryptoFailure("prekey without key pair") }
                let encrypted = try sealPrivateKey(keyPair.privateKey, keyType: "pk", keyId: preKey.preKeyId, password: password, userId: myUserId)
                preKeysArray.append(["id": preKey.preKeyId,
                                     "public": keyPair.publicKey.base64EncodedString(),
                                     "cipher": encrypted.cipher,
                                     "salt": encrypted.salt])
            }
            return preKeysArray
        } catch {
            spLog("generatePreKeys: \(error)")
            return []
        }
    }

    /***
     * This method is used to reEncrypt the identity keys, signed prekeys and prekeys this device holds. Typically,
     * would be needed when changing the password. Prefer reEncryptKeys(bundle:currentPassword:newPassword:progressEvent:),
     * which covers keys created on the account's other devices as well.
     *
     * @param password - String, plaintext password
     * @param progressEvent - an optional callback function to provide progress
     *                        feedback to the user while the keys are being encrypted
     *
     * @return Dictionary containing an array of identity keys, an array of signed prekeys and an array of prekeys
     */
    public func reEncryptKeys(password: String, progressEvent: (([String: Any]) -> Void)?) -> [String: Any] {
        guard let manager = try? encryptionManager(), let target = try? freshBackupTarget(password: password) else { return [:] }
        let preKeys = manager.storage.loadPreKeys()
        let signedPreKeys = manager.storage.loadSignedPreKeys()
        let identityKeys = manager.storage.loadIdentityKeys()
        let totalKeys = preKeys.count + signedPreKeys.count + identityKeys.count
        var progress = 0
        let userId = myUserId
        func encrypt(_ id: UInt32, _ keyType: String, _ privateKey: Data) -> [String: Any]? {
            guard let encrypted = try? sealedEntry(target, privateKey, keyType, id, userId: userId) else { return nil }
            progress += 1
            progressEvent?(["progress": progress, "total": totalKeys])
            return ["id": id, "cipher": encrypted.cipher, "salt": encrypted.salt]
        }
        var map = [String: Any]()
        map["preKeys"] = preKeys.compactMap { key in key.keyPair.flatMap { encrypt(key.preKeyId, "pk", $0.privateKey) } }
        map["signedPreKeys"] = signedPreKeys.compactMap { key in key.keyPair.flatMap { encrypt(key.preKeyId, "spk", $0.privateKey) } }
        map["identityKeys"] = identityKeys.compactMap { id, pair in encrypt(id, "ik", pair.privateKey) }
        remember(target)
        return map
    }

    /**
     * Re-encrypts every private key in the server's key bundle under a new password.
     *
     * The bundle is what the server returns for the current password (`preKeys`, `signedPreKeys`, `identityKeys`,
     * each entry with `id`, `cipher`, `salt`). The result has the same three arrays with `id`, `cipher` and `salt`.
     *
     * @throws SPError when the bundle is not in that shape or a cipher does not decrypt; nothing partial is returned.
     */
    public func reEncryptKeys(bundle: [String: Any], currentPassword: String, newPassword: String,
                              progressEvent: (([String: Any]) -> Void)?) throws -> [String: Any] {
        // A password change writes backup format v2 under a fresh backup salt (server/KEY_BACKUP.md). The target
        // is not recorded as the account's until commitPasswordChange: the server has not accepted it.
        return try reseal(bundle: bundle, currentPassword: currentPassword, target: try passwordChangeTarget(newPassword), progress: progressEvent, remember: false)
    }

    /**
     * Re-seals a piece of the integrator's data (`encryptData`, or `pbEncrypt` before it) under the new password of
     * a password change in progress, with the same fresh backup salt the keys are re-sealed under by
     * `reEncryptKeys(bundle:currentPassword:newPassword:)`. Opens with `currentPassword`, the one the server just
     * verified, as the key re-encryption does, not with the password stored on the device.
     *
     * @throws SPError when the cipher does not open under `currentPassword`.
     */
    public func reEncryptData(cipher: String, salt: String, purpose: String, currentPassword: String, newPassword: String) throws -> (cipher: String, salt: String) {
        let plaintext = try openData(cipher: cipher, salt: salt, purpose: purpose, password: currentPassword)
        let target = try passwordChangeTarget(newPassword)
        let sealed = try KeyBackup.seal(kek: target.kek, parameterSet: target.parameterSet, plaintext: plaintext,
                                        aad: KeyBackup.dataAad(userId: myUserId, purpose: purpose))
        return (sealed.base64EncodedString(), target.salt.base64EncodedString())
    }

    /**
     * The server accepted the password change: the new password becomes the stored one and the fresh backup salt
     * the account's, so every later write and read uses them. To be called once, after `change-password`
     * succeeded; nothing the re-encryption produced is in force before. False when no change for that password is
     * in progress, or the Keychain refused the new password.
     */
    public func commitPasswordChange(newPassword: String) -> Bool {
        passwordChangeLock.lock(); defer { passwordChangeLock.unlock() }
        guard let pending = pendingPasswordChange, pending.digest == KeyBackup.cacheKey(password: newPassword, salt: Data(), parameterSet: 0),
              let userId = defaults.string(forKey: SPDefaultsKey.userId) else { return false }
        guard storePassword(newPassword, for: userId) else { return false }
        remember(pending.target)
        pendingPasswordChange = nil
        return true
    }

    /// The password change was refused or given up: the fresh target is dropped; the stored password stays.
    public func abandonPasswordChange() {
        passwordChangeLock.lock(); defer { passwordChangeLock.unlock() }
        pendingPasswordChange = nil
    }

    /// The fresh backup target of the password change in progress for `newPassword`: created on the first call and
    /// reused by every re-seal until commit or abandon, so the keys and the integrator's data end up under one salt
    /// and Argon2id runs once. A different new password starts over.
    private func passwordChangeTarget(_ newPassword: String) throws -> BackupTarget {
        passwordChangeLock.lock(); defer { passwordChangeLock.unlock() }
        let digest = KeyBackup.cacheKey(password: newPassword, salt: Data(), parameterSet: 0)
        if let pending = pendingPasswordChange, pending.digest == digest { return pending.target }
        let target = try freshBackupTarget(password: newPassword)
        pendingPasswordChange = (digest, target)
        return target
    }

    /**
     * Moves the account's key ciphers to backup format v2 under the current password, after a login that returned
     * v1 rows (`needsBackupUpgrade()`). `bundle` is the key bundle the login returned; the result has the three
     * arrays with `id`, `cipher` and `salt`, every cipher v2 under the account's one backup salt (the one its v2
     * rows already carry, or a fresh one), ready for the server's upgrade endpoint with the login password hash.
     *
     * @throws SPError when a row does not decrypt or does not belong to its public key; nothing partial is returned.
     */
    public func upgradeKeyCiphers(bundle: [String: Any], password: String, progressEvent: (([String: Any]) -> Void)?) throws -> [String: Any] {
        return try reseal(bundle: bundle, currentPassword: password, target: try accountBackupTarget(password: password), progress: progressEvent, remember: true)
    }

    /// To be called once the server accepted the upgrade; until then a failed upload is retried, not forgotten.
    public func backupUpgradeDone() {
        defaults.set(false, forKey: SPDefaultsKey.backupUpgradeNeeded)
    }

    private func reseal(bundle: [String: Any], currentPassword: String, target: BackupTarget, progress: (([String: Any]) -> Void)?, remember: Bool) throws -> [String: Any] {
        let userId = myUserId
        let result = try KeyBundleReencryption.reseal(
            bundle: bundle,
            open: { cipher, salt, keyType, id in
                try self.openPrivateKey(cipher: cipher, salt: salt, password: currentPassword, userId: userId, keyType: keyType, keyId: id)
            },
            seal: { privateKey, keyType, id in try self.sealedEntry(target, privateKey, keyType, id, userId: userId) },
            keyMatches: { KeyPair.privateKey($0, matchesPublicKey: $1) },
            progress: progress)
        if remember { self.remember(target) }
        return result
    }

    /****************************** END OF USER KEYS METHODS ******************************/

    /****************************** START OF ARGON2 METHODS ******************************/

    /***
     * This method is used to encrypt private keys using a hash of the password derived using Argon2.
     *
     * @param text - plaintext (key) to be encrypted as Data
     * @param pass - String, plaintext password
     * @return A Dictionary containing the salt used and the produced cipher; both nil on failure
     */
    public func pbEncrypt(text: Data, pass: String) -> Dictionary<String, String?> {
        do {
            let encrypted = try PasswordCrypto.encrypt(text, password: pass)
            return ["salt": encrypted.salt, "cipher": encrypted.cipher]
        } catch {
            spLog("pbEncrypt: \(error)")
            return ["salt": nil, "cipher": nil]
        }
    }

    /***
     * This method is used to decrypt the encrypted private keys using a hash of the password derived using Argon2.
     *
     * @param encryptedIvText, String - ciphertext
     * @param salt - String, the salt that was used
     * @param pass - String, plaintext password
     * @return plaintext as Data
     * @throws SPError.malformedInput when the ciphertext or salt is not in the stored shape, SPError.cryptoFailure
     *         when it does not decrypt. Before 1.3.0 either case terminated the app.
     */
    public func pbDecrypt(encryptedIvText: String, salt: String, pass: String) throws -> Data {
        return try PasswordCrypto.decrypt(cipherBase64: encryptedIvText, saltBase64: salt, password: pass)
    }

    /****************************** END OF ARGON2 METHODS ******************************/

    /****************************** START OF FILE ENCRYPTION METHODS ******************************/

    /**
     * This method is used to encrypt blob files.
     *
     * @param filePath - file to be encrypted
     * @return Dictionary - contains the following:
     *                          * uri: path of the encrypted file
     *                          * blob secret: (fileKey||fileHash)
     */
    public func encryptBlob(filePath: String) -> Dictionary<String, String>? {
        guard let fileData = FileManager.default.contents(atPath: filePath) else {
            spLog("encryptBlob: file not readable")
            return nil
        }
        return encryptBlob(fileData: fileData)
    }

    /**
    * Same as the above method, but takes a Data argument instead of String path
    */
    public func encryptBlob(fileData: Data) -> Dictionary<String, String>? {
        var nsEncryptionKey = NSData()
        var nsDigest = NSData()
        guard let encryptedData = FileCrypto.encryptFileData(fileData, shouldPad: true, outKey: &nsEncryptionKey, outDigest: &nsDigest),
              let directory = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else {
            spLog("encryptBlob: encryption failed")
            return nil
        }
        let encryptedFileURL = directory.appendingPathComponent(UUID().uuidString.lowercased())
        do {
            try encryptedData.write(to: encryptedFileURL)
        } catch {
            spLog("encryptBlob: \(error)")
            return nil
        }
        let secret = (nsEncryptionKey as Data).base64EncodedString() + (nsDigest as Data).base64EncodedString()
        return ["uri": encryptedFileURL.absoluteString, "secret": secret]
    }

    /***
     * This method is used to decrypt blob files
     *
     * @param filePath - path of the file to be decrypted
     * @param secret - (fileKey||fileHash)
     * @param size - unpadded size
     * @param outputPath - path to decrypt the file at
     * @return absolute path of the decrypted file, nil when the secret has the wrong shape, the file is unreadable
     *         or does not authenticate, or the size is negative
     */
    public func decryptBlob(filePath: String, secret: String, size: NSInteger, outputPath: String) -> String? {
        guard let parsed = FileSecret.parse(secret) else {
            spLog("decryptBlob: secret has unexpected shape")
            return nil
        }
        guard size >= 0, size <= Int(UInt32.max) else {
            spLog("decryptBlob: size out of range")
            return nil
        }
        guard let fileData = FileManager.default.contents(atPath: filePath) else {
            spLog("decryptBlob: file not readable")
            return nil
        }
        do {
            let decryptedData = try FileCrypto.decryptFile(fileData, withKey: parsed.key, digest: parsed.digest, unpaddedSize: UInt32(size))
            try decryptedData.write(to: URL(fileURLWithPath: outputPath))
            return "file://" + outputPath
        } catch {
            spLog("decryptBlob: \(error)")
            return nil
        }
    }

    /****************************** END OF FILE ENCRYPTION METHODS ******************************/

    /************************** START OF SIGNAL SESSION METHODS ***************************/

    /***
     * This method is used to encrypt files in a pairwise session
     *
     * @param  userId
     * @param filePath - path of the file to be encrypted
     * @return Dictionary - contains the following, or is empty on failure:
     *                          * uri: path of the encrypted file
     *                          * cipher: (fileKey||fileHash) encrypted
     */
    public func encryptFilePairwise(userId: String, filePath: String) -> [String: String] {
        guard let blob = encryptBlob(filePath: filePath) else { return [:] }
        return wrapEncryptedBlob(blob) { encryptTextPairwise(userId: userId, text: $0) }
    }

    /***
     * This method is used to decrypt files in a pairwise session
     *
     * @param senderId - id of the sender
     * @param filePath - path of the encrypted file
     * @param cipher - (fileKey||fileHash) encrypted
     * @param size - unpadded size
     * @param outputPath - path to decrypt the file at
     * @return absolute path of the decrypted file
     */
    public func decryptFilePairwise(senderId: String, filePath: String, cipher: String, size: NSInteger, outputPath: String) -> String? {
        guard let secret = decryptTextPairwise(senderId: senderId, isStickyKey: false, cipher: cipher) else { return nil }
        return decryptBlob(filePath: filePath, secret: secret, size: size, outputPath: outputPath)
    }

    /***
    * This method is used to check if a pairwise session exists.
    *
    * @param oneTimeId - String, a uuid
    * @return boolean, nil when the store could not be opened
    */
    public func pairwiseSessionExists(oneTimeId: String) -> Bool? {
        guard let manager = try? encryptionManager() else { return nil }
        return manager.storage.sessionRecordExists(for: address(oneTimeId))
    }

    /**
     * This method is used to create a standard group session from a sender key that was encrypted to the user.
     *
     * @param senderId        - userId of the sender
     * @param groupId         - id of the group
     * @param cipherSenderKey - encrypted sender key
     */
    public func initStandardGroupSession(senderId: String, groupId: String, cipherSenderKey: String?) {
        initStandardGroupSession(senderId: senderId, groupId: groupId, cipherSenderKey: cipherSenderKey, identityKeyId: nil)
    }

    /// As above, with the identity key the sender sealed the key to (server library 1.4.0 returns it as
    /// `identity_key_ids`), so a key sealed before a rotation of this account still opens. Nil: the active key.
    public func initStandardGroupSession(senderId: String, groupId: String, cipherSenderKey: String?, identityKeyId: Int?) {
        guard let cipherSenderKey = cipherSenderKey else { return }
        var keyId: UInt32? = nil
        if let identityKeyId = identityKeyId {
            guard let exact = UInt32(exactly: identityKeyId) else {
                spLog("initStandardGroupSession: identity key id out of range")
                return
            }
            keyId = exact
        }
        guard let senderKey = decryptTextPairwise(senderId: senderId, isStickyKey: false, cipher: cipherSenderKey, identityKeyId: keyId) else { return }
        processDistributionMessage(senderKey, senderId: senderId, groupId: groupId, caller: "initStandardGroupSession")
    }

    /************************** END OF SIGNAL SESSION METHODS ***************************/

    /****************************** START OF UTILITY METHODS ******************************/

    /***
     * This method is used to get the password from Keychain. A password stored by a version before the item
     * became synchronisable is read from the old item and copied over once.
     *
     * @param userId
     * @return password, String, or nil when neither item exists
     */
    public func recoverPassword(userId: String) -> String? {
        let key = passwordKey(userId)
        if let stored = try? passwordKeychain().string(forKey: key) {
            migratePasswordItemIfNeeded(password: stored, key: key)
            return stored
        }
        guard let legacy = try? passwordKeychain(synchronizable: false).string(forKey: key) else {
            return nil
        }
        // Copy the pre-synchronisation item over, and remove it only once the protected item is in place.
        do {
            try passwordKeychain().set(legacy, forKey: key)
            try? passwordKeychain(synchronizable: false).deleteItem(forKey: key)
        } catch {
            spLog("recoverPassword: legacy password not copied: \(error)")
        }
        return legacy
    }

    /// A device that upgrades while logged in never runs initialize or reInitialize, so its password item keeps
    /// the accessibility class it was written with. Moved to the current class once, on the first read.
    private func migratePasswordItemIfNeeded(password: String, key: String) {
        let marker = SPDefaultsKey.passwordItemAccessibility
        if defaults.string(forKey: marker) == PasswordItem.accessibilityMarker { return }
        let status = PasswordItem.update(service: service, accessGroup: accessGroup, account: key,
                                         data: Data(password.utf8), accessibility: PasswordItem.accessibility)
        if status == errSecSuccess {
            defaults.set(PasswordItem.accessibilityMarker, forKey: marker)
        } else {
            spLog("password item accessibility not migrated: \(status)")
        }
    }

    /**
     * This method is used to reset the database on a user's device wiping all keys data, and the library's
     * entries in the app-group defaults. Other keys in the suite are left alone.
     */
    public func resetDatabase() {
        abandonPasswordChange()
        db.newConnection().readWrite { transaction in
            for collection in SPCollection.all {
                transaction.removeAllObjects(inCollection: collection)
            }
        }
        let suite = defaults
        for key in SPDefaultsKey.all {
            suite.removeObject(forKey: key)
        }
        Self.kekLock.lock()
        Self.kekCache.removeAll()
        Self.kekLock.unlock()
    }

    /**
     * This method is used to check if the user has successfully completed the initialization method
     * at registration time.
     *
     * @return boolean
     */
    public func isInitialized() -> Bool {
        var count = 0
        db.newConnection().read { transaction in
            count = transaction.allCollections().count
        }
        return count > 0
    }

    /****************************** END OF UTILITY METHODS ******************************/

}

/// Direct Security calls for the one thing SimpleKeychain does not offer: updating an existing item's value and
/// accessibility class in one step. The query matches the item SimpleKeychain writes (generic password, service,
/// account, access group, synchronisable).
enum PasswordItem {
    static let accessibility: CFString = kSecAttrAccessibleWhenUnlocked
    /// Written to the defaults once the stored item carries `accessibility`; bump when the class changes.
    static let accessibilityMarker = "whenUnlocked"

    static func update(service: String, accessGroup: String, account: String, data: Data, accessibility: CFString) -> OSStatus {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrAccessGroup as String: accessGroup,
            kSecAttrSynchronizable as String: kCFBooleanTrue as Any,
        ]
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: accessibility,
        ]
        return SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
    }
}

/****************************** START OF EXTENSIONS ******************************/

extension Date {
    var timestamp: Int64 {
        return Int64((self.timeIntervalSince1970).rounded()) * 1000
    }
}

/****************************** END OF EXTENSIONS ******************************/
