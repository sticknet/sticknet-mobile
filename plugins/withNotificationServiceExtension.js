const fs = require('fs');
const path = require('path');
const {withDangerousMod, withPodfile, withXcodeProject} = require('@expo/config-plugins');

/**
 * Restores the NotificationServiceExtension target that the pre-Expo project had.
 *
 * The server sends iOS pushes with the ciphertext as the body and mutable-content set; the
 * extension decrypts it on-device with the Stick Protocol library before iOS shows it.
 *
 *  - copies extensions/NotificationServiceExtension/NotificationService.swift into ios/, with a
 *    generated Info.plist and entitlements (app groups shared with the app)
 *  - nests a CocoaPods target inside the app target so it links the same pods (the StickProtocol library,
 *    YapDatabase, Alamofire, SimpleKeychain, SwiftyJSON), as the old Podfile did
 *  - adds the app-extension target to the Xcode project, embedded in the app
 */
const NAME = 'NotificationServiceExtension';
const SWIFT_FILE = 'NotificationService.swift';
const SOURCE_DIR = path.join(__dirname, '..', 'extensions', NAME);

const plist = (body) => `<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
${body}</dict>
</plist>
`;

// App Store requires the extension's version strings to match the app's, so use the literal values.
const infoPlist = (version, buildNumber) =>
    plist(`	<key>CFBundleDevelopmentRegion</key>
	<string>$(DEVELOPMENT_LANGUAGE)</string>
	<key>CFBundleDisplayName</key>
	<string>${NAME}</string>
	<key>CFBundleExecutable</key>
	<string>$(EXECUTABLE_NAME)</string>
	<key>CFBundleIdentifier</key>
	<string>$(PRODUCT_BUNDLE_IDENTIFIER)</string>
	<key>CFBundleInfoDictionaryVersion</key>
	<string>6.0</string>
	<key>CFBundleName</key>
	<string>$(PRODUCT_NAME)</string>
	<key>CFBundlePackageType</key>
	<string>$(PRODUCT_BUNDLE_PACKAGE_TYPE)</string>
	<key>CFBundleShortVersionString</key>
	<string>${version}</string>
	<key>CFBundleVersion</key>
	<string>${buildNumber}</string>
	<key>ITSAppUsesNonExemptEncryption</key>
	<false/>
	<key>NSExtension</key>
	<dict>
		<key>NSExtensionPointIdentifier</key>
		<string>com.apple.usernotifications.service</string>
		<key>NSExtensionPrincipalClass</key>
		<string>$(PRODUCT_MODULE_NAME).NotificationService</string>
	</dict>
`);

const entitlementsPlist = (groups) =>
    plist(`	<key>com.apple.security.application-groups</key>
	<array>
${groups.map((g) => `		<string>${g}</string>`).join('\n')}
	</array>
`);

function appGroups(config) {
    const groups = config.ios?.entitlements?.['com.apple.security.application-groups'];
    return Array.isArray(groups) && groups.length ? groups : [`group.${config.ios.bundleIdentifier}`];
}

// 1. Files on disk (ios/ is regenerated, so the Swift source lives in extensions/ and is copied in).
const withExtensionFiles = (config) =>
    withDangerousMod(config, [
        'ios',
        (config) => {
            const dest = path.join(config.modRequest.platformProjectRoot, NAME);
            fs.mkdirSync(dest, {recursive: true});
            fs.copyFileSync(path.join(SOURCE_DIR, SWIFT_FILE), path.join(dest, SWIFT_FILE));
            fs.writeFileSync(path.join(dest, `${NAME}-Info.plist`), infoPlist(config.version, config.ios.buildNumber));
            fs.writeFileSync(path.join(dest, `${NAME}.entitlements`), entitlementsPlist(appGroups(config)));
            return config;
        },
    ]);

// 2. Podfile: a nested target inherits the app's pods, including the local ExpoStickProtocol module and the library.
const EXTENSION_API_FIX = `
    # CocoaPods sets APPLICATION_EXTENSION_API_ONLY=YES on every pod the extension links, and several
    # React Native pods call UIApplication.sharedApplication, which then fails to compile. The extension
    # never executes that code, so build pods as the app did before (the pre-Expo Podfile did the same).
    installer.pods_project.targets.each do |t|
      t.build_configurations.each do |bc|
        bc.build_settings['APPLICATION_EXTENSION_API_ONLY'] = t.name == 'Sentry' ? 'YES' : 'NO'
      end
    end
`;

function applyToPodfile(contents) {
    if (contents.includes(`target '${NAME}'`)) {
        return contents.includes('APPLICATION_EXTENSION_API_ONLY')
            ? contents
            : contents.replace(/\n  post_install do \|installer\|\n/, `\n  post_install do |installer|\n${EXTENSION_API_FIX}`);
    }
    const nested = `
  # Notification Service Extension decrypts pushes with the same pods as the app (see
  # plugins/withNotificationServiceExtension.js). Nested so it inherits them.
  target '${NAME}' do
    inherit! :complete
  end
`;
    const anchor = /\n  post_install do \|installer\|/;
    if (!anchor.test(contents)) {
        throw new Error(`[${NAME}] could not find the app target's post_install block in the Podfile`);
    }
    return contents.replace(anchor, `${nested}\n  post_install do |installer|\n${EXTENSION_API_FIX}`);
}

