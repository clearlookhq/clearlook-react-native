require 'json'
package = JSON.parse(File.read(File.join(__dir__, 'package.json')))

# React Native on iOS: NativeModules.Clearlook on top of the Clearlook iOS SDK, copied into ios/ by
# ios/sync-core.sh (no other dependencies).
Pod::Spec.new do |s|
  s.name             = 'clearlook-react-native'
  s.version          = package['version']
  s.summary          = package['description']
  s.homepage         = 'https://clearlook.dev'
  s.license          = { :type => 'MIT', :file => 'LICENSE' }
  s.author           = { 'Clearlook' => 'hello@clearlook.dev' }
  s.source           = { :git => 'https://github.com/clearlookhq/clearlook-react-native.git', :tag => s.version.to_s }
  s.platform         = :ios, '15.0'
  s.swift_version    = '5.0'
  s.source_files     = 'ios/**/*.{swift,m,c,h}'
  s.public_header_files = 'ios/ClearlookCrashC/include/*.h'
  s.resource_bundles = { 'clearlook_privacy' => ['ios/Core/PrivacyInfo.xcprivacy'] }
  s.frameworks       = 'Compression', 'Network'
  s.pod_target_xcconfig = { 'SWIFT_OPTIMIZATION_LEVEL[config=Release]' => '-Osize', 'GCC_OPTIMIZATION_LEVEL[config=Release]' => 's', 'DEFINES_MODULE' => 'YES' }
  s.dependency 'React-Core'
end
