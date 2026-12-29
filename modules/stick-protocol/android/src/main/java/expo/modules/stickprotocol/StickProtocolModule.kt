package expo.modules.stickprotocol

import android.graphics.Bitmap
import android.net.Uri
import android.os.Build
import android.os.CancellationSignal
import android.preference.PreferenceManager
import android.provider.MediaStore
import android.util.Size
import expo.modules.kotlin.modules.Module
import expo.modules.kotlin.modules.ModuleDefinition
import com.stiiick.stickprotocol.main.StickProtocol
import com.stiiick.stickprotocol.keychain.Keychain
import org.json.JSONObject
import org.json.JSONArray
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.io.InputStream
import java.io.OutputStream
import java.util.UUID
import java.util.concurrent.TimeUnit

class StickProtocolModule : Module() {
    private val context get() = appContext.reactContext ?: throw Exception("React context not available")

    private val stickProtocol by lazy {
        StickProtocol(context, context.packageName)
    }

    override fun definition() = ModuleDefinition {
        Name("StickProtocol")


        Events("KeysProgress")

        // --- resetDatabase ---
        AsyncFunction("resetDatabase") {
            stickProtocol.resetDatabase()
        }

        // --- reInitialize ---
        // False means the login failed: a wrong password, a malformed bundle or a row the server altered. The
        // device is left as it was (or reset after a storage failure); nothing partial is kept.
        AsyncFunction("reInitialize") { bundle: String, password: String, userId: String ->
            stickProtocol.reInitialize(parseObject(bundle), password, userId) { event ->
              val progress = event.getInt("progress")
              val total = event.getInt("total")
              sendEvent("KeysProgress", mapOf("progress" to progress, "total" to total))
            }
        }

        // --- key backup format v2 ---
        // Whether the last login returned a key in backup format v1, so upgradeKeyCiphers should run.
        AsyncFunction("needsBackupUpgrade") {
            stickProtocol.needsBackupUpgrade()
        }

        // The login bundle re-sealed in v2 under the account's one backup salt, for /api/upgrade-key-ciphers/.
        AsyncFunction("upgradeKeyCiphers") { bundle: String, password: String ->
            jsonToMap(stickProtocol.upgradeKeyCiphers(parseObject(bundle), password) { event ->
                sendEvent("KeysProgress", mapOf("progress" to event.getInt("progress"), "total" to event.getInt("total")))
            })
        }

        // To be called once the server accepted the upgrade.
        AsyncFunction("backupUpgradeDone") {
            stickProtocol.backupUpgradeDone()
        }

        // Derives and caches the account's key encryption key, so the first Vault or key operation does not wait.
        AsyncFunction("unlock") {
            stickProtocol.unlock()
        }

        // --- password change ---
        // The server's full key bundle (fetch-key-bundle) re-sealed under the new password with a fresh backup
        // salt. Nothing is in force until commitPasswordChange.
        AsyncFunction("reEncryptKeyBundle") { bundle: String, currentPassword: String, newPassword: String ->
            jsonToMap(stickProtocol.reEncryptKeys(parseObject(bundle), currentPassword, newPassword) { event ->
                sendEvent("KeysProgress", mapOf("progress" to event.getInt("progress"), "total" to event.getInt("total")))
            })
        }

        // The server accepted the change: the new password becomes the stored one and the fresh salt the account's.
        AsyncFunction("commitPasswordChange") { newPassword: String ->
            stickProtocol.commitPasswordChange(newPassword)
        }

        AsyncFunction("abandonPasswordChange") {
            stickProtocol.abandonPasswordChange()
        }

        // --- decryptPreKeys ---
        AsyncFunction("decryptPreKeys") { preKeys: String ->
            stickProtocol.decryptPreKeys(parseArray(preKeys))
        }

        // --- reEncryptKeys ---
        AsyncFunction("reEncryptKeys") { password: String ->
            val jsonBundle = stickProtocol.reEncryptKeys(password) { event ->
                sendEvent("KeysProgress", mapOf(
                    "progress" to event.getInt("progress"),
                    "total" to event.getInt("total")
                ))
            }
            jsonToMap(jsonBundle)
        }

        // --- reEncryptCiphers ---
        // The Vault ciphers (fetch-all-vault-cipher) re-sealed under the new password of the change in progress,
        // in backup format v2 with the same fresh salt as the keys. A cipher that does not open (damaged, or not a
        // cipher at all) fails the whole call: the server refuses a password change that leaves a Vault row behind.
        AsyncFunction("reEncryptCiphers") { ciphersJson: String, currentPass: String, newPass: String ->
            val ciphers = parseObject(ciphersJson)
            val filesCipher = ciphers.optJSONArray("filesCipher") ?: JSONArray()
            val notesCipher = ciphers.optJSONArray("notesCipher") ?: JSONArray()
            val profile = ciphers.optJSONObject("profile") ?: JSONObject()

            for (i in 0 until filesCipher.length()) {
                val file = filesCipher.getJSONObject(i)
                storedCipher(file, "cipher")?.let { file.put("cipher", reEncryptCipher(it, currentPass, newPass)) }
                storedCipher(file, "previewCipher")?.let { file.put("previewCipher", reEncryptCipher(it, currentPass, newPass)) }
            }
            for (i in 0 until notesCipher.length()) {
                val note = notesCipher.getJSONObject(i)
                storedCipher(note, "cipher")?.let { note.put("cipher", reEncryptCipher(it, currentPass, newPass)) }
            }
            storedCipher(profile, "profilePictureCipher")?.let { profile.put("profilePictureCipher", reEncryptCipher(it, currentPass, newPass)) }
            jsonToMap(ciphers)
        }

        // --- decryptDSKs ---
        AsyncFunction("decryptDSKs") { DSKs: String ->
            val dsks = parseArray(DSKs)
            for (i in 0 until dsks.length()) {
                val dsk = dsks.getJSONObject(i)
                stickProtocol.initStickySession(
                    dsk.getString("senderId"),
                    dsk.getString("stickId"),
                    dsk.getString("key"),
                    dsk.getInt("identityKeyId")
                )
            }
        }

        // --- createPasswordHash ---
        AsyncFunction("createPasswordHash") { password: String, passwordSalt: String ->
            stickProtocol.createPasswordHash(password, passwordSalt)
        }

        // --- createNewPasswordHash ---
        AsyncFunction("createNewPasswordHash") { password: String ->
            jsonToMap(stickProtocol.createNewPasswordHash(password))
        }

        // --- updateKeychainPassword ---
        AsyncFunction("updateKeychainPassword") { password: String ->
            val serviceMap = hashMapOf<String, String>()
            serviceMap["service"] = context.packageName + ".password"
            val keychain = Keychain(context)
            val userId = context.getSharedPreferences(context.packageName + "_preferences", android.content.Context.MODE_PRIVATE).getString("userId", "") ?: ""
            keychain.setGenericPassword(userId, userId, password, serviceMap)
            null
        }

        // --- recoverPassword ---
        AsyncFunction("recoverPassword") { userId: String ->
            stickProtocol.recoverPassword(userId)
        }

        // --- ratchetChain ---
        AsyncFunction("ratchetChain") { userId: String, stickId: String, steps: Int ->
            stickProtocol.ratchetChain(userId, stickId, steps)
        }

        // --- generatePreKeys ---
        AsyncFunction("generatePreKeys") { nextPreKeyId: Int, count: Int ->
            jsonToList(stickProtocol.generatePreKeys(nextPreKeyId, count))
        }

        // --- initialize ---
        AsyncFunction("initialize") { userId: String, password: String ->
            val jsonResult = stickProtocol.initialize(userId, password) { event ->
                sendEvent("KeysProgress", mapOf(
                    "progress" to event.getInt("progress"),
                    "total" to event.getInt("total")
                ))
            }
            jsonToMap(jsonResult)
        }

        // --- checkRegistration ---
        AsyncFunction("checkRegistration") {
            stickProtocol.isInitialized()
        }

        // --- initPairwiseSession ---
        AsyncFunction("initPairwiseSession") { bundle: String ->
            stickProtocol.initPairwiseSession(parseObject(bundle))
        }

        // --- pairwiseSessionExists ---
        AsyncFunction("pairwiseSessionExists") { oneTimeId: String ->
            stickProtocol.pairwiseSessionExists(oneTimeId)
        }

        // --- encryptTextPairwise ---
        AsyncFunction("encryptTextPairwise") { userId: String, text: String ->
            stickProtocol.encryptTextPairwise(userId, text)
        }

        // --- createStickySession ---
        AsyncFunction("createStickySession") { userId: String, stickId: String ->
            jsonToMap(stickProtocol.createStickySession(userId, stickId))
        }

        // --- getSenderKey ---
        AsyncFunction("getSenderKey") { senderId: String, targetId: String, stickId: String, isSticky: Boolean ->
            stickProtocol.getSenderKey(senderId, targetId, stickId, isSticky)
        }

        // --- getChainStep ---
        AsyncFunction("getChainStep") { userId: String, stickId: String ->
            stickProtocol.getChainStep(userId, stickId)
        }

        // --- encryptText ---
        AsyncFunction("encryptText") { senderId: String, stickId: String, text: String, isSticky: Boolean ->
            stickProtocol.encryptText(senderId, stickId, text, isSticky)
        }

        // --- sessionExists ---
        AsyncFunction("sessionExists") { senderId: String, stickId: String ->
            stickProtocol.sessionExists(senderId, stickId)
        }

        // --- reinitMyStickySession ---
        AsyncFunction("reinitMyStickySession") { userId: String, senderKey: String ->
            stickProtocol.reinitMyStickySession(userId, parseObject(senderKey))
        }

        // --- initStickySession ---
        AsyncFunction("initStickySession") { senderId: String, stickId: String, cipherSenderKey: String, identityKeyId: Int ->
            stickProtocol.initStickySession(senderId, stickId, cipherSenderKey, identityKeyId)
        }

        // --- initStandardGroupSession ---
        // identityKeyId: the identity key the sender sealed the key to (the server's identityKeyIds), or null for
        // the active one.
        AsyncFunction("initStandardGroupSession") { senderId: String, chatId: String, cipherSenderKey: String, identityKeyId: Int? ->
            stickProtocol.initStandardGroupSession(senderId, chatId, cipherSenderKey, identityKeyId)
        }

        // --- getRemoteIdentityKey ---
        // The identity public key the pairwise session with oneTimeId was built against, base64, or null.
        AsyncFunction("getRemoteIdentityKey") { oneTimeId: String ->
            stickProtocol.getRemoteIdentityKey(oneTimeId)
        }

        // --- commitIdentityKeyRotation ---
        // Activates the identity key and signed prekey the last refreshIdentityKey prepared, once the server accepted
        // them. False when there is nothing to activate or it could not be loaded.
        AsyncFunction("commitIdentityKeyRotation") {
            stickProtocol.commitIdentityKeyRotation()
        }

        // --- identity trust (server/IDENTITY_CHAIN.md) ---
        AsyncFunction("trustIdentity") { userId: String, chain: String, priorIdentityKeys: String ->
            stickProtocol.trustIdentity(userId, parseArray(chain), parseArray(priorIdentityKeys))
        }

        AsyncFunction("acceptIdentity") { userId: String, chain: String ->
            stickProtocol.acceptIdentity(userId, parseArray(chain))
        }

        AsyncFunction("pendingIdentityChanges") {
            jsonToList(stickProtocol.pendingIdentityChanges())
        }

        AsyncFunction("trustedIdentity") { userId: String ->
            stickProtocol.trustedIdentity(userId)?.let { jsonToMap(it) }
        }

        AsyncFunction("setIdentityVerified") { userId: String, verified: Boolean ->
            stickProtocol.setIdentityVerified(userId, verified)
        }

        // theirRoot: a candidate root (the start of the chain the server serves after an identity change), or null
        // for the pinned one.
        AsyncFunction("safetyNumber") { ownChain: String, userId: String, theirRoot: String? ->
            stickProtocol.safetyNumber(parseArray(ownChain), userId, theirRoot)
        }

        // --- decryptText ---
        AsyncFunction("decryptText") { senderId: String, stickId: String, cipher: String, isSticky: Boolean ->
            stickProtocol.decryptText(senderId, stickId, cipher, isSticky)
        }

        // --- decryptTextPairwise ---
        AsyncFunction("decryptTextPairwise") { oneTimeId: String, cipher: String ->
            stickProtocol.decryptTextPairwise(oneTimeId, false, cipher)
        }

        // --- encryptFilePairwise ---
        AsyncFunction("encryptFilePairwise") { userId: String, filePath: String ->
            jsonToMap(stickProtocol.encryptFilePairwise(userId, filePath))
        }

        // --- encryptFile ---
        // A content:// source is copied into the app's private cache for the encryptor and deleted afterwards.
        AsyncFunction("encryptFile") { senderId: String, stickId: String, filePath: String, isSticky: Boolean, type: String ->
            withLocalCopy(filePath, type) { path -> jsonToMap(stickProtocol.encryptFile(senderId, stickId, path, isSticky)) }
        }

        // --- Vault: the file secret and the note text are sealed with the library's encryptData (backup format v2,
        // bound to the account and the purpose "vault"); stored as cipher ∥ salt, the salt's 44 base64 characters
        // last, as always. decryptData reads v2 and, for ciphers written before this version, v1.
        // --- encryptFileVault ---
        AsyncFunction("encryptFileVault") { filePath: String, type: String ->
            withLocalCopy(filePath, type) { path ->
                val response = stickProtocol.encryptBlob(path)
                val secret = response["secret"] ?: return@withLocalCopy null
                val sealed = stickProtocol.encryptData(secret.toByteArray(Charsets.UTF_8), VAULT_PURPOSE)
                val map = JSONObject()
                map.put("uri", response["uri"])
                map.put("cipher", (sealed["cipher"] ?: "") + (sealed["salt"] ?: ""))
                jsonToMap(map)
            }
        }

        // --- encryptTextVault ---
        AsyncFunction("encryptTextVault") { text: String ->
            val sealed = stickProtocol.encryptData(text.toByteArray(Charsets.UTF_8), VAULT_PURPOSE)
            (sealed["cipher"] ?: "") + (sealed["salt"] ?: "")
        }

        // --- decryptFileVault ---
        AsyncFunction("decryptFileVault") { filePath: String, cipher: String, size: Int, outputPath: String ->
            val secret = openVaultCipher(cipher) ?: return@AsyncFunction null
            stickProtocol.decryptBlob(filePath, String(secret, Charsets.UTF_8), outputPath, size.toLong())
        }

        // --- decryptTextVault ---
        AsyncFunction("decryptTextVault") { cipher: String ->
            openVaultCipher(cipher)?.let { String(it, Charsets.UTF_8) } ?: ""
        }

        // --- decryptFilePairwise ---
        AsyncFunction("decryptFilePairwise") { senderId: String, filePath: String, cipher: String, size: Int, outputPath: String ->
            stickProtocol.decryptFilePairwise(senderId, filePath, cipher, outputPath, size.toLong())
        }

        // --- decryptFile ---
        AsyncFunction("decryptFile") { senderId: String, stickId: String, filePath: String, cipher: String, size: Int, outputPath: String, isSticky: Boolean ->
            stickProtocol.decryptFile(senderId, stickId, filePath, cipher, outputPath, isSticky, size.toLong())
        }

        // --- refreshSignedPreKey ---
        AsyncFunction("refreshSignedPreKey") {
            val result = stickProtocol.refreshSignedPreKey(TimeUnit.DAYS.toMillis(30))
            result?.let { jsonToMap(it) }
        }

        // --- refreshIdentityKey ---
        AsyncFunction("refreshIdentityKey") {
            val result = stickProtocol.refreshIdentityKey(TimeUnit.DAYS.toMillis(30))
            result?.let { jsonToMap(it) }
        }
    }

