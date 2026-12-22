package expo.modules.sharereceiver

import android.content.Context

/**
 * Hand-off between the share-target activities and the app: the activity stores the picked items as JSON,
 * the app reads and clears it on foreground (ShareReceiver.readSharedItems / clearSharedItems).
 */
object SharePayloadStore {
  private const val PREFS = "sticknet_share_extension"
  const val KEY = "ShareExtension"

  fun put(context: Context, key: String, value: String) {
    context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit().putString(key, value).apply()
  }

  fun get(context: Context, key: String): String? =
    context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).getString(key, null)

  fun remove(context: Context, key: String) {
    context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit().remove(key).apply()
  }
}
