const fs = require('fs');
const path = require('path');
const {withDangerousMod} = require('@expo/config-plugins');

/**
 * Writes ios/.xcode.env.local so Xcode build phases can find Node.
 *
 * Xcode does not inherit the shell PATH. React Native's scripts read NODE_BINARY
 * from this file, but some steps (e.g. expo-constants generating the embedded
 * app config) spawn plain `node`, so Node's directory must also be on PATH.
 * The file is machine-specific and git-ignored; it is regenerated on every prebuild
 * from the Node binary that ran prebuild.
 */
module.exports = (config) =>
    withDangerousMod(config, [
        'ios',
        async (config) => {
            const nodeDir = path.dirname(process.execPath);
            const file = path.join(config.modRequest.platformProjectRoot, '.xcode.env.local');
            fs.writeFileSync(
                file,
                [
                    `export NODE_BINARY=${process.execPath}`,
                    '# Xcode does not inherit the shell PATH; scripts that spawn plain `node` need this.',
                    `export PATH="${nodeDir}:$PATH"`,
                    '',
                ].join('\n'),
            );
            return config;
        },
    ]);
