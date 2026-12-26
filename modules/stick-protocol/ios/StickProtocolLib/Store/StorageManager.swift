import UIKit

public protocol StorageManagerDelegate: AnyObject {
    func generateIdentityKeyPair() -> SPIdentity
    func setActiveIdentityKeyPair(keyPair: IdentityKeyPair) -> SPIdentity
}

open class StorageManager: NSObject {
    public let databaseConnection: YapDatabaseConnection
    public let userId: String
    public let accessGroup: String
    open weak var delegate: StorageManagerDelegate?
    /// When set, the identity key this store serves instead of the active one: what a pairwise decryption of a
    /// message encrypted to an older identity key of this account needs. Nothing global changes, so a rotation or
    /// another decryption running at the same time is unaffected; before 1.4.0 the active key was swapped for the
    /// duration of the call.
    public var boundIdentityKeyId: UInt32?

    public init(userId: String, accessGroup: String, databaseConnection: YapDatabaseConnection, delegate: StorageManagerDelegate?) {
        self.databaseConnection = databaseConnection
        self.delegate = delegate
        self.userId = userId
        self.accessGroup = accessGroup
    }

    private var defaults: UserDefaults {
        return UserDefaults(suiteName: accessGroup) ?? .standard
    }

    public func generateIdentityKeyPair() -> SPIdentity {
        guard let delegate = self.delegate else {
            // The delegate is set by EncryptionManager in its initialiser; a store without one is a programming error,
            // and the Signal store protocol leaves no way to report it.
            preconditionFailure("StorageManager has no delegate to generate an identity key pair")
        }
        let spIdentity = delegate.generateIdentityKeyPair()
        self.databaseConnection.readWrite { (transaction) in
            spIdentity.save(with: transaction)
        }

        let activeIKId = UInt32(clamping: defaults.integer(forKey: SPDefaultsKey.activeIdentityKeyId))
        // reInitialize refuses ids above KeyLimits.maxIdentityKeyId, so the increment cannot wrap onto id 0 and
        // overwrite the account's first key; the check here is the backstop for a corrupted defaults value.
        guard activeIKId <= KeyLimits.maxIdentityKeyId else {
            preconditionFailure("identity key ids exhausted")
        }
        let currentTime = Date().timestamp
        if let spIdentityKey = SPIdentityKey(keyId: activeIKId + 1, timestamp: currentTime, identityKeyPair: spIdentity.identityKeyPair) {
            self.databaseConnection.readWrite { (transaction) in
                spIdentityKey.save(with: transaction)
            }
        } else {
            spLog("generateIdentityKeyPair: identity key record did not build")
        }
        defaults.set(activeIKId + 1, forKey: SPDefaultsKey.activeIdentityKeyId)
        defaults.set(currentTime, forKey: SPDefaultsKey.activeIdentityKeyTimestamp)

        return spIdentity
    }

    public func setActiveIdentityKeyPair(keyPair: IdentityKeyPair) -> SPIdentity {
        guard let delegate = self.delegate else {
            preconditionFailure("StorageManager has no delegate to set the active identity key pair")
        }
        let identityKeyPair = delegate.setActiveIdentityKeyPair(keyPair: keyPair)
        self.databaseConnection.readWrite { (transaction) in
            identityKeyPair.save(with: transaction)
        }
        return identityKeyPair
    }

    fileprivate func identity() -> SPIdentity? {
        var identityKeyPair: SPIdentity? = nil
        self.databaseConnection.read { (transaction) in
            identityKeyPair = SPIdentity.fetchObject(withUniqueID: self.userId, transaction: transaction)
        }
        return identityKeyPair
    }

    fileprivate func storePreKey(_ preKey: Data, preKeyId: UInt32, transaction: YapDatabaseReadWriteTransaction) -> Bool {
        guard let preKeyDatabaseObject = SPPreKey(keyId: preKeyId, keyData: preKey) else {
            return false
        }
        preKeyDatabaseObject.save(with: transaction)
        return true
    }

    /**
     Save a bunch of pre keys in one database transaction
     - parameters preKeys: The array of pre-keys to be stored
     - return: Whether the storage was successufl
     */
    open func storePreKeys(_ preKeys: [PreKey]) -> Bool {
        if preKeys.count == 0 {
            return true
        }
        var success = false
        self.databaseConnection.readWrite { (transaction) in
            for pKey in preKeys {
                if let data = pKey.serializedData() {
                    success = self.storePreKey(data, preKeyId: pKey.preKeyId, transaction: transaction)
                } else {
                    success = false
                }
                if !success {
                    break
                }
            }
        }
        return success
    }

