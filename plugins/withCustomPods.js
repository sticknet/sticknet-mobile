const {withPodfile} = require('@expo/config-plugins');

module.exports = (config) => {
    return withPodfile(config, (config) => {
        // These are the lines that get lost during --clean
        const gitPods = `
  pod 'YapDatabase/SQLCipher', :git => 'https://github.com/signalapp/YapDatabase.git', branch: 'signal-release', :modular_headers => true
  pod 'GRKOpenSSLFramework', :git => 'https://github.com/signalapp/GRKOpenSSLFramework', :branch => 'mkirk/1.0.2t'
    `;

        // Inject them into the regenerated Podfile
        if (!config.modResults.contents.includes('YapDatabase/SQLCipher')) {
            config.modResults.contents = config.modResults.contents.replace(
                /use_expo_modules!/g,
                `use_expo_modules!\n${gitPods}`,
            );
        }


        // Xcode 27 refuses pods whose deployment target is below 15.0 (several
        // transitive pods still declare 9.0-13.4). Raise them to the app minimum.
        const minTargetFix = `
    min_ios = podfile_properties['ios.deploymentTarget'] || '15.1'
    installer.pods_project.targets.each do |t|
      t.build_configurations.each do |bc|
        cur = bc.build_settings['IPHONEOS_DEPLOYMENT_TARGET']
        if cur.nil? || Gem::Version.new(cur.to_s) < Gem::Version.new(min_ios)
          bc.build_settings['IPHONEOS_DEPLOYMENT_TARGET'] = min_ios
        endreb
      end
    end

    # YapDatabase (signal fork) imports <netinet6/in6.h>, which Xcode 27 treats as a
    # private module header. <netinet/in.h> already includes it, so drop the line.
    yap_reach = File.join(installer.sandbox.root, 'YapDatabase/YapDatabase/Extensions/ActionManager/Utilities/YapReachability.m')
    if File.exist?(yap_reach)
      src = File.read(yap_reach)
      patched = src.gsub(/^#import <netinet6\\/in6\\.h>\\n/, '')
      File.chmod(0644, yap_reach)
      File.write(yap_reach, patched) if patched != src
    end
`;
        if (!config.modResults.contents.includes("IPHONEOS_DEPLOYMENT_TARGET")) {
            config.modResults.contents = config.modResults.contents.replace(
                /(react_native_post_install\([\s\S]*?\n\s*\)\n)/,
                `$1${minTargetFix}`,
            );
        }

        return config;
    });
};
