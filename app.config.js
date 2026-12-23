const IS_DEBUG = process.env.APP_VARIANT === 'debug';

export default ({config}) => ({
    ...config,
    name: IS_DEBUG ? 'Sticknet Debug' : 'Sticknet',
    slug: 'Sticknet',
    version: '6.1.0',
    orientation: 'portrait',
    icon: IS_DEBUG ? './assets/images/icon_debug.png' : './assets/images/icon.png',
    scheme: 'sticknet',
    userInterfaceStyle: 'automatic',
    ios: {
        buildNumber: '65',
        // iPhone only, as every pre-Expo release was. iPad support would need 13" iPad screenshots and iPad review.
        supportsTablet: false,
        bundleIdentifier: IS_DEBUG ? 'com.stiiick.debug' : 'com.stiiick',
        appleTeamId: '88J4C462WP',
        googleServicesFile: IS_DEBUG
            ? './firebase/ios/GoogleService-Info-Debug.plist'
            : './firebase/ios/GoogleService-Info-Release.plist',
        entitlements: {
            // Required for APNs registration; without it iOS issues no device token, so FCM never gets one either.
            // Xcode swaps 'development' for 'production' when exporting App Store / ad hoc builds.
            'aps-environment': 'development',
            'com.apple.security.application-groups': ['group.com.stiiick', 'group.com.stiiick.debug'],
        },
        infoPlist: {
            UIDesignRequiresCompatibility: true,
            CFBundleURLTypes: [
                {
                    CFBundleURLSchemes: [
                        'fb879537875813671',
                        'com.googleusercontent.apps.349572123590-55c7qap2u183hnredovieejief7igmb4',
                        'com.googleusercontent.apps.349572123590-qk9ceqqdmbh12i462124gti98n2jof9t',
                    ],
                },
                {
                    CFBundleTypeRole: 'Editor',
                    CFBundleURLName: 'Bundle ID',
                    CFBundleURLSchemes: ['com.stiiick', 'com.stiiick.debug'],
                },
            ],
            LSApplicationQueriesSchemes: [
                'fbapi',
                'fb-messenger-share-api',
                'fbauth2',
                'fbshareextension',
                'metamask',
                'trust',
                'safe',
                'rainbow',
                'uniswap',
                'cbwallet',
            ],
            FirebaseDynamicLinksCustomDomains: [
                'https://group-invitation.sticknet.org',
                'https://invite.sticknet.org',
                'https://download.sticknet.org',
            ],
            ITSAppUsesNonExemptEncryption: false,
            NSCameraUsageDescription: 'Allow access to the Camera to capture photos',
            NSContactsUsageDescription:
                'Sticknet uses your contacts to find users you know. We do not store your contacts on the server.',
            NSMicrophoneUsageDescription: 'Access to microphone is needed to record audio.',
            NSPhotoLibraryUsageDescription: 'To share photos, access to your photo gallery is required.',
            UIBackgroundModes: ['fetch', 'remote-notification'],
            CADisableMinimumFrameDurationOnPhone: true,
            UIAppFonts: [
                'GreatVibes-Regular.ttf',
                'Handlee-Regular.ttf',
                'Vibes.ttf',
                'Vibes-Regular.ttf',
                'Sticknet.ttf',
                'SirinStencil-Regular.ttf',
                'PTSerif-Regular.ttf',
                'AntDesign.ttf',
                'Entypo.ttf',
                'EvilIcons.ttf',
                'Feather.ttf',
                'FontAwesome.ttf',
                'FontAwesome5_Brands.ttf',
                'FontAwesome5_Regular.ttf',
                'FontAwesome5_Solid.ttf',
                'FontAwesome6_Brands.ttf',
                'FontAwesome6_Regular.ttf',
                'FontAwesome6_Solid.ttf',
                'FontAwesome6Pro_Regular.ttf',
                'FontAwesome6_Pro_Thin.ttf',
                'FontAwesome6_Pro_Light.ttf',
                'FontAwesome6_Pro_Solid.ttf',
                'Foundation.ttf',
                'Ionicons.ttf',
                'MaterialIcons.ttf',
                'MaterialCommunityIcons.ttf',
                'SimpleLineIcons.ttf',
                'Octicons.ttf',
                'Zocial.ttf',
                'Fontisto.ttf',
            ],
        },
    },
    android: {
        // The UI is hard-coded light; following the system theme on Android made dark-mode defaults leak in
        // (white text in inputs, dark dialogs). The pre-Expo project used Theme.AppCompat.Light for this reason.
        userInterfaceStyle: 'light',
        versionCode: 95,
        adaptiveIcon: {
            foregroundImage: './assets/images/icon.png',
            backgroundColor: '#000000'
        },
        icon: IS_DEBUG ? './assets/images/icon_debug.png' : './assets/images/icon.png',
        permissions: [
            'android.permission.INTERNET',
            'android.permission.WRITE_EXTERNAL_STORAGE',
            'android.permission.RECEIVE_BOOT_COMPLETED',
            'android.permission.READ_CONTACTS',
            'android.permission.VIBRATE',
            'android.permission.RECORD_AUDIO',
            'android.permission.WAKE_LOCK',
            'android.permission.READ_EXTERNAL_STORAGE',
            'android.permission.READ_MEDIA_IMAGES',
            'android.permission.READ_MEDIA_VIDEO',
            'android.permission.CAMERA',
            'android.permission.ACCESS_NETWORK_STATE',
            'com.android.vending.BILLING',
            'android.permission.POST_NOTIFICATIONS',
            'android.permission.SCHEDULE_EXACT_ALARM',
        ],
        softwareKeyboardLayoutMode: 'resize',
        predictiveBackGestureEnabled: false,
        package: IS_DEBUG ? 'com.stiiick.debug' : 'com.stiiick',
        googleServicesFile: './firebase/android/google-services.json',
        blockedPermissions: ['com.google.android.gms.permission.AD_ID'],
        intentFilters: [
            {
                action: 'VIEW',
                autoVerify: true,
                data: [
                    {scheme: 'https', host: 'invite.sticknet.org'},
                    {scheme: 'https', host: 'group-invitation.sticknet.org'},
                    {scheme: 'https', host: 'app.sticknet.org'},
                ],
                category: ['BROWSABLE', 'DEFAULT'],
            },
        ],
    },
    web: {
        output: 'single',
        favicon: './assets/images/favicon.png',
    },
    plugins: [
        'expo-status-bar',
        'expo-web-browser',
        './plugins/withCustomPods.js',
        './plugins/withAppDelegate.js',
        './plugins/withAndroidManifest.js',
        './plugins/withNetworkSecurityConfig.js',
        './plugins/withAppBuildGradle.js',
        './plugins/withCopyFonts.js',
        './plugins/withKeystoreFiles.js',
        './plugins/withStripBitcode.js',
        './plugins/withGradleProperties.js',
        './plugins/withNotificationServiceExtension.js',
        './plugins/withShareExtension.js',
        './plugins/withXcodeEnvLocal.js',
        // "./plugins/withLocalStickProtocol.js",
        [
            'expo-splash-screen',
            {
                image: './assets/images/splash-icon.png',
                imageWidth: 100,
                resizeMode: 'contain',
                backgroundColor: '#000000',
            },
        ],
        '@react-native-community/datetimepicker',
        '@react-native-firebase/app',
        '@react-native-firebase/auth',
        '@react-native-firebase/crashlytics',
        '@react-native-firebase/messaging',
        [
            'expo-build-properties',
            {
                ios: {
                    useFrameworks: 'static',
                    forceStaticLinking: ['RNFBApp', 'RNFBAuth', 'RNFBCrashlytics', 'RNFBMessaging'],
                },
                android: {
                    // The pre-Expo project never minified. Turning R8 on broke stick-protocol, SQLCipher and Glide on the
                    // login path alone, so it stays off. The rules below are kept so it can be re-enabled deliberately.
                    enableMinifyInReleaseBuilds: false,
                    // stick-protocol AAR: it references annotation classes it does not ship (R8 missing-class error), and it
                    // seals keys/passwords with Jackson via reflection on field names, so R8 renaming breaks login/registration.
                    extraProguardRules: [
                        '-dontwarn com.stiiick.stickprotocol.keychain.Keychain$AccessControl',
                        '-dontwarn com.stiiick.stickprotocol.keychain.Keychain$Rules',
                        '-keep class com.stiiick.stickprotocol.** { *; }',
                        '-keep class com.fasterxml.jackson.** { *; }',
                        '-dontwarn com.fasterxml.jackson.**',
                        '-keepattributes *Annotation*,Signature,InnerClasses,EnclosingMethod',
                        // Its native deps (SQLCipher, org.signal argon2, argon2kt) look up Java classes and fields by name from
                        // JNI_OnLoad and also ship no consumer rules: a renamed field aborts the process on first DB open.
                        '-keep class net.sqlcipher.** { *; }',
                        '-keep class org.signal.argon2.** { *; }',
                        '-keep class com.lambdapioneer.argon2kt.** { *; }',
                        '-keep class org.whispersystems.** { *; }',
                        '-keep class * extends com.google.protobuf.GeneratedMessageLite { *; }',
                        // react-native-fast-image: Glide instantiates its OkHttp module by reflection from the manifest.
                        '-keep public class com.dylanvann.fastimage.** { *; }',
                        '-keep public class * implements com.bumptech.glide.module.GlideModule',
                        '-keep public class * extends com.bumptech.glide.module.AppGlideModule',
                        '-keep public enum com.bumptech.glide.load.ImageHeaderParser$** { **[] $VALUES; public *; }',
                    ].join('\n'),
                },
            },
        ],
        [
            'expo-font',
            {
                fonts: [
                    './assets/fonts/Sticknet.ttf',
                    './assets/fonts/Sticknet_new.ttf',
                    './assets/fonts/SirinStencil-Regular.ttf',
                ],
            },
        ],
        [
            'react-native-permissions',
            {
                iosPermissions: ['Camera', 'Microphone', 'PhotoLibrary', 'Notifications'],
            },
        ],
    ],
    experiments: {
        reactCompiler: true,
    },
});