    // --- Arguments: object and array arguments arrive as JSON text (src/StickProtocolModule.ts, toNative) ---
    // Expo's converter for untyped values rejects a null nested inside an array or object, and the server's bundles
    // carry such nulls (a chain's first entry has no signature, a sender key may name no PreKey). A JSON null is
    // dropped here, so a field the server sent as null reads as absent, which is how the library treats it.
    private fun parseObject(json: String): JSONObject = withoutNulls(JSONObject(json))

    private fun parseArray(json: String): JSONArray = withoutNulls(JSONArray(json))

    private fun withoutNulls(obj: JSONObject): JSONObject {
        for (key in obj.keys().asSequence().toList()) {
            when (val value = obj.opt(key)) {
                null, JSONObject.NULL -> obj.remove(key)
                is JSONObject -> withoutNulls(value)
                is JSONArray -> withoutNulls(value)
            }
        }
        return obj
    }

    private fun withoutNulls(array: JSONArray): JSONArray {
        for (i in 0 until array.length()) {
            when (val value = array.opt(i)) {
                is JSONObject -> withoutNulls(value)
                is JSONArray -> withoutNulls(value)
            }
        }
        return array
    }

    // --- Helper: Convert JSONObject to Map ---
    private fun jsonToMap(jsonObject: JSONObject): Map<String, Any?> {
        val map = mutableMapOf<String, Any?>()
        val keys = jsonObject.keys()
        while (keys.hasNext()) {
            val key = keys.next()
            val value = jsonObject.get(key)
            map[key] = when (value) {
                is JSONObject -> jsonToMap(value)
                is JSONArray -> jsonToList(value)
                JSONObject.NULL -> null
                else -> value
            }
        }
        return map
    }

