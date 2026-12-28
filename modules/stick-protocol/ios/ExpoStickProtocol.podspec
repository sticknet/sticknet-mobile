Pod::Spec.new do |s|
  # The bridging module between JavaScript and the protocol library. Its Swift module is ExpoStickProtocol; the
  # library's is StickProtocol, so the two cannot share a name. The JavaScript-facing name stays 'StickProtocol'
  # (Name("StickProtocol") in StickProtocolModule.swift, requireNativeModule('StickProtocol') in the wrapper).
  s.name           = 'ExpoStickProtocol'
  s.version        = '1.0.0'
  s.summary        = 'Native StickProtocol implementation for Expo'
  s.description    = 'Bridges the Stick protocol library to JavaScript; the key database is opened through the library.'
  s.author         = 'Omar Basem'
  s.homepage       = 'https://docs.expo.dev/modules/'
  s.platforms      = { :ios => '15.1' }
  s.source         = { :git => '' }
  s.static_framework = true

  s.dependency 'ExpoModulesCore'

  # The protocol library itself, as the `StickProtocol` pod built from the stick-protocol repository at the
  # `ios-<version>` tag the app's Podfile names (plugins/withCustomPods.js). It brings libsignal, SQLCipher,
  # YapDatabase, Argon2, CryptoSwift, Mantle and SimpleKeychain with it.
  s.dependency 'StickProtocol'

  # Used by the module's own Swift, and by the notification extension, which inherits the app's pods.
  s.dependency 'SimpleKeychain', '1.1.0'
  s.dependency 'SignalArgon2'
  s.dependency 'SwiftyJSON'
  s.dependency 'Alamofire'
  s.dependency 'SQLCipher', '>= 4.0.1'
  s.dependency 'YapDatabase/SQLCipher'

  s.pod_target_xcconfig = {
    'DEFINES_MODULE' => 'YES',
    'SWIFT_COMPILATION_MODE' => 'wholemodule',
    # Swift imports YapDatabase as a Clang module: the SQLCipher options (cipherKeySpecBlock) exist only with this define.
    'OTHER_SWIFT_FLAGS' => '$(inherited) -Xcc -DSQLITE_HAS_CODEC',
  }

  s.source_files = "*.{h,m,mm,swift}"
end