    /// The identity key a contact last presented, as `saveIdentity` stored it, or nil when none was seen yet.
    public func contactIdentityRecord(forAddressName addressName: String) -> ContactIdentity? {
        var object: Any? = nil
        self.databaseConnection.read { transaction in
            object = transaction.object(forKey: addressName, inCollection: SPCollection.contactIdentity)
        }
        return ContactIdentity(stored: object)
    }

    public func storeContactIdentity(_ record: ContactIdentity, forAddressName addressName: String) {
        self.databaseConnection.readWrite { transaction in
            transaction.setObject(record.stored as NSDictionary, forKey: addressName, inCollection: SPCollection.contactIdentity)
        }
    }

    /// Every contact with a pending key, by address name.
    public func pendingContactIdentities() -> [(name: String, record: ContactIdentity)] {
        var out = [(String, ContactIdentity)]()
        self.databaseConnection.read { transaction in
            transaction.enumerateKeysAndObjects(inCollection: SPCollection.contactIdentity) { key, object, _ in
                if let record = ContactIdentity(stored: object), record.pending != nil { out.append((key, record)) }
            }
        }
        return out
    }

    public func contactIdentity(forAddressName addressName: String) -> Data? {
        return contactIdentityRecord(forAddressName: addressName)?.lastSeen
    }
}

//MARK: SignalStore
extension StorageManager: SignalStore {

    public func getLocalRegistrationId() -> UInt32 {
        return UInt32(clamping: defaults.integer(forKey: SPDefaultsKey.localId))
    }

    public func setLocalRegistrationId(localId: UInt32) {
        defaults.set(localId, forKey: SPDefaultsKey.localId)
    }

    //MARK: SessionStore
    public func sessionRecord(for address: SignalAddress) -> Data? {
        let yapKey = SPSignalSession.uniqueKey(forName: address.name, deviceId: address.deviceId)
        var sessionData: Data? = nil
        self.databaseConnection.read { (transaction) in
            sessionData = SPSignalSession.fetchObject(withUniqueID: yapKey, transaction: transaction)?.sessionData
        }
        return sessionData
    }

    public func storeSessionRecord(_ recordData: Data, for address: SignalAddress) -> Bool {
        guard let session = SPSignalSession(name: address.name, deviceId: address.deviceId, sessionData: recordData) else {
            return false
        }
        self.databaseConnection.readWrite { (transaction) in
            session.save(with: transaction)
        }
        return true
    }

    public func sessionRecordExists(for address: SignalAddress) -> Bool {
        return self.sessionRecord(for: address) != nil
    }

    public func deleteSessionRecord(for address: SignalAddress) -> Bool {
        let yapKey = SPSignalSession.uniqueKey(forName: address.name, deviceId: address.deviceId)
        self.databaseConnection.readWrite { (transaction) in
            transaction.removeObject(forKey: yapKey, inCollection: SPSignalSession.collection)
        }
        return true
    }

    /// The sessions stored for an address name, as (yap key, device id) pairs.
    private func sessions(forAddressName addressName: String) -> [(key: String, deviceId: Int32)] {
        var found = [(key: String, deviceId: Int32)]()
        self.databaseConnection.read { (transaction) in
            transaction.enumerateKeysAndObjects(inCollection: SPSignalSession.collection) { key, object, _ in
                if let session = object as? SPSignalSession, session.name == addressName {
                    found.append((key: key, deviceId: session.deviceId))
                }
            }
        }
        return found
    }

    public func allDeviceIds(forAddressName addressName: String) -> [NSNumber] {
        return sessions(forAddressName: addressName).map { NSNumber(value: $0.deviceId) }
    }

    public func deleteAllSessions(forAddressName addressName: String) -> Int32 {
        let keys = sessions(forAddressName: addressName).map { $0.key }
        if keys.isEmpty { return 0 }
        self.databaseConnection.readWrite { (transaction) in
            transaction.removeObjects(forKeys: keys, inCollection: SPSignalSession.collection)
        }
        return Int32(clamping: keys.count)
    }

    //MARK: PreKeyStore
    public func loadPreKey(withId preKeyId: UInt32) -> Data? {
        var preKeyData: Data? = nil
        self.databaseConnection.read { (transaction) in
            let yapKey = SPPreKey.uniqueKey(forKeyId: preKeyId)
            if let preKey = SPPreKey.fetchObject(withUniqueID: yapKey, transaction: transaction) {
                preKeyData = preKey.keyData
            }
        }
        return preKeyData
    }

