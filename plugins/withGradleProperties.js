const { withGradleProperties } = require('@expo/config-plugins');

// R8 on this app (RN 0.88, Firebase, Reown, stick-protocol) runs out of the 2 GiB heap that the
// prebuild template gives the Gradle daemon. Only prebuild writes android/gradle.properties, so set it here.
const JVM_ARGS = '-Xmx6144m -XX:MaxMetaspaceSize=2048m -Dfile.encoding=UTF-8';

// Ship only ARM ABIs. Google Play requires 16 KB page-size support for apps targeting Android 15+, and the
// x86_64 builds of libconceal.so (Facebook Conceal 1.1.3 via @sticknet/react-native-keychain, unmaintained)
// and libargon2.so (org.signal:argon2 13.1 via stick-protocol) are still 4 KB aligned. Their arm64 builds are
// fine. The RN Gradle plugin turns this list into ndk.abiFilters, which also filters prebuilt AAR libraries.
// Override per build with ./gradlew <task> -PreactNativeArchitectures=x86_64 for an Intel emulator.
const ARCHITECTURES = 'armeabi-v7a,arm64-v8a';
const OVERRIDES = { 'org.gradle.jvmargs': JVM_ARGS, reactNativeArchitectures: ARCHITECTURES };

module.exports = (config) => {
    return withGradleProperties(config, (config) => {
        const props = config.modResults.filter((item) => !(item.type === 'property' && item.key in OVERRIDES));
        for (const [key, value] of Object.entries(OVERRIDES)) props.push({ type: 'property', key, value });
        config.modResults = props;
        return config;
    });
};
