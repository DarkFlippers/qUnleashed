#!/usr/bin/env bash
# Covers stub_local_config.sh. CI analyzes and tests with one of its files and
# builds nothing with the others, so what makes them work is checked here.
set -Eeuo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="$HERE/stub_local_config.sh"
REPO_ROOT="$(cd "$HERE/../.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
failures=0

pass() { printf '  ok    %s\n' "$1"; }
fail() {
  printf '  FAIL  %s\n' "$1"
  [[ -n "${2:-}" ]] && printf '%s\n' "$2" | sed 's/^/          /'
  failures=$((failures + 1))
}
# The label, then what it should be, then what it is.
same() { if [[ "$2" == "$3" ]]; then pass "$1"; else fail "$1" "expected: $2
actual:   $3"; fi; }

echo "stub_local_config.sh"

DEFINES=dart-defines.local.json
TEMPLATE=dart-defines.local.example.json
GOOGLE=android/app/google-services.json

cp "$REPO_ROOT/$TEMPLATE" "$TMP/"
run() { QU_REPO_ROOT="$TMP" bash "$SCRIPT"; }
files() { (cd "$TMP" && find . -type f ! -name "$TEMPLATE" | sed 's|^\./||' | LC_ALL=C sort); }

run >/dev/null
written="$(files)"

same "it writes a file for each platform and the defines" \
  "android/app/google-services.json
dart-defines.local.json
ios/Runner/GoogleService-Info.plist
lib/services/notifications/firebase_options.dart
macos/Runner/GoogleService-Info.plist" "$written"

same "git ignores every one of them" "$written" \
  "$(cd "$REPO_ROOT" && git check-ignore --no-index --stdin <<<"$written")"

same "the defines are the template's" \
  "$(cat "$TMP/$TEMPLATE")" "$(cat "$TMP/$DEFINES")"

# The Gradle plugin refuses a file with no entry for the app it builds.
app_id="$(sed -n 's/^ *applicationId = "\(.*\)"$/\1/p' "$REPO_ROOT/android/app/build.gradle.kts")"
read_google() {
  python3 -c '
import json, sys
config = json.load(open(sys.argv[1]))
client, = config["client"]
print(client["client_info"]["android_client_info"]["package_name"])
print(client["api_key"][0]["current_key"])
print(client["client_info"]["mobilesdk_app_id"])
print(config["project_info"]["project_id"])
' "$TMP/$GOOGLE" | tr -d '\r'
}
{ read -r package; read -r key; read -r app; read -r project; } < <(read_google)
same "google-services.json is for this app" "$app_id" "$package"

# What FirebaseInstallations checks before it asks the server, in
# preConditionChecks. The key's pattern is the one in Utils.isValidApiKeyFormat.
[[ "$key" =~ ^A[A-Za-z0-9_-]{38}$ && "$app" == *:* && -n "$project" ]] &&
  pass "its key and ids have the format Firebase checks" ||
  fail "Firebase would throw over the format" "$key
$app
$project"

for platform in ios macos; do
  same "Firebase finds no configuration in the $platform plist" "list" "$(
    python3 -c '
import plistlib, sys
print(type(plistlib.load(open(sys.argv[1], "rb"))).__name__)
' "$TMP/$platform/Runner/GoogleService-Info.plist" | tr -d '\r'
  )"
done

# Somebody's real file must survive a second run. An empty one is what a restore
# that failed halfway leaves behind.
for file in $written; do echo "real" >"$TMP/$file"; done
: >"$TMP/$DEFINES"
run >/dev/null
kept=0
for file in $written; do [[ "$(cat "$TMP/$file")" == real ]] && kept=$((kept + 1)); done
same "a file that is there is left alone" 4 "$kept"
same "an empty one is written again" \
  "$(cat "$TMP/$TEMPLATE")" "$(cat "$TMP/$DEFINES")"

echo
if ((failures)); then
  echo "$failures case(s) failed."
  exit 1
fi
echo "All cases passed."
