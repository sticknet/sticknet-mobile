Pod::Spec.new do |s|
  s.name           = 'ShareReceiver'
  s.version        = '1.0.0'
  s.summary        = 'Reads items handed over by the iOS ShareExtension through the app group'
  s.description    = 'Reads items handed over by the iOS ShareExtension through the app group'
  s.author         = 'Omar Basem'
  s.homepage       = 'https://docs.expo.dev/modules/'
  s.platforms      = { :ios => '15.1' }
  s.source         = { git: '' }
  s.static_framework = true

  s.dependency 'ExpoModulesCore'

  s.pod_target_xcconfig = {
    'DEFINES_MODULE' => 'YES',
  }

  s.source_files = "**/*.{h,m,mm,swift}"
end
