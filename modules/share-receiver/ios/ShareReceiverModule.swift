import ExpoModulesCore

/// The ShareExtension writes the picked items as JSON into the app group's shared UserDefaults; the app
/// reads and clears them on foreground (checkShareExtension in src/screens/Home/HomeScreen/utils.tsx).
public class ShareReceiverModule: Module {
  private let key = "ShareExtension"

  private var sharedDefaults: UserDefaults? {
    guard let bundleId = Bundle.main.bundleIdentifier else { return nil }
    return UserDefaults(suiteName: "group." + bundleId)
  }

  public func definition() -> ModuleDefinition {
    Name("ShareReceiver")

    AsyncFunction("readSharedItems") { () -> String? in
      self.sharedDefaults?.string(forKey: self.key)
    }

    AsyncFunction("clearSharedItems") {
      self.sharedDefaults?.removeObject(forKey: self.key)
    }
  }
}
