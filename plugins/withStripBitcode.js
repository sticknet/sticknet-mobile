const { withXcodeProject } = require('@expo/config-plugins');

module.exports = (config) => {
    return withXcodeProject(config, (config) => {
        const xcodeProject = config.modResults;
        const target = xcodeProject.getFirstTarget().uuid;

        const stripCodeScript = `set -e
# Strip bitcode from embedded (prebuilt) frameworks such as openssl; App Store Connect rejects bitcode.
STRIP="$(xcrun -f bitcode_strip 2>/dev/null || true)"
[ -n "$STRIP" ] || exit 0
DIR="\${TARGET_BUILD_DIR}/\${FRAMEWORKS_FOLDER_PATH}"
[ -d "$DIR" ] || exit 0
for FW in "$DIR"/*.framework; do
  [ -d "$FW" ] || continue
  BIN="$FW/$(basename "$FW" .framework)"
  [ -f "$BIN" ] || continue
  if otool -l "$BIN" 2>/dev/null | grep -q __LLVM; then
    echo "Stripping bitcode from $(basename "$FW")"
    "$STRIP" "$BIN" -r -o "$BIN"
    # Rewriting the binary invalidates the signature CocoaPods applied in "[CP] Embed Pods Frameworks";
    # re-sign the framework the same way CocoaPods does, or the app fails to install on a device.
    if [ "\${CODE_SIGNING_ALLOWED:-YES}" != "NO" ] && [ "\${CODE_SIGNING_REQUIRED:-YES}" != "NO" ] && [ -n "\${EXPANDED_CODE_SIGN_IDENTITY:-}" ]; then
      /usr/bin/codesign --force --sign "\${EXPANDED_CODE_SIGN_IDENTITY}" \${OTHER_CODE_SIGN_FLAGS:-} --preserve-metadata=identifier,entitlements "$FW"
    fi
  fi
done
`;

        // Check if the Strip Code build phase already exists
        const existingPhases = xcodeProject.buildPhaseObject('PBXShellScriptBuildPhase');
        const stripCodeExists = Object.values(existingPhases || {}).some(
            phase => phase.name === '"Strip Code"'
        );

        if (!stripCodeExists) {
            // Find the "[CP] Embed Pods Frameworks" build phase
            const embedPodsPhase = Object.values(existingPhases || {}).find(
                phase => phase.name === '"[CP] Embed Pods Frameworks"'
            );

            // Add the Strip Code build phase
            const stripCodePhase = xcodeProject.addBuildPhase(
                [],
                'PBXShellScriptBuildPhase',
                'Strip Code',
                target,
                {
                    shellScript: stripCodeScript,
                    shellPath: '/bin/sh'
                }
            );

            if (embedPodsPhase && stripCodePhase) {
                // Move the Strip Code phase to be right after Embed Pods Frameworks
                const targetObject = xcodeProject.getTarget(target);
                const buildPhases = targetObject.buildPhases;

                const embedPodsIndex = buildPhases.findIndex(
                    phase => phase.comment === '[CP] Embed Pods Frameworks'
                );

                if (embedPodsIndex !== -1) {
                    // Remove Strip Code from its current position
                    const stripCodeIndex = buildPhases.findIndex(
                        phase => phase.comment === 'Strip Code'
                    );

                    if (stripCodeIndex !== -1) {
                        const stripCodeRef = buildPhases.splice(stripCodeIndex, 1)[0];
                        // Insert it right after Embed Pods Frameworks
                        buildPhases.splice(embedPodsIndex + 1, 0, stripCodeRef);
                    }
                }
            }
        }

        return config;
    });
};
