#
# Dart FFI pod for Ultralight-C counterfeit key recovery. Compiles the unity
# forwarder (which #includes the shared C sources one level up). Referenced as a
# development pod from ios/Podfile and macos/Podfile.
#
Pod::Spec.new do |s|
  s.name             = 'qunleashed_ulcbrute'
  s.version          = '0.0.1'
  s.summary          = 'Ultralight-C counterfeit 3DES key recovery (FFI).'
  s.description      = <<-DESC
Recovers the 2TDEA key of a counterfeit MIFARE Ultralight-C from nonces the
Flipper collected while erasing it: four 2^28 searches over a weak nonce
generator (Proxmark3-derived, noproto & doegox). Bundles a trimmed DES.
                       DESC
  s.homepage         = 'https://github.com/mishamyte/qUnleashed'
  s.license          = { :type => 'GPLv3' }
  s.author           = { 'qUnleashed' => 'noreply@localhost' }

  s.source           = { :path => '.' }
  s.source_files     = 'qunleashed_ulcbrute_unity.c'
  s.requires_arc     = false

  # No PrivacyInfo.xcprivacy here, unlike the hardnested pod. That one declares
  # a required reason API because a source it compiles calls
  # `mach_absolute_time()`; nothing in this library asks the system for
  # anything - no clock, no file, no device - so there is no required reason API
  # in the binary to declare. `test/privacy_manifest_test.dart` is what would
  # catch that changing.

  s.ios.dependency 'Flutter'
  s.ios.deployment_target = '12.0'
  s.osx.dependency 'FlutterMacOS'
  s.osx.deployment_target = '10.15'

  # HEADER_SEARCH_PATHS lets the #included sources find `ulcbrute.h`,
  # `ulcbrute_i.h` and `ulc_des.h` one level up. The hardnested directory is on
  # the path for `pthread_shim.h`, which this library shares rather than copies
  # - though on Apple that include resolves to the real <pthread.h> and the shim
  # is never read. It is listed so the include cannot fail for a reason nobody
  # would look for here.
  #
  # No -include and no symbol renaming, unlike the hardnested pod: nothing in
  # this library shares a name with anything else in the app binary. Every
  # external symbol it defines is prefixed `qunleashed_ulc_` or `ulc_des_`.
  s.pod_target_xcconfig = {
    'DEFINES_MODULE' => 'YES',
    'GCC_C_LANGUAGE_STANDARD' => 'gnu11',
    'GCC_TREAT_WARNINGS_AS_ERRORS' => 'NO',
    'HEADER_SEARCH_PATHS' => '"$(PODS_TARGET_SRCROOT)/.." "$(PODS_TARGET_SRCROOT)/../../hardnested"',
    'OTHER_CFLAGS' => '-O3',
    'EXCLUDED_ARCHS[sdk=iphonesimulator*]' => 'i386',
  }
end
