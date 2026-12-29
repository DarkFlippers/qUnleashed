#
# Dart FFI pod for MIFARE Classic key recovery from reader attempts and nested
# nonces. Compiles the unity forwarder (which #includes the shared C sources).
# Referenced as a development pod from ios/Podfile and macos/Podfile.
#
Pod::Spec.new do |s|
  s.name             = 'qunleashed_mfkey32'
  s.version          = '0.0.1'
  s.summary          = 'MIFARE Classic mfkey32 and nested key recovery (FFI).'
  s.description      = <<-DESC
Recovers MIFARE Classic keys from what the Flipper collected: reader attempts
(mfkey32) and nested, static nested and static encrypted nonces. Built on the
crapto1 of the nfc-tools submodule.
                       DESC
  s.homepage         = 'https://q.unleashedflip.com/'
  s.license          = { :type => 'GPLv3' }
  s.author           = { 'qUnleashed' => 'noreply@localhost' }

  s.source           = { :path => '.' }
  s.source_files     = 'qunleashed_mfkey32_unity.c'
  s.requires_arc     = false

  # No PrivacyInfo.xcprivacy here, for the reason the ulcbrute pod has none:
  # nothing in this library asks the system for anything but memory.
  # `test/privacy_manifest_test.dart` is what would catch that changing.

  s.ios.dependency 'Flutter'
  s.ios.deployment_target = '12.0'
  s.osx.dependency 'FlutterMacOS'
  s.osx.deployment_target = '10.15'

  # No HEADER_SEARCH_PATHS, unlike the other pods: every source here includes
  # its headers by a path relative to itself.
  s.pod_target_xcconfig = {
    'DEFINES_MODULE' => 'YES',
    'GCC_C_LANGUAGE_STANDARD' => 'gnu11',
    'GCC_TREAT_WARNINGS_AS_ERRORS' => 'NO',
    'OTHER_CFLAGS' => '-O3',
    'EXCLUDED_ARCHS[sdk=iphonesimulator*]' => 'i386',
  }
end
