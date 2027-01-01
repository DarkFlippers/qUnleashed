#!/usr/bin/env bash
# Writes a placeholder for each local config file that a build needs, and the
# defines with empty keys, so that a fresh clone compiles, starts and passes its
# tests without a single credential.
#
#   stub_local_config.sh
#
# docs/local-config.md lists the files and where the real ones come from. A file
# that is already there is left alone.
#
# This is deliberately NOT part of restore_firebase_config.sh: a release must
# keep failing loudly when the real configuration is missing, and must never
# fall back to a stub that ships an app without push notifications.
set -Eeuo pipefail

cd "${QU_REPO_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)}"

# Writes stdin to $1, unless there is something in it already.
stub() {
  if [[ -s "$1" ]]; then
    echo "$1 already exists, leaving it alone."
    return
  fi
  mkdir -p "$(dirname "$1")"
  cat >"$1"
  echo "Wrote a placeholder $1."
}

stub lib/services/notifications/firebase_options.dart <<'DART'
// GENERATED PLACEHOLDER - not the real Firebase configuration.
//
// Written by .github/scripts/stub_local_config.sh so static analysis, tests and
// a local build can run without repository secrets. Release builds restore the
// real file from a secret instead; see
// .github/scripts/restore_firebase_config.sh.
import 'package:firebase_core/firebase_core.dart' show FirebaseOptions;

class DefaultFirebaseOptions {
  const DefaultFirebaseOptions._();

  static FirebaseOptions get currentPlatform => throw UnsupportedError(
    'This build carries no Firebase configuration.',
  );
}
DART

# Firebase reads this file on Android before any Dart runs, and asks its server
# for an installation id. The key has the format it checks first, so the server
# refuses it and the log says so. The app starts with another format too, but then
# nothing says what is wrong.
stub android/app/google-services.json <<'JSON'
{
  "project_info": {
    "project_number": "000000000000",
    "project_id": "placeholder"
  },
  "client": [
    {
      "client_info": {
        "mobilesdk_app_id": "1:000000000000:android:0000000000000000",
        "android_client_info": {
          "package_name": "com.darkflippers.qunleashed"
        }
      },
      "api_key": [
        {
          "current_key": "A00000000000000000000000000000000000000"
        }
      ]
    }
  ],
  "configuration_version": "1"
}
JSON

# On Apple the placeholder must not look real. firebase_core starts Firebase by
# itself when this file holds a dictionary, and one that Firebase does not accept
# stops the app at launch. A list counts as no configuration at all.
for runner in ios macos; do
  stub "$runner/Runner/GoogleService-Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<array>
	<string>Placeholder: this build carries no Firebase configuration.</string>
</array>
</plist>
PLIST
done

stub dart-defines.local.json <dart-defines.local.example.json
