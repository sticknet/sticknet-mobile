const fs = require('fs');
const path = require('path');
const {withAppDelegate, withDangerousMod} = require('@expo/config-plugins');

/**
 * Customises the prebuild-generated AppDelegate.swift (Expo SDK 58 template):
 *  - sets up the YapDatabase / StickProtocol database at launch
 *  - wires RNCPushNotificationIOS into the UIApplicationDelegate push callbacks
 *  - makes AppDelegate the UNUserNotificationCenter delegate
 *
 * Under the iOS 27 scene-based life cycle the window and React Native are
 * started by SceneDelegate, so nothing here touches the window. Remote
 * notification registration callbacks remain app-level, which is why they
 * still live on AppDelegate. ExpoAppDelegate already declares them as `open`,
 * so they must be overridden and call super so Expo subscribers keep working.
 */
const PUSH_HEADER_IMPORT = '#import <RNCPushNotificationIOS/RNCPushNotificationIOS.h>';

/**
 * RNCPushNotificationIOS is built as a static library (Expo SDK 58 disables frameworks for
 * React Native pods), so it has no Swift module to `import`. Expose it to AppDelegate.swift
 * through the project's bridging header instead.
 */
const withPushBridgingHeader = (config) =>
    withDangerousMod(config, [
        'ios',
        async (config) => {
            const {projectRoot, projectName} = config.modRequest;
            const header = path.join(projectRoot, 'ios', projectName, `${projectName}-Bridging-Header.h`);
            if (!fs.existsSync(header)) {
                throw new Error(`withAppDelegate: bridging header not found at ${header}`);
            }
            const current = fs.readFileSync(header, 'utf8');
            if (!current.includes(PUSH_HEADER_IMPORT)) {
                fs.writeFileSync(header, `${current.trimEnd()}\n\n${PUSH_HEADER_IMPORT}\n`);
            }
            return config;
        },
    ]);

module.exports = (config) => {
    config = withPushBridgingHeader(config);
    return withAppDelegate(config, (config) => {
        let contents = config.modResults.contents;

        // Imports. The template uses `internal import Expo`, so match the line loosely.
        if (!contents.includes('import YapDatabase')) {
            contents = contents.replace(
                /^((?:internal |public )?import Expo)$/m,
                '$1\ninternal import YapDatabase\ninternal import StickProtocol\ninternal import UserNotifications',
            );
        }

        // Conform to UNUserNotificationCenterDelegate (ExpoAppDelegate does not).
        if (!contents.includes('UNUserNotificationCenterDelegate')) {
            contents = contents.replace(
                /class AppDelegate: ExpoAppDelegate/,
                'class AppDelegate: ExpoAppDelegate, UNUserNotificationCenterDelegate',
            );
        }

        // Firebase must be configured before React Native starts. @react-native-firebase's own
        // plugin looks for `factory.startReactNative(` in AppDelegate, which the SDK 58 scene
        // template no longer has, so it skips; it also skips if `FirebaseApp.configure()` is
        // already present, so adding it here never produces a duplicate.
        if (!contents.includes('import FirebaseCore')) {
            contents = contents.replace(/^(internal import UserNotifications)$/m, '$1\ninternal import FirebaseCore');
        }
        const firebaseLine = contents.includes('FirebaseApp.configure()') ? '' : `$1FirebaseApp.configure()`;

        // Database setup + notification delegate, right before didFinishLaunching returns.
        if (!contents.includes('DatabaseManager.shared')) {
            contents = contents.replace(
                /(\n[ \t]*)return super\.application\(application, didFinishLaunchingWithOptions: launchOptions\)/,
                firebaseLine +
                    `$1let database = DatabaseSetup.setupDatabase(withBundleId: Bundle.main.bundleIdentifier!)` +
                    `$1DatabaseManager.shared.setDatabase(database)` +
                    `$1UNUserNotificationCenter.current().delegate = self` +
                    `$1return super.application(application, didFinishLaunchingWithOptions: launchOptions)`,
            );
        }

        // Push notification handlers. These must go inside the AppDelegate class, i.e.
        // before the brace that closes it, which is the one preceding `class ReactNativeDelegate`.
        if (!contents.includes('didRegisterForRemoteNotificationsWithDeviceToken')) {
            const notificationMethods = `

  // MARK: - Push Notifications (RNCPushNotificationIOS)
  public override func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
    super.application(application, didRegisterForRemoteNotificationsWithDeviceToken: deviceToken)
    RNCPushNotificationIOS.didRegisterForRemoteNotifications(withDeviceToken: deviceToken)
  }

  public override func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
    super.application(application, didFailToRegisterForRemoteNotificationsWithError: error)
    RNCPushNotificationIOS.didFailToRegisterForRemoteNotificationsWithError(error)
  }

  public override func application(
    _ application: UIApplication,
    didReceiveRemoteNotification userInfo: [AnyHashable: Any],
    fetchCompletionHandler completionHandler: @escaping (UIBackgroundFetchResult) -> Void
  ) {
    RNCPushNotificationIOS.didReceiveRemoteNotification(userInfo, fetchCompletionHandler: completionHandler)
  }

  public func userNotificationCenter(
    _ center: UNUserNotificationCenter,
    didReceive response: UNNotificationResponse,
    withCompletionHandler completionHandler: @escaping () -> Void
  ) {
    RNCPushNotificationIOS.didReceive(response)
    completionHandler()
  }

  public func userNotificationCenter(
    _ center: UNUserNotificationCenter,
    willPresent notification: UNNotification,
    withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
  ) {
    completionHandler([.sound, .banner, .list, .badge])
  }
`;
            const marker = /\n\}\s*\n(class ReactNativeDelegate)/;
            if (!marker.test(contents)) {
                throw new Error('withAppDelegate: could not find the end of the AppDelegate class in AppDelegate.swift');
            }
            contents = contents.replace(marker, `${notificationMethods}}\n\n$1`);
        }

        config.modResults.contents = contents;
        return config;
    });
};
