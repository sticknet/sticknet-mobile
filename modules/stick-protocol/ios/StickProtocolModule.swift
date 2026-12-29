
import ExpoModulesCore
import StickProtocol
import SignalArgon2
import Photos
import SimpleKeychain
import UIKit

public class StickProtocolModule: Module {
    private lazy var sp: SP = {
        let db = DatabaseManager.shared.database
        return SP(
            service: Bundle.main.bundleIdentifier!,
            accessGroup: "group." + Bundle.main.bundleIdentifier!,
            db: db
        )
    }()

    public func definition() -> ModuleDefinition {
        Name("StickProtocol")


        Events("KeysProgress", "PhotoLibraryObserver")

        // --- resetDatabase ---
        AsyncFunction("resetDatabase") {
            sp.resetDatabase()
        }

        // --- reInitialize ---
        // False means the login failed: a wrong password, a malformed bundle or a row the server altered. The
        // device is left as it was (or reset after a storage failure); nothing partial is kept.
        AsyncFunction("reInitialize") { (bundle: [String: Any], password: String, userId: String) -> Bool in
            return sp.reInitialize(bundle: normalized(bundle), password: password, userId: userId) { progEvent in
                self.sendEvent("KeysProgress", [
                    "progress": progEvent["progress"],
                    "total": progEvent["total"]
                ])
            }
        }

        // --- key backup format v2 ---
        // Whether the last login returned a key in backup format v1, so upgradeKeyCiphers should run.
        AsyncFunction("needsBackupUpgrade") { () -> Bool in
            return sp.needsBackupUpgrade()
        }

        // The login bundle re-sealed in v2 under the account's one backup salt, for /api/upgrade-key-ciphers/.
        AsyncFunction("upgradeKeyCiphers") { (bundle: [String: Any], password: String) -> [String: Any] in
            return try sp.upgradeKeyCiphers(bundle: normalized(bundle), password: password) { progEvent in
                self.sendEvent("KeysProgress", ["progress": progEvent["progress"], "total": progEvent["total"]])
            }
        }

        // To be called once the server accepted the upgrade.
        AsyncFunction("backupUpgradeDone") {
            sp.backupUpgradeDone()
        }

        // Derives and caches the account's key encryption key, so the first Vault or key operation does not wait.
        AsyncFunction("unlock") { () -> Bool in
            return sp.unlock()
        }

        // --- password change ---
        // The server's full key bundle (fetch-key-bundle) re-sealed under the new password with a fresh backup
        // salt. Nothing is in force until commitPasswordChange.
        AsyncFunction("reEncryptKeyBundle") { (bundle: [String: Any], currentPassword: String, newPassword: String) -> [String: Any] in
            return try sp.reEncryptKeys(bundle: normalized(bundle), currentPassword: currentPassword, newPassword: newPassword) { progEvent in
                self.sendEvent("KeysProgress", ["progress": progEvent["progress"], "total": progEvent["total"]])
            }
        }

        // The server accepted the change: the new password becomes the stored one and the fresh salt the account's.
        AsyncFunction("commitPasswordChange") { (newPassword: String) -> Bool in
            return sp.commitPasswordChange(newPassword: newPassword)
        }

        AsyncFunction("abandonPasswordChange") {
            sp.abandonPasswordChange()
        }

        // --- decryptPreKeys ---
        AsyncFunction("decryptPreKeys") { (preKeys: [[String: Any]]) -> Bool in
            sp.decryptPreKeys(preKeys: normalized(preKeys))
            return true
        }

        // --- reEncryptKeys ---
        AsyncFunction("reEncryptKeys") { (password: String) -> [String: Any] in
            return sp.reEncryptKeys(password: password) { progEvent in
                self.sendEvent("KeysProgress", [
                    "progress": progEvent["progress"],
                    "total": progEvent["total"]
                ])
            }
        }

        // --- reEncryptCiphers ---
        // The Vault ciphers (fetch-all-vault-cipher) re-sealed under the new password of the change in progress,
        // in backup format v2 with the same fresh salt as the keys. A cipher that does not open (damaged, or not a
        // cipher at all) fails the whole call: the server refuses a password change that leaves a Vault row behind.
        AsyncFunction("reEncryptCiphers") { (ciphers: [String: Any], currentPass: String, newPass: String) -> [String: Any] in
            var filesCipher = ciphers["filesCipher"] as? [[String: Any]] ?? []
            var notesCipher = ciphers["notesCipher"] as? [[String: Any]] ?? []
            var profile = ciphers["profile"] as? [String: Any] ?? [:]

            for index in filesCipher.indices {
                var file = filesCipher[index]
                if let cipher = file["cipher"] as? String, !cipher.isEmpty {
                    file["cipher"] = try reEncryptCipher(cipher: cipher, currentPass: currentPass, newPass: newPass)
                }
                if let preview = file["previewCipher"] as? String, !preview.isEmpty {
                    file["previewCipher"] = try reEncryptCipher(cipher: preview, currentPass: currentPass, newPass: newPass)
                }
                filesCipher[index] = file
            }

            for index in notesCipher.indices {
                var note = notesCipher[index]
                if let cipher = note["cipher"] as? String, !cipher.isEmpty {
                    note["cipher"] = try reEncryptCipher(cipher: cipher, currentPass: currentPass, newPass: newPass)
                }
                notesCipher[index] = note
            }

            if let profileCipher = profile["profilePictureCipher"] as? String, !profileCipher.isEmpty {
                profile["profilePictureCipher"] = try reEncryptCipher(cipher: profileCipher, currentPass: currentPass, newPass: newPass)
            }

            return ["filesCipher": filesCipher, "notesCipher": notesCipher, "profile": profile]
        }

        // --- decryptDSKs ---
        AsyncFunction("decryptDSKs") { (DSKs: [[String: Any]]) -> Bool in
            for dsk in normalized(DSKs) {
                sp.initStickySession(
                    senderId: dsk["senderId"] as! String,
                    stickId: dsk["stickId"] as! String,
                    cipherSenderKey: dsk["key"] as? String,
                    identityKeyId: dsk["identityKeyId"] as! Int
                )
            }
            return true
        }

        // --- createPasswordHash ---
        AsyncFunction("createPasswordHash") { (password: String, passwordSalt: String) -> String in
            return sp.createPasswordHash(password: password, salt: passwordSalt)
        }

        // --- createNewPasswordHash ---
        AsyncFunction("createNewPasswordHash") { (password: String) -> [String: String] in
            return sp.createNewPasswordHash(password: password)
        }

        // --- updateKeychainPassword ---
        AsyncFunction("updateKeychainPassword") { (password: String) -> Bool in
            let keychain = SimpleKeychain(
                service: Bundle.main.bundleIdentifier!,
                accessGroup: "group." + Bundle.main.bundleIdentifier!,
                synchronizable: true
            )
            let userId = getUserId()
            try? keychain.set(password, forKey: userId + "-password")
            return true
        }

        // --- recoverPassword ---
        AsyncFunction("recoverPassword") { (userId: String) -> String? in
            return sp.recoverPassword(userId: userId)
        }

        // --- ratchetChain ---
        AsyncFunction("ratchetChain") { (userId: String, stickId: String, steps: Int) -> Bool in
            sp.ratchetChain(userId: userId, stickId: stickId, steps: Int32(steps))
            return true
        }

        // --- generatePreKeys ---
        AsyncFunction("generatePreKeys") { (nextPreKeyId: Int, count: Int) -> [[String: Any]] in
            return sp.generatePreKeys(nextPreKeyId: UInt(nextPreKeyId), count: UInt(count))
        }

        // --- initialize ---
        AsyncFunction("initialize") { (userId: String, password: String) -> [String: Any] in
            return sp.initialize(userId: userId, password: password) { progEvent in
                self.sendEvent("KeysProgress", [
                    "progress": progEvent["progress"],
                    "total": progEvent["total"]
                ])
            }
        }

        // --- checkRegistration ---
        AsyncFunction("checkRegistration") { () -> Bool in
            return sp.isInitialized()
        }

        // --- initPairwiseSession ---
        AsyncFunction("initPairwiseSession") { (bundle: [String: Any]) in
            sp.initPairwiseSession(bundle: normalized(bundle))
        }

        // --- pairwiseSessionExists ---
        AsyncFunction("pairwiseSessionExists") { (oneTimeId: String) -> Bool in
            return sp.pairwiseSessionExists(oneTimeId: oneTimeId) ?? false
        }

        // --- encryptTextPairwise ---
        AsyncFunction("encryptTextPairwise") { (userId: String, text: String) -> String? in
            return sp.encryptTextPairwise(userId: userId, text: text)
        }

        // --- createStickySession ---
        AsyncFunction("createStickySession") { (userId: String, stickId: String) -> [String: Any]? in
            return sp.createStickySession(userId: userId, stickId: stickId)
        }

        // --- getSenderKey ---
        AsyncFunction("getSenderKey") { (senderId: String, targetId: String, stickId: String, isSticky: Bool) -> String? in
            return sp.getSenderKey(senderId: senderId, targetId: targetId, stickId: stickId, isSticky: isSticky)
        }

        // --- getChainStep ---
        AsyncFunction("getChainStep") { (userId: String, stickId: String) -> UInt32? in
            return sp.getChainStep(userId: userId, stickId: stickId)
        }

        // --- encryptText ---
        AsyncFunction("encryptText") { (userId: String, stickId: String, text: String, isSticky: Bool) -> String? in
            return sp.encryptText(userId: userId, stickId: stickId, text: text, isSticky: isSticky)
        }

        // --- sessionExists ---
        AsyncFunction("sessionExists") { (senderId: String, stickId: String) -> Bool in
            return sp.sessionExists(senderId: senderId, stickId: stickId)
        }

        // --- reinitMyStickySession ---
        AsyncFunction("reinitMyStickySession") { (userId: String, senderKey: [String: Any]) -> Bool in
            sp.reinitMyStickySession(userId: userId, senderKey: normalized(senderKey))
            return true
        }

        // --- initStickySession ---
        AsyncFunction("initStickySession") { (senderId: String, stickId: String, cipherSenderKey: String?, identityKeyId: Int) in
            sp.initStickySession(senderId: senderId, stickId: stickId, cipherSenderKey: cipherSenderKey, identityKeyId: identityKeyId)
        }

        // --- initStandardGroupSession ---
        // identityKeyId: the identity key the sender sealed the key to (the server's identityKeyIds), or nil for
        // the active one.
        AsyncFunction("initStandardGroupSession") { (senderId: String, chatId: String, cipherSenderKey: String?, identityKeyId: Int?) in
            sp.initStandardGroupSession(senderId: senderId, groupId: chatId, cipherSenderKey: cipherSenderKey, identityKeyId: identityKeyId)
        }

        // --- getRemoteIdentityKey ---
        // The identity public key the pairwise session with oneTimeId was built against, base64, or nil.
        AsyncFunction("getRemoteIdentityKey") { (oneTimeId: String) -> String? in
            return sp.remoteIdentityKey(oneTimeId: oneTimeId)
        }

        // --- commitIdentityKeyRotation ---
        // Activates the identity key and signed prekey the last refreshIdentityKey prepared, once the server accepted
        // them. False when there is nothing to activate or it could not be loaded.
        AsyncFunction("commitIdentityKeyRotation") { () -> Bool in
            return sp.commitIdentityKeyRotation()
        }

        // --- identity trust (server/IDENTITY_CHAIN.md) ---
        AsyncFunction("trustIdentity") { (userId: String, chain: [[String: Any]], priorIdentityKeys: [[String: Any]]) -> String in
            return sp.trustIdentity(userId: userId, chain: normalized(chain), priorIdentityKeys: normalized(priorIdentityKeys))
        }

        AsyncFunction("acceptIdentity") { (userId: String, chain: [[String: Any]]) -> Bool in
            return sp.acceptIdentity(userId: userId, chain: normalized(chain))
        }

        AsyncFunction("pendingIdentityChanges") { () -> [[String: Any]] in
            return sp.pendingIdentityChanges()
        }

        AsyncFunction("trustedIdentity") { (userId: String) -> [String: Any]? in
            return sp.trustedIdentity(userId: userId)
        }

        AsyncFunction("setIdentityVerified") { (userId: String, verified: Bool) in
            sp.setIdentityVerified(userId: userId, verified: verified)
        }

        // theirRoot: a candidate root (the start of the chain the server serves after an identity change), or nil
        // for the pinned one.
        AsyncFunction("safetyNumber") { (ownChain: [[String: Any]], userId: String, theirRoot: String?) -> String? in
            return sp.safetyNumber(ownChain: normalized(ownChain), userId: userId, theirRoot: theirRoot)
        }

        // --- decryptText ---
        AsyncFunction("decryptText") { (senderId: String, stickId: String, cipher: String, isSticky: Bool) -> String? in
            return sp.decryptText(senderId: senderId, stickId: stickId, cipher: cipher, isSticky: isSticky)
        }

        // --- decryptTextPairwise ---
        AsyncFunction("decryptTextPairwise") { (oneTimeId: String, cipher: String) -> String? in
            return sp.decryptTextPairwise(senderId: oneTimeId, isStickyKey: false, cipher: cipher)
        }

        // --- encryptFilePairwise ---
        AsyncFunction("encryptFilePairwise") { (userId: String, filePath: String) -> [String: String]? in
            return sp.encryptFilePairwise(userId: userId, filePath: filePath)
        }

        // --- encryptFile ---
        AsyncFunction("encryptFile") { (senderId: String, stickId: String, filePath: String, isSticky: Bool, type: String) -> [String: String] in
            if filePath.starts(with: "ph://") {
                let localId = String(filePath.dropFirst(5))
                if let imageData = dataForPHAsset(withLocalIdentifier: localId) {
                    return sp.encryptFile(senderId: senderId, stickId: stickId, fileData: imageData, isSticky: isSticky)
                }
            }
            return sp.encryptFile(senderId: senderId, stickId: stickId, filePath: filePath, isSticky: isSticky)
        }

        // --- Vault: the file secret and the note text are sealed with the library's encryptData (backup format v2,
        // bound to the account and the purpose "vault"); stored as cipher ∥ salt, the salt's 44 base64 characters
        // last, as always. decryptData reads v2 and, for ciphers written before this version, v1.
        // --- encryptFileVault ---
        AsyncFunction("encryptFileVault") { (filePath: String, type: String) -> [String: String]? in
            var imageData: Data
            if filePath.starts(with: "ph://") {
                let localId = String(filePath.dropFirst(5))
                guard let data = dataForPHAsset(withLocalIdentifier: localId) else { return nil }
                imageData = data
            } else {
                guard let data = NSData(contentsOfFile: filePath) as Data? else { return nil }
                imageData = data
            }
            guard var response = sp.encryptBlob(fileData: imageData), let secret = response["secret"] else { return nil }
            guard let sealed = try? sp.encryptData(Data(secret.utf8), purpose: vaultPurpose) else { return nil }
            response.removeValue(forKey: "secret")
            response["cipher"] = sealed.cipher + sealed.salt
            return response
        }

        // --- encryptTextVault ---
        AsyncFunction("encryptTextVault") { (text: String) -> String? in
            guard let sealed = try? sp.encryptData(Data(text.utf8), purpose: vaultPurpose) else { return nil }
            return sealed.cipher + sealed.salt
        }

        // --- decryptFileVault ---
        AsyncFunction("decryptFileVault") { (filePath: String, cipher: String, size: Int, outputPath: String) -> String? in
            guard let secret = openVaultCipher(cipher) else { return nil }
            return sp.decryptBlob(filePath: filePath, secret: String(decoding: secret, as: UTF8.self), size: size, outputPath: outputPath)
        }

        // --- decryptTextVault ---
        AsyncFunction("decryptTextVault") { (cipher: String) -> String in
            guard let text = openVaultCipher(cipher) else { return "" }
            return String(decoding: text, as: UTF8.self)
        }

        // --- decryptFilePairwise ---
        AsyncFunction("decryptFilePairwise") { (senderId: String, filePath: String, cipher: String, size: Int, outputPath: String) -> String? in
            return sp.decryptFilePairwise(senderId: senderId, filePath: filePath, cipher: cipher, size: size, outputPath: outputPath)
        }

        // --- decryptFile ---
        AsyncFunction("decryptFile") { (senderId: String, stickId: String, filePath: String, cipher: String, size: Int, outputPath: String, isSticky: Bool) -> String? in
            return sp.decryptFile(senderId: senderId, stickId: stickId, filePath: filePath, cipher: cipher, size: size, outputPath: outputPath, isSticky: isSticky)
        }

        // --- refreshSignedPreKey ---
        AsyncFunction("refreshSignedPreKey") { () -> [String: Any]? in
            return sp.refreshSignedPreKey(signedPreKeyAge: 30 * 24 * 60 * 60 * 1000)
        }

        // --- refreshIdentityKey ---
        AsyncFunction("refreshIdentityKey") { () -> [String: Any]? in
            return sp.refreshIdentityKey(identityKeyAge: 30 * 24 * 60 * 60 * 1000)
        }

//         // --- registerPhotoLibraryListener ---
//         Function("registerPhotoLibraryListener") {
//             PHPhotoLibrary.shared().register(self)
//         }
    }

