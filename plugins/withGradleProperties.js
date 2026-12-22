const { withGradleProperties } = require('@expo/config-plugins');

// R8 on this app (RN 0.88, Firebase, Reown, stick-protocol) runs out of the 2 GiB heap that the
// prebuild template gives the Gradle daemon. Only prebuild writes android/gradle.properties, so set it here.
const JVM_ARGS = '-Xmx6144m -XX:MaxMetaspaceSize=2048m -Dfile.encoding=UTF-8';

module.exports = (config) => {
    return withGradleProperties(config, (config) => {
        const props = config.modResults.filter(
            (item) => !(item.type === 'property' && item.key === 'org.gradle.jvmargs'),
        );
        props.push({ type: 'property', key: 'org.gradle.jvmargs', value: JVM_ARGS });
        config.modResults = props;
        return config;
    });
};
