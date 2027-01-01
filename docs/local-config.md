# Local config files

Files that a clone lacks, because they hold keys or passwords and git ignores
them. Unless you work on push notifications, you need no real one:

```bash
.github/scripts/stub_local_config.sh
```

writes the placeholders that the last column names. It leaves a file that is
already there alone. On Windows, run it in Git Bash.

## The files

| File | Without it | Where the real one comes from | Placeholder |
|---|---|---|---|
| `lib/services/notifications/firebase_options.dart` | the app does not compile, and `flutter analyze` fails | Firebase, see below | yes |
| `android/app/google-services.json` | an Android build stops | Firebase | yes |
| `ios/Runner/GoogleService-Info.plist` | an iOS build stops | Firebase | yes |
| `macos/Runner/GoogleService-Info.plist` | a macOS build stops | Firebase | yes |
| `dart-defines.local.json` | nothing stops, and the app does without what its keys are for | you fill in the keys you have; [releasing.md](releasing.md#building-locally-with-the-things-ci-has) explains each, and how to pass the file to Flutter | yes, with empty keys |
| `android/key.properties` and the keystore it names, such as `android/upload-keystore.jks` | nothing stops: a release build is signed with your debug key, and Android refuses to install it over a published one | a maintainer; only CI needs it | no |
| `.sentryclirc`, better in your home folder, or the variable `SENTRY_AUTH_TOKEN` | nothing stops: debug symbols cannot be uploaded | Sentry → Settings → Auth Tokens; only CI needs it | no |

With the placeholders the app runs. It does without:

- **Push notifications, and on Android, iOS and macOS the one about a lost
  connection.** Settings → Notifications says that the build is not signed
  for push.
- **The map's own background.** The other map sources need no key, or one that
  you type in.
- **Building an app from its source on the build server.**
- **Reports to Sentry**, about crashes and everything else.

## Real Firebase files

All four are of one Firebase project. Replace `firebase_options.dart` together
with the file of the platform you build for: on Android, Firebase refuses two
that disagree.

- **The project's own** are CI's secrets. `restore_firebase_config.sh` lists
  their names, and a maintainer can give you the files.
- **For a Firebase project of your own**, let
  [FlutterFire](https://firebase.google.com/docs/flutter/setup) write them:

  ```bash
  flutterfire configure --out=lib/services/notifications/firebase_options.dart
  ```

  If it offers the values in `firebase.json`, say no: they are ours. Do not
  commit what it changes in files that git tracks.

## What keeps them out of the repository

1. Git ignores each of them.
2. `test/local_config_test.dart` fails if git tracks one anyway, or if an ignore
   rule is gone.
3. The **Scan for secrets** job in CI reads every commit of a pull request and
   of `main` for anything that looks like a key. `scan_secrets.sh` says what it
   cannot see.

A new local config file needs an ignore rule, a line in that test and in the
table above, and one in the script if a placeholder can stand in for it.

To run the scan yourself, install
[gitleaks](https://github.com/gitleaks/gitleaks#installing) and run
`.github/scripts/scan_secrets.sh`.

## When the scan finds something

The report names the rule, the file, the line and the commit, and not the value.

**If the value is real, it is public.** This repository is, and a pushed branch
can be read by anyone. A commit that removes the value does not take it back.

1. Replace the key where it came from, and tell a maintainer if it is the
   project's.
2. In a pull request, take the commit out of the branch: rebase or squash it
   away, then force-push.
3. If it is already on `main`, step 1 was the fix. The history stays as it is;
   add an entry for the dead value to `.gitleaks.toml`, so the job passes again.

**If it opens nothing**, such as a test's made-up key or a checksum, add an entry
to `.gitleaks.toml` that says what the value is. The ones there are examples.