    // --- Helper Methods ---

    /// expo-modules-core hands JS numbers inside `[String: Any]` arguments to Swift as `Double`
    /// (and booleans as `Bool`). The library force-casts those values (`as! UInt32`,
    /// `as! Int32`, `as! Bool`), which only succeeds for `NSNumber`-backed values. Re-box them so
    /// the casts keep working; the Android module does the equivalent in Kotlin.
    private func normalized(_ value: Any) -> Any {
        switch value {
        case let dict as [String: Any]:
            return dict.mapValues { normalized($0) }
        case let array as [Any]:
            return array.map { normalized($0) }
        case let number as NSNumber:
            return number
        default:
            return value
        }
    }

    private func normalized(_ dict: [String: Any]) -> [String: Any] {
        return dict.mapValues { normalized($0) }
    }

    private func normalized(_ array: [[String: Any]]) -> [[String: Any]] {
        return array.map { normalized($0) }
    }

    /// The purpose every Vault cipher (file secrets, previews, notes, the profile picture's own copy) is bound to.
    private let vaultPurpose = "vault"

    /// Splits a stored Vault cipher (cipher ∥ 44-character salt) and opens it in whichever format it is in.
    private func openVaultCipher(_ stored: String) -> Data? {
        guard stored.count > 44 else { return nil }
        let cipher = String(stored.dropLast(44))
        let salt = String(stored.suffix(44))
        return try? sp.decryptData(cipher: cipher, salt: salt, purpose: vaultPurpose)
    }

