const fs = require('fs');
const path = require('path');
const {withDangerousMod, withXcodeProject} = require('@expo/config-plugins');

/**
 * Restores the iOS ShareExtension target that the pre-Expo project had (share sheet entry that lets the user
 * send photos/videos/files from other apps to a chat or to the vault).
 *
 *  - copies extensions/ShareExtension/* (Swift, xibs, storyboard) into ios/ShareExtension with a generated
 *    Info.plist and entitlements (app groups shared with the app)
 *  - links no pods: it hands items over through the app group's UserDefaults, read by modules/share-receiver
 *  - adds the app-extension Xcode target, embedded in the app
 *
 * The extension writes the picked items into the app group's UserDefaults and opens "<bundle id>://share"; the
 * app reads them in checkShareExtension (src/screens/Home/HomeScreen/utils.tsx).
 */
const NAME = 'ShareExtension';
const SOURCE_DIR = path.join(__dirname, '..', 'extensions', NAME);

const plist = (body) => `<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
${body}</dict>
</plist>
`;

const infoPlist = (version, buildNumber) =>
    plist(`	<key>CFBundleDevelopmentRegion</key>
	<string>$(DEVELOPMENT_LANGUAGE)</string>
	<key>CFBundleDisplayName</key>
	<string>Sticknet</string>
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
	<key>CADisableMinimumFrameDurationOnPhone</key>
	<true/>
	<key>ITSAppUsesNonExemptEncryption</key>
	<false/>
	<key>NSExtension</key>
	<dict>
		<key>NSExtensionAttributes</key>
		<dict>
			<key>NSExtensionActivationRule</key>
			<dict>
				<key>NSExtensionActivationSupportsImageWithMaxCount</key>
				<integer>50</integer>
				<key>NSExtensionActivationSupportsFileWithMaxCount</key>
				<integer>50</integer>
				<key>NSExtensionActivationSupportsMovieWithMaxCount</key>
				<integer>10</integer>
			</dict>
		</dict>
		<key>NSExtensionMainStoryboard</key>
		<string>MainInterface</string>
		<key>NSExtensionPointIdentifier</key>
		<string>com.apple.share-services</string>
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

function sourceFiles() {
    return fs.readdirSync(SOURCE_DIR).filter((f) => /\.(swift|xib|storyboard)$/.test(f));
}

// 1. Files on disk.
const withExtensionFiles = (config) =>
    withDangerousMod(config, [
        'ios',
        (config) => {
            const dest = path.join(config.modRequest.platformProjectRoot, NAME);
            fs.mkdirSync(dest, {recursive: true});
            for (const f of sourceFiles()) fs.copyFileSync(path.join(SOURCE_DIR, f), path.join(dest, f));
            fs.writeFileSync(path.join(dest, `${NAME}-Info.plist`), infoPlist(config.version, config.ios.buildNumber));
            fs.writeFileSync(path.join(dest, `${NAME}.entitlements`), entitlementsPlist(appGroups(config)));
            return config;
        },
    ]);

// 2. Xcode project.
function applyToXcodeProject(proj, {bundleIdentifier, teamId, deploymentTarget, files = sourceFiles(), supportsTablet = false}) {
    const nativeTargets = proj.pbxNativeTargetSection();
    const exists = Object.values(nativeTargets).some((t) => t && (t.name === NAME || t.name === `"${NAME}"`));
    if (exists) return proj;

    const objects = proj.hash.project.objects;
    objects.PBXTargetDependency = objects.PBXTargetDependency || {};
    objects.PBXContainerItemProxy = objects.PBXContainerItemProxy || {};

    const target = proj.addTarget(NAME, 'app_extension', NAME, `${bundleIdentifier}.${NAME}`);

    const group = proj.addPbxGroup([], NAME, NAME);
    const mainGroup = proj.getFirstProject().firstProject.mainGroup;
    proj.addToPbxGroup(group.uuid, mainGroup);

    proj.addBuildPhase([], 'PBXSourcesBuildPhase', 'Sources', target.uuid);
    proj.addBuildPhase([], 'PBXFrameworksBuildPhase', 'Frameworks', target.uuid);
    proj.addBuildPhase([], 'PBXResourcesBuildPhase', 'Resources', target.uuid);
    for (const f of files) {
        if (f.endsWith('.swift')) proj.addSourceFile(f, {target: target.uuid}, group.uuid);
        else proj.addResourceFile(f, {target: target.uuid}, group.uuid);
    }
    proj.addFile(`${NAME}-Info.plist`, group.uuid);
    proj.addFile(`${NAME}.entitlements`, group.uuid);

    const configurations = proj.pbxXCBuildConfigurationSection();
    const appTarget = Object.values(configurations).find(
        (c) => c?.buildSettings?.IPHONEOS_DEPLOYMENT_TARGET && c.buildSettings.PRODUCT_NAME !== `"${NAME}"`,
    );
    const minIOS = deploymentTarget || appTarget?.buildSettings.IPHONEOS_DEPLOYMENT_TARGET || '15.1';
    for (const key of Object.keys(configurations)) {
        const settings = configurations[key].buildSettings;
        if (!settings || settings.PRODUCT_NAME !== `"${NAME}"`) continue;
        Object.assign(settings, {
            APPLICATION_EXTENSION_API_ONLY: 'YES', // Xcode refuses to build an extension target without it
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
        const buildProps = (config.plugins || []).find((p) => Array.isArray(p) && p[0] === 'expo-build-properties');
        applyToXcodeProject(config.modResults, {
            bundleIdentifier: config.ios.bundleIdentifier,
            teamId: config.ios.appleTeamId,
            deploymentTarget: buildProps?.[1]?.ios?.deploymentTarget,
            supportsTablet: !!config.ios?.supportsTablet,
        });
        return config;
    });

module.exports = (config) => withExtensionTarget(withExtensionFiles(config));
module.exports.applyToXcodeProject = applyToXcodeProject;
