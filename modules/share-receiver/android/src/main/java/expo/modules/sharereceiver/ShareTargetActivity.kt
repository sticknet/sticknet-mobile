package expo.modules.sharereceiver

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.os.Bundle
import android.provider.MediaStore
import android.provider.OpenableColumns
import android.util.Log
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.io.FileOutputStream

/**
 * Android counterpart of the iOS ShareExtension: an invisible share-sheet target. Copies the shared files
 * into the app's cache (the temporary read grant on the content URIs ends with this activity), stores a
 * payload the app understands, then brings the app forward. Port of the pre-Expo SendMessage/Vault activities.
 */
abstract class ShareTargetActivity : Activity() {
  abstract val shareContext: String

  override fun onCreate(savedInstanceState: Bundle?) {
    super.onCreate(savedInstanceState)
    try {
      val uris = incomingUris()
      if (uris.isNotEmpty()) {
        val assets = JSONArray()
        uris.forEach { uri -> mediaInfo(uri)?.let { assets.put(it) } }
        val payload = JSONObject().put("context", shareContext).put("assets", assets)
        SharePayloadStore.put(applicationContext, SharePayloadStore.KEY, payload.toString())
        packageManager.getLaunchIntentForPackage(packageName)?.let { launch ->
          launch.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
          startActivity(launch)
        }
      }
    } catch (e: Exception) {
      Log.e("ShareTargetActivity", "Could not hand shared items to the app", e)
    }
    finish()
  }

  private fun incomingUris(): List<Uri> {
    val type = intent.type ?: return emptyList()
    if (type.startsWith("text/")) return emptyList()
    @Suppress("DEPRECATION")
    return when (intent.action) {
      Intent.ACTION_SEND -> listOfNotNull(intent.getParcelableExtra(Intent.EXTRA_STREAM) as? Uri)
      Intent.ACTION_SEND_MULTIPLE -> intent.getParcelableArrayListExtra<Uri>(Intent.EXTRA_STREAM) ?: emptyList()
      else -> emptyList()
    }
  }

  private fun mediaInfo(uri: Uri): JSONObject? {
    val resolver = contentResolver
    var name: String? = null
    var duration = 0
    var timestamp = 0L
    val projection = arrayOf(
      OpenableColumns.DISPLAY_NAME,
      MediaStore.MediaColumns.DURATION,
      MediaStore.MediaColumns.DATE_ADDED,
    )
    try {
      resolver.query(uri, projection, null, null, null)?.use { cursor ->
        if (cursor.moveToFirst()) {
          cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME).takeIf { it >= 0 }?.let { name = cursor.getString(it) }
          cursor.getColumnIndex(MediaStore.MediaColumns.DURATION).takeIf { it >= 0 }?.let { duration = cursor.getInt(it) }
          cursor.getColumnIndex(MediaStore.MediaColumns.DATE_ADDED).takeIf { it >= 0 }?.let { timestamp = cursor.getLong(it) }
        }
      }
    } catch (e: Exception) {
      Log.w("ShareTargetActivity", "No metadata for $uri", e)
    }
    val fileName = name ?: uri.lastPathSegment?.substringAfterLast('/') ?: "shared-${System.currentTimeMillis()}"
    val mimeType = resolver.getType(uri) ?: intent.type ?: "application/octet-stream"
    val localUri = copyToCache(uri, fileName) ?: return null
    return JSONObject()
      .put("uri", localUri)
      .put("name", fileName)
      .put("type", mimeType)
      .put("duration", duration)
      .put("timestamp", timestamp)
  }

  private fun copyToCache(uri: Uri, fileName: String): String? {
    val dir = File(externalCacheDir ?: cacheDir, "shared").apply { mkdirs() }
    val file = File(dir, fileName.replace('/', '_'))
    return try {
      contentResolver.openInputStream(uri)?.use { input ->
        FileOutputStream(file).use { output -> input.copyTo(output) }
      } ?: return null
      Uri.fromFile(file).toString()
    } catch (e: Exception) {
      Log.e("ShareTargetActivity", "Could not copy $uri", e)
      null
    }
  }
}

class ShareToChatActivity : ShareTargetActivity() {
  override val shareContext = "chat"
}

class ShareToVaultActivity : ShareTargetActivity() {
  override val shareContext = "vault"
}
