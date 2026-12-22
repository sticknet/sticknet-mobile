package expo.modules.sharereceiver

import expo.modules.kotlin.modules.Module
import expo.modules.kotlin.modules.ModuleDefinition

/** Reads/clears the payload stored by ShareTargetActivity. See checkShareExtension in the app. */
class ShareReceiverModule : Module() {
  private val context get() = appContext.reactContext ?: throw Exception("React context not available")

  override fun definition() = ModuleDefinition {
    Name("ShareReceiver")

    AsyncFunction("readSharedItems") {
      SharePayloadStore.get(context, SharePayloadStore.KEY)
    }

    AsyncFunction("clearSharedItems") {
      SharePayloadStore.remove(context, SharePayloadStore.KEY)
    }
  }
}