    private func reEncryptCipher(cipher stored: String, currentPass: String, newPass: String) throws -> String {
        guard stored.count > 44 else { throw NSError(domain: "StickProtocol", code: 1, userInfo: [NSLocalizedDescriptionKey: "vault cipher too short"]) }
        let cipher = String(stored.dropLast(44))
        let salt = String(stored.suffix(44))
        let sealed = try sp.reEncryptData(cipher: cipher, salt: salt, purpose: vaultPurpose, currentPassword: currentPass, newPassword: newPass)
        return sealed.cipher + sealed.salt
    }

    private func getUserId() -> String {
        return UserDefaults(suiteName: "group." + Bundle.main.bundleIdentifier!)?.string(forKey: "userId") ?? ""
    }

    private func dataForPHAsset(withLocalIdentifier localIdentifier: String) -> Data? {
        let semaphore = DispatchSemaphore(value: 0)
        var mediaData: Data?
        let fetchResult = PHAsset.fetchAssets(withLocalIdentifiers: [localIdentifier], options: nil)
        guard let asset = fetchResult.firstObject else { return nil }
        let imageManager = PHImageManager.default()

        if asset.mediaType == .image {
            let requestOptions = PHImageRequestOptions()
            requestOptions.isSynchronous = true
            imageManager.requestImageData(for: asset, options: requestOptions) { (data, _, _, _) in
                mediaData = data
                semaphore.signal()
            }
        } else if asset.mediaType == .video {
            let videoRequestOptions = PHVideoRequestOptions()
            imageManager.requestAVAsset(forVideo: asset, options: videoRequestOptions) { (avAsset, _, _) in
                if let avAsset = avAsset as? AVURLAsset {
                    mediaData = try? Data(contentsOf: avAsset.url)
                }
                semaphore.signal()
            }
        } else {
            semaphore.signal()
        }
        semaphore.wait()
        return mediaData
    }
}

// // Conform to PHPhotoLibraryChangeObserver to handle events
// extension StickProtocolModule: PHPhotoLibraryChangeObserver {
//     public func photoLibraryDidChange(_ changeInstance: PHChange) {
//         self.sendEvent("PhotoLibraryObserver", [:])
//     }
// }