const withExtensionPodfile = (config) =>
    withPodfile(config, (config) => {
        config.modResults.contents = applyToPodfile(config.modResults.contents);
        return config;
    });

// 3. Xcode project: the app-extension target, embedded in and depended on by the app target.
function applyToXcodeProject(proj, {bundleIdentifier, teamId, deploymentTarget, supportsTablet = false}) {
    const nativeTargets = proj.pbxNativeTargetSection();
    const exists = Object.values(nativeTargets).some((t) => t && (t.name === NAME || t.name === `"${NAME}"`));
    if (exists) return proj;

    // The xcode library assumes these sections exist when it adds a target dependency.
    const objects = proj.hash.project.objects;
    objects.PBXTargetDependency = objects.PBXTargetDependency || {};
    objects.PBXContainerItemProxy = objects.PBXContainerItemProxy || {};

    const target = proj.addTarget(NAME, 'app_extension', NAME, `${bundleIdentifier}.${NAME}`);

    // Group in the navigator, placed at the top level next to the app folder.
    const group = proj.addPbxGroup([], NAME, NAME);
    const mainGroup = proj.getFirstProject().firstProject.mainGroup;
    proj.addToPbxGroup(group.uuid, mainGroup);

    proj.addBuildPhase([], 'PBXSourcesBuildPhase', 'Sources', target.uuid);
    proj.addBuildPhase([], 'PBXFrameworksBuildPhase', 'Frameworks', target.uuid);
    proj.addBuildPhase([], 'PBXResourcesBuildPhase', 'Resources', target.uuid);
    proj.addSourceFile(SWIFT_FILE, {target: target.uuid}, group.uuid);
    proj.addFile(`${NAME}-Info.plist`, group.uuid);
    proj.addFile(`${NAME}.entitlements`, group.uuid);

    const configurations = proj.pbxXCBuildConfigurationSection();
    // Match the app target's minimum iOS version unless the config names one.
    const appTarget = Object.values(configurations).find(
        (c) => c?.buildSettings?.IPHONEOS_DEPLOYMENT_TARGET && c.buildSettings.PRODUCT_NAME !== `"${NAME}"`,
    );
    const minIOS = deploymentTarget || appTarget?.buildSettings.IPHONEOS_DEPLOYMENT_TARGET || '15.1';
    for (const key of Object.keys(configurations)) {
        const settings = configurations[key].buildSettings;
        if (!settings || settings.PRODUCT_NAME !== `"${NAME}"`) continue;
        Object.assign(settings, {
            CODE_SIGN_ENTITLEMENTS: `${NAME}/${NAME}.entitlements`,
            CODE_SIGN_STYLE: 'Automatic',
            DEVELOPMENT_TEAM: teamId,
            INFOPLIST_FILE: `${NAME}/${NAME}-Info.plist`,
            IPHONEOS_DEPLOYMENT_TARGET: minIOS,
            GENERATE_INFOPLIST_FILE: 'NO',
            PRODUCT_NAME: '"$(TARGET_NAME)"',
            SWIFT_VERSION: '5.0',
            SWIFT_EMIT_LOC_STRINGS: 'YES',
            TARGETED_DEVICE_FAMILY: supportsTablet ? '"1,2"' : '1', // follow the app
            MARKETING_VERSION: settings.MARKETING_VERSION || '1.0',
            CURRENT_PROJECT_VERSION: settings.CURRENT_PROJECT_VERSION || '1',
        });
        if (configurations[key].name === 'Debug') {
            settings.SWIFT_ACTIVE_COMPILATION_CONDITIONS = 'DEBUG';
            settings.SWIFT_OPTIMIZATION_LEVEL = '"-Onone"';
        } else {
            settings.SWIFT_OPTIMIZATION_LEVEL = '"-O"';
            settings.SWIFT_COMPILATION_MODE = 'wholemodule';
        }
    }

    const attributes = proj.getFirstProject().firstProject.attributes;
    attributes.TargetAttributes = attributes.TargetAttributes || {};
    attributes.TargetAttributes[target.uuid] = {DevelopmentTeam: teamId, ProvisioningStyle: 'Automatic'};
    return proj;
}

const withExtensionTarget = (config) =>
    withXcodeProject(config, (config) => {
        applyToXcodeProject(config.modResults, {
            bundleIdentifier: config.ios.bundleIdentifier,
            teamId: config.ios.appleTeamId,
            deploymentTarget: readDeploymentTarget(config),
            supportsTablet: !!config.ios?.supportsTablet,
        });
        return config;
    });

function readDeploymentTarget(config) {
    const buildProps = (config.plugins || []).find((p) => Array.isArray(p) && p[0] === 'expo-build-properties');
    return buildProps?.[1]?.ios?.deploymentTarget; // undefined: inherit the app target's value
}

module.exports = (config) => withExtensionTarget(withExtensionPodfile(withExtensionFiles(config)));
module.exports.applyToXcodeProject = applyToXcodeProject;
module.exports.applyToPodfile = applyToPodfile;