    // --- Helper: Convert JSONArray to List ---
    private fun jsonToList(jsonArray: JSONArray): List<Any?> {
        val list = mutableListOf<Any?>()
        for (i in 0 until jsonArray.length()) {
            val value = jsonArray.get(i)
            list.add(when (value) {
                is JSONObject -> jsonToMap(value)
                is JSONArray -> jsonToList(value)
                JSONObject.NULL -> null
                else -> value
            })
        }
        return list
    }

    /** The purpose every Vault cipher (file secrets, previews, notes, the profile picture's own copy) is bound to. */
    private val VAULT_PURPOSE = "vault"

    /** A Vault row's cipher when it holds one: absent, null and empty are stored shapes that need no re-sealing. */
    private fun storedCipher(row: JSONObject, key: String): String? {
        if (!row.has(key) || row.isNull(key)) return null
        val value = row.opt(key) as? String ?: return null
        return value.ifEmpty { null }
    }

    /** Splits a stored Vault cipher (cipher ∥ 44-character salt) and opens it in whichever format it is in. */
    private fun openVaultCipher(stored: String): ByteArray? {
        if (stored.length <= 44) return null
        val cipher = stored.substring(0, stored.length - 44)
        val salt = stored.substring(stored.length - 44)
        return try { stickProtocol.decryptData(cipher, salt, VAULT_PURPOSE) } catch (e: Exception) { null }
    }

