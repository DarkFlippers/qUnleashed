# 0021. The iOS build goes to TestFlight from the release run, and iPhones get their own app notification

Status: Accepted (2026-12-26).

Implemented as the `testflight` job in `auto-release.yml` and the "App Store
release notification" workflow. Neither does anything until a maintainer has
done the setup in [`docs/releasing.md`](../releasing.md#testflight), and
nothing has been uploaded yet.

## Context

The release run builds an unsigned IPA, and GitHub is the only place it goes. The App Store and notifications both need a signed app:
Apple gives no push token to one without the `aps-environment` entitlement, so
the notification code in the app has never received anything on an iPhone.

[0020](0020-google-play-from-ci.md) is the model for the store upload. What is
different at Apple is the signing, and that a release is not out when it is
published: Apple reviews it, for as long as that takes.

## Decision

1. **Every published build, dev builds and releases, goes to TestFlight**, in a
   job after `publish` that leaves the GitHub release alone when it fails.
   Without the setup it is skipped for both, so a release is not red for a store
   the app is not in.
2. **The same IPA that GitHub carries is signed, not a second build.** The
   number and the program are the same in both places, and the debug symbols
   that Sentry has match both.
3. **Xcode's cloud signing.** Apple keeps the certificate and makes the profile;
   the repository holds one key for App Store Connect. The IPA on GitHub stays
   unsigned, and says nothing about notifications.
4. **What the signed app may do is `ios/Runner/Runner.entitlements`**, set in
   `ios/Flutter/Release.xcconfig` and so in the Release and Profile builds. A
   Debug build has none, because a free Apple ID cannot sign an app that has
   notifications, and `flutter run` has to keep working with one.
5. **A new app version reaches iPhones on a topic of its own,
   `app_release_ios`.** The app subscribes to it in place of `app_release`, and
   to no topic for dev builds: TestFlight tells its testers itself. Firmware
   topics are shared.
6. **That notification is sent by hand, by a workflow that asks the App Store
   first.** It refuses while the App Store still has another version. Its link
   is made from the repository variable `APP_STORE_ID`, the only place with the
   app's App Store address.

## Rejected alternatives (and why)

**One topic for both, with another link for iOS.** Firebase can put different
content in one message for each platform, but not send it on different days.

**The version check in the app**, which could drop the `app_release` message on
an iPhone. iOS shows a notification itself, without asking the app.

**Sending it from a job that asks the App Store every few hours.** It would need
to remember which version it has already announced, to save one click per
release.

**A certificate and a profile in GitHub secrets.** The usual way, and it does
not need a key with the Admin role. But both expire every year, and an expired
one stops every upload until somebody replaces it.

**`altool` for the upload.** Xcode 26's is reported to exit with 0 when the
upload failed. `xcodebuild` signs the app anyway, and can send it.

## Consequences

- **The key for App Store Connect has the Admin role**, because cloud signing is
  refused to a lower one, and it is valid for the whole account. It is a GitHub
  secret and reaches one step of one job. It can be revoked in App Store Connect
  without touching anything else.
- Xcode takes a signed app's entitlements from the signature it already has, and
  this app has none. So the script signs it with no identity first. Leaving that
  out gives a build that uploads and never gets a notification, so the script
  reads the finished signature before it sends anything.
- The rule about order in [0020](0020-google-play-from-ci.md) holds here too:
  within a version, Apple is reported to take only a number higher than the last
  one.
- No pull request builds iOS, so a mistake in this job is first seen on `main`.
  `testflight_test.sh` covers the script with stand-ins for Apple's tools.