    /// Every stored prekey. A record that no longer parses is logged and skipped rather than stopping the app.
    public func loadPreKeys() -> [PreKey] {
        var preKeys = [PreKey]()
        self.databaseConnection.read { (transaction) in
            transaction.enumerateKeysAndObjects(inCollection: SPCollection.preKey) { key, value, _ in
                guard let data = (value as? SPPreKey)?.keyData, let preKey = try? PreKey(serializedData: data) else {
                    spLog("loadPreKeys: record \(key) did not parse")
                    return
                }
                preKeys.append(preKey)
            }
        }
        return preKeys
    }

    public func loadSignedPreKeys() -> [SignedPreKey] {
        var signedPreKeys = [SignedPreKey]()
        self.databaseConnection.read { (transaction) in
            transaction.enumerateKeysAndObjects(inCollection: SPCollection.signedPreKey) { key, value, _ in
                guard let data = (value as? SPSignedPreKey)?.keyData, let signedPreKey = try? SignedPreKey(serializedData: data) else {
                    spLog("loadSignedPreKeys: record \(key) did not parse")
                    return
                }
                signedPreKeys.append(signedPreKey)
            }
        }
        return signedPreKeys
    }

    public func loadIdentityKeys() -> [UInt32: IdentityKeyPair] {
        var identityKeys = [UInt32: IdentityKeyPair]()
        self.databaseConnection.read { (transaction) in
            transaction.enumerateKeysAndObjects(inCollection: SPCollection.identityKey) { key, value, _ in
                guard let record = value as? SPIdentityKey else {
                    spLog("loadIdentityKeys: record \(key) has the wrong type")
                    return
                }
                identityKeys[record.keyId] = record.identityKeyPair
            }
        }
        return identityKeys
    }

    public func storePreKey(_ preKey: Data, preKeyId: UInt32) -> Bool {
        var result = false
        self.databaseConnection.readWrite { (transaction) in
            result = self.storePreKey(preKey, preKeyId: preKeyId, transaction: transaction)
        }
        return result
    }

    public func containsPreKey(withId preKeyId: UInt32) -> Bool {
        return self.loadPreKey(withId: preKeyId) != nil
    }

    /// Prekeys are kept so sender keys wrapped with them stay decryptable; the server decides retention.
    public func deletePreKey(withId preKeyId: UInt32) -> Bool {
        return true
    }

    public func loadIdentityKey(withId identityKeyId: UInt32) -> IdentityKeyPair? {
        var identityKeyPair: IdentityKeyPair? = nil
        self.databaseConnection.read { (transaction) in
            let yapKey = SPIdentityKey.uniqueKey(forKeyId: identityKeyId)
            if let identityKey = SPIdentityKey.fetchObject(withUniqueID: yapKey, transaction: transaction) {
                identityKeyPair = identityKey.identityKeyPair
            }
        }
        return identityKeyPair
    }

    public func storeIdentityKey(identityKeyId: UInt32, timestamp: Int64, identityKeyPair: IdentityKeyPair) -> Bool {
        guard let identityKeyDatabaseObject = SPIdentityKey(keyId: identityKeyId, timestamp: timestamp, identityKeyPair: identityKeyPair) else {
            return false
        }
        self.databaseConnection.readWrite { (transaction) in
            identityKeyDatabaseObject.save(with: transaction)
        }
        return true
    }

    //MARK: SignedPreKeyStore
    public func loadSignedPreKey(withId signedPreKeyId: UInt32) -> Data? {
        var signedPreKeyData: Data? = nil
        self.databaseConnection.read { (transaction) in
            let yapKey = SPSignedPreKey.uniqueKey(forKeyId: signedPreKeyId)
            if let signedPreKey = SPSignedPreKey.fetchObject(withUniqueID: yapKey, transaction: transaction) {
                signedPreKeyData = signedPreKey.keyData
            }
        }
        return signedPreKeyData
    }

    public func storeSignedPreKey(_ signedPreKey: Data, signedPreKeyId: UInt32) -> Bool {
        guard let signedPreKeyDatabaseObject = SPSignedPreKey(keyId: signedPreKeyId, keyData: signedPreKey) else {
            return false
        }
        self.databaseConnection.readWrite { (transaction) in
            signedPreKeyDatabaseObject.save(with: transaction)
        }
        return true
    }

    public func containsSignedPreKey(withId signedPreKeyId: UInt32) -> Bool {
        return self.loadSignedPreKey(withId: signedPreKeyId) != nil
    }