    // --- Helper: Re-seal a Vault cipher under the new password of the change in progress ---
    private fun reEncryptCipher(stored: String, currentPass: String, newPass: String): String {
        if (stored.length <= 44) throw IllegalArgumentException("vault cipher too short")
        val cipher = stored.substring(0, stored.length - 44)
        val salt = stored.substring(stored.length - 44)
        val sealed = stickProtocol.reEncryptData(cipher, salt, VAULT_PURPOSE, currentPass, newPass)
        return (sealed["cipher"] ?: "") + (sealed["salt"] ?: "")
    }

    /**
     * Runs `block` with a plain path for `filePath`: the path itself, or for a content:// URI a copy in the app's
     * private cache that is deleted when the block returns, however it returns.
     */
    private fun <T> withLocalCopy(filePath: String, type: String, block: (String) -> T): T {
        if (!filePath.startsWith("content://")) return block(filePath)
        val localFile = getLocalUri(context, filePath, type)
        try {
            return block(localFile.absolutePath)
        } finally {
            localFile.delete()
        }
    }

    fun copy(inputStream: InputStream, outputStream: OutputStream) {
      val buffer = ByteArray(8192)
      var read: Int
      while (inputStream.read(buffer).also { read = it } != -1) {
          outputStream.write(buffer, 0, read)
      }
    }

    // Copies the bytes behind a content:// URI into a cache file so the encryptor can read a plain path.
    // Must copy the real bytes for every media type: an earlier version substituted a 96x96 thumbnail for
    // videos, so the uploaded "video" was a tiny PNG and playback failed on the receiving side.
    // The copy goes to the app's private cache (not the external cache other apps can read) under a name of its
    // own, and withLocalCopy deletes it as soon as the encryptor is done with it.
    fun getLocalUri(context: android.content.Context, path: String, @Suppress("UNUSED_PARAMETER") type: String): File {
      val uri = Uri.parse(path)
      val dir = File(context.cacheDir, "stick-protocol").apply { mkdirs() }
      val file = File(dir, "${UUID.randomUUID()}-${uri.lastPathSegment?.substringAfterLast('/') ?: "media"}")
      val inputStream = context.contentResolver.openInputStream(uri)
          ?: throw Exception("Cannot open content URI: $path")
      inputStream.use { input -> FileOutputStream(file).use { output -> copy(input, output) } }
      return file
    }

}