    //MARK: IdentityKeyStore
    public func getIdentityKeyPair() -> IdentityKeyPair {
        if let bound = boundIdentityKeyId {
            // The caller checked the key exists; the Signal store protocol leaves no way to report otherwise.
            if let pair = loadIdentityKey(withId: bound) { return pair }
            preconditionFailure("identity key \(bound) is not stored")
        }
        if let result = self.identity() {
            return result.identityKeyPair
        }
        //Generate new identitiy key pair
        return self.generateIdentityKeyPair().identityKeyPair
    }

    /// Records the identity key a contact presented, keyed by address name, so the trust layer has the history to
    /// compare against. Trust itself is not decided here yet: see isTrustedIdentity.
    /// Trust on first use. The first key a contact presents is pinned as the root and the key in use. A later
    /// message under another key does not replace it: the key is recorded as pending, for the handlers to check
    /// against the contact's identity key chain (`StickProtocol.trustIdentity`), which either accepts it as a
    /// rotation or reports an identity change. Decryption is not refused here (see isTrustedIdentity).
    public func saveIdentity(_ address: SignalAddress, identityKey: Data?) -> Bool {
        guard let identityKey = identityKey else {
            self.databaseConnection.readWrite { transaction in
                transaction.removeObject(forKey: address.name, inCollection: SPCollection.contactIdentity)
            }
            return true
        }
        guard var record = contactIdentityRecord(forAddressName: address.name) else {
            storeContactIdentity(ContactIdentity(root: identityKey, lastSeen: identityKey), forAddressName: address.name)
            return false
        }
        if record.lastSeen == identityKey { return true }
        if record.pending != identityKey {
            record.pending = identityKey
            storeContactIdentity(record, forAddressName: address.name)
        }
        return true
    }

    /// Always true: trust is decided by the handlers against the identity key chain, with the identity mode the
    /// server serves (`warn` at release). Refusing here would make libsignal fail inside a decryption, before the
    /// chain could be fetched; the key is recorded by saveIdentity instead and checked right after.
    public func isTrustedIdentity(_ address: SignalAddress, identityKey: Data) -> Bool {
        return true
    }

    //MARK: SenderKeyStore

    /// Sender-key records are keyed by the full name (`groupId::sender::deviceId`). Until 1.3.0 the key was the
    /// name's 32-bit `hashCode`, under which two sessions could collide and overwrite each other. Those rows cannot
    /// be re-keyed in bulk, because the hash cannot be inverted, so each is resolved by hash the first time it is
    /// asked for and moved under its name then. Writes always use the name.
    static func nameKey(_ senderKeyName: SenderKeyName) -> String {
        return "\(senderKeyName.groupId)::\(senderKeyName.address.name)::\(senderKeyName.address.deviceId)"
    }

    public func storeSenderKey(_ senderKey: Data, senderKeyName: SenderKeyName) -> Bool {
        guard let record = SPSenderKey(name: StorageManager.nameKey(senderKeyName), keyData: senderKey) else {
            return false
        }
        self.databaseConnection.readWrite { (transaction) in
            record.save(with: transaction)
        }
        return true
    }

    /// The stored record, or nil when there is none; libsignal then starts an empty record. Before 1.3.0 this
    /// returned empty data for a missing record, which libsignal happened to accept.
    public func loadSenderKey(for senderKeyName: SenderKeyName) -> Data? {
        let nameKey = StorageManager.nameKey(senderKeyName)
        var senderKeyData: Data? = nil
        self.databaseConnection.read { (transaction) in
            senderKeyData = SPSenderKey.fetchObject(withUniqueID: nameKey, transaction: transaction)?.keyData
        }
        if senderKeyData != nil {
            return senderKeyData
        }
        let legacyKey = SPSenderKey.uniqueKey(forKeyId: senderKeyName.hashCode())
        self.databaseConnection.readWrite { (transaction) in
            // Another connection may have written or migrated the named record since the read above; the record
            // under its name always wins over a legacy row.
            if let current = SPSenderKey.fetchObject(withUniqueID: nameKey, transaction: transaction)?.keyData {
                senderKeyData = current
                return
            }
            guard let legacy = SPSenderKey.fetchObject(withUniqueID: legacyKey, transaction: transaction),
                  let keyData = legacy.keyData else {
                return
            }
            // Move the row under its full name. Two names sharing a hash shared this row already; the second of
            // them starts a fresh session, which is what happened before this version when the hash collided.
            guard let moved = SPSenderKey(name: nameKey, keyData: keyData) else { return }
            moved.save(with: transaction)
            transaction.removeObject(forKey: legacyKey, inCollection: SPSenderKey.collection)
            senderKeyData = keyData
        }
        return senderKeyData
    }
}
