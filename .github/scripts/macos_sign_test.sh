#!/usr/bin/env bash
# Covers macos_sign.py and the way build/macos.sh calls it, with stand-ins for
# Apple's tools: what is signed and in which order, what becomes of each answer
# Apple can give, and what a build without a certificate does.
set -Eeuo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="$HERE/macos_sign.py"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
failures=0

pass() { printf '  ok    %s\n' "$1"; }
fail() {
  printf '  FAIL  %s\n' "$1"
  printf '%s\n' "${2:-}" | sed 's/^/          /'
  failures=$((failures + 1))
}

mkdir "$TMP/bin" "$TMP/lib"
export TOOL_LOG="$TMP/log" PATH="$TMP/bin:$PATH" PYTHONPATH="$TMP/lib" PYTHONDONTWRITEBYTECODE=1

# Python loads this by itself. A pause takes no time, the clock says that it did,
# and the last line how long it was in all.
cat >"$TMP/lib/sitecustomize.py" <<'STUB'
import atexit, time
passed = [0]
atexit.register(lambda: passed[0] and print("waited", passed[0], "seconds"))
def sleep(seconds):
    passed[0] += seconds
    assert passed[0] < 3600, "still waiting after an hour"
time.sleep, time.monotonic = sleep, lambda: passed[0]
STUB

# What every stand-in does: write down the call, and refuse it when the case
# under test says so - the first $TIMES times, or always.
cat >"$TMP/lib/standin.py" <<'STUB'
import os, sys
def asked(*words):
    line = " ".join(map(os.path.basename, words))
    with open(os.environ["TOOL_LOG"], "a+") as log:
        log.write(line + "\n")
        log.seek(0)
        times = log.read().splitlines().count(line)
    if line == os.environ.get("REFUSED") and times <= int(os.environ.get("TIMES", times)):
        sys.exit("Apple said no")
    return times
STUB

# Holds the keychain list that somebody's Mac has, and says what became of it.
cat >"$TMP/bin/security" <<'STUB'
#!/usr/bin/env python3
import pathlib, sys
from standin import asked
command, rest = sys.argv[1], sys.argv[2:]
if command == "list-keychains" and "-s" not in rest:
    print('    "/Users/me/login.keychain-db"\n    "/Library/System.keychain"')
elif command == "list-keychains":
    asked("security", command, *rest[rest.index("-s") + 1:])
elif command == "import":
    asked("security", command, pathlib.Path(rest[0]).read_text(), rest[rest.index("-P") + 1])
else:
    asked("security", command)
STUB

cat >"$TMP/bin/codesign" <<'STUB'
#!/usr/bin/env python3
import sys
from standin import asked
asked(*sys.argv)
STUB

cat >"$TMP/bin/xcrun" <<'STUB'
#!/usr/bin/env python3
import json, os, pathlib, sys
from standin import asked
times = asked(*sys.argv[1:])
if "--key" in sys.argv:
    assert pathlib.Path(sys.argv[sys.argv.index("--key") + 1]).read_text() == "the key"
if "submit" in sys.argv:
    print(json.dumps({"id": "id-1"}))
if "info" in sys.argv:
    # One answer for each time it is asked, and the last one from then on.
    answers = os.environ["STATUS"].split(",")
    print(json.dumps({"id": "id-1", "status": answers[min(times, len(answers)) - 1]}))
STUB
chmod +x "$TMP/bin/"*

mkdir -p "$TMP/qUnleashed.app/Contents/Frameworks/"{B,A}.framework
: >"$TMP/q.dmg"

MACOS_CERTIFICATE_P12_BASE64="$(printf 'the p12' | base64)"
export MACOS_CERTIFICATE_P12_BASE64 MACOS_CERTIFICATE_PASSWORD=pass
export MACOS_NOTARY_KEY_ID=KEY APP_STORE_CONNECT_ISSUER_ID=ISSUER
export MACOS_NOTARY_KEY_P8="the key" STATUS=Accepted

# check <name> <exit code> <what the tools were asked> <words it says> <command...>
check() {
  local out code=0
  : >"$TOOL_LOG"
  out="$("${@:5}" 2>&1)" || code=$?
  if [[ "$code" != "$2" || "$(cat "$TOOL_LOG")" != "$3" || "$out" != *"$4"* ]]; then
    fail "$1" "exit $code, the tools were asked: $(cat "$TOOL_LOG")
$out"
  # GitHub shows such a line in red, also on a run that worked.
  elif [[ "$code" == 0 && "$out" == *::error::* ]]; then
    fail "$1" "it worked and said: $out"
  else
    pass "$1"
  fi
}

# does <name> <command> <file> <exit code> <what the tools were asked> <words it says>
does() { check "$1" "$4" "$5" "$6" "$SCRIPT" "$2" "$TMP/$3"; }

# times <count> <line>: the line that often, one below the other.
times() {
  local i
  for ((i = 0; i < $1; i++)); do printf '%s\n' "$2"; done
}

OPEN="security create-keychain
security set-keychain-settings
security unlock-keychain
security import the p12 pass
security set-key-partition-list
security list-keychains signing.keychain-db login.keychain-db System.keychain"
CLOSE="security delete-keychain"
BY="codesign --force --timestamp --keychain signing.keychain-db --sign Developer ID Application"
HOLDS="codesign --verify --deep --strict"
LOGIN="--key key.p8 --key-id KEY --issuer ISSUER"
SUBMIT="notarytool submit q.dmg $LOGIN --output-format json"
INFO="notarytool info id-1 $LOGIN --output-format json"
LOG="notarytool log id-1 $LOGIN"
STAPLE="stapler staple q.dmg"

echo "signing"
does 'the app is signed last, with what it may do' sign qUnleashed.app 0 "$OPEN
$BY --options runtime A.framework
$BY --options runtime B.framework
$BY --options runtime --entitlements Release.entitlements qUnleashed.app
$CLOSE
$HOLDS qUnleashed.app" 'Signed qUnleashed.app'

REFUSED="$HOLDS q.dmg" does 'a signature that does not hold is a failure' sign q.dmg 1 "$OPEN
$BY q.dmg
$CLOSE
$HOLDS q.dmg" 'codesign --verify failed (1)'

REFUSED="$BY q.dmg" TIMES=2 does 'one that fails twice is tried a third time' sign q.dmg 0 "$OPEN
$(times 3 "$BY q.dmg")
$CLOSE
$HOLDS q.dmg" 'Signed q.dmg.
waited 60 seconds'

REFUSED="$BY --options runtime A.framework" does 'one that cannot be made stops it, and the keychain still goes' sign qUnleashed.app 1 "$OPEN
$(times 3 "$BY --options runtime A.framework")
$CLOSE" 'codesign --force failed (1)'

MACOS_CERTIFICATE_PASSWORD='' does 'a missing password is named' sign q.dmg 1 '' \
  'MACOS_CERTIFICATE_PASSWORD not set'

echo
echo "Apple's check"
STATUS='In Progress,In Progress,Accepted' does 'the answer goes into the DMG, also when it takes a while' notarize q.dmg 0 "$SUBMIT
$(times 3 "$INFO")
$STAPLE" 'Apple checked q.dmg'

STATUS=Invalid does 'a DMG that Apple refuses fails, with the reasons' notarize q.dmg 1 "$SUBMIT
$INFO
$LOG" "Apple's answer is Invalid"

STATUS=Rejected REFUSED="$LOG" does 'and says so when there are no reasons to be had' notarize q.dmg 1 "$SUBMIT
$INFO
$LOG" "Apple's answer is Rejected"

# Asked every 30 seconds for 15 minutes.
STATUS='In Progress' does 'no answer yet does not hold the release' notarize q.dmg 0 "$SUBMIT
$(times 31 "$INFO")" '::warning::q.dmg is published without'

REFUSED="$SUBMIT" does 'a DMG that could not be sent fails after the third time, with the reason' notarize q.dmg 1 \
  "$(times 3 "$SUBMIT")" 'notarytool submit failed (1)'

REFUSED="$INFO" TIMES=1 does 'a broken connection is not an answer' notarize q.dmg 0 "$SUBMIT
$(times 2 "$INFO")
$STAPLE" 'Apple checked q.dmg'

REFUSED="$STAPLE" does 'an answer that could not be put into the DMG does not hold it' notarize q.dmg 0 "$SUBMIT
$INFO
$(times 3 "$STAPLE")" '::warning::Apple accepted q.dmg'

MACOS_NOTARY_KEY_P8='' does 'a missing key is named' notarize q.dmg 1 '' 'MACOS_NOTARY_KEY_P8 not set'

# build/macos.sh from its start to its end, in a copy of the tree, because no
# pull request builds for a Mac. macos_sign.py itself is a stand-in from here on.
ROOT="$TMP/root"
mkdir -p "$ROOT/.github" "$ROOT/assets/img"
cp -R "$HERE" "$ROOT/.github/scripts"
: >"$ROOT/assets/img/bg.jpg"

tool() {
  { printf '#!/usr/bin/env bash\n'; cat; } >"$1"
  chmod +x "$1"
}
for name in osascript sleep; do tool "$TMP/bin/$name" <<<'exit 0'; done
tool "$ROOT/.github/scripts/check_ffi_exports.sh" <<<'exit 0'
tool "$TMP/bin/uname" <<<'[[ "${1:-}" == -m ]] && echo arm64 || echo Darwin'
tool "$TMP/bin/sips" <<<': >"${@: -1}"'
# Says which of the secrets it can see: a plugin's build script sees the same.
tool "$TMP/bin/flutter" <<'STUB'
echo "flutter sees$(env | sed -nE 's/^((MACOS|APP_STORE)_[A-Z0-9_]*)=.*/ \1/p' | sort | tr -d '\n')" >>"$TOOL_LOG"
app=build/macos/Build/Products/Release/qUnleashed.app/Contents
mkdir -p "$app/MacOS" "$app/Frameworks/FlutterMacOS.framework/Resources"
echo x >"$app/MacOS/qUnleashed"
echo x >"$app/Frameworks/FlutterMacOS.framework/Resources/icudtl.dat"
STUB
tool "$TMP/bin/hdiutil" <<'STUB'
if [[ "$1" == create ]]; then
  while [[ "$1" != -srcfolder ]]; do shift; done
  [[ -f "$2/qUnleashed.app/signed" ]] && app=signed || app=unsigned
  grep -q xattr "$2/readme.txt" && readme="says how to open it" || readme="has two steps"
  echo "a DMG of the $app app, readme $readme" >>"$TOOL_LOG"
elif [[ "$1" == convert ]]; then
  : >"${@: -1}"
fi
STUB
tool "$ROOT/.github/scripts/macos_sign.py" <<'STUB'
echo "$1 ${2##*/} with $MACOS_CERTIFICATE_P12_BASE64 $MACOS_CERTIFICATE_PASSWORD $MACOS_NOTARY_KEY_P8 $MACOS_NOTARY_KEY_ID" >>"$TOOL_LOG"
[[ -d "$2" ]] && : >"$2/signed"
[[ "$1" != "${REFUSED:-}" ]] || { echo "::error::Apple said no"; exit 1; }
[[ "$1" != notarize ]] || echo "::warning::published without"
STUB

# builds <name> <exit code> <what the tools were asked> <words it says>
builds() { check "$@" env QUNLEASHED_ASSET_VERSION=0.21.0 "$ROOT/.github/scripts/build/macos.sh"; }

echo
echo "build/macos.sh"
DMG=qunleashed_0.21.0_macos_arm64.dmg
WITH="with $MACOS_CERTIFICATE_P12_BASE64 pass the key KEY"
SIGNED="flutter sees APP_STORE_CONNECT_ISSUER_ID MACOS_NOTARY_KEY_ID
sign qUnleashed.app $WITH
a DMG of the signed app, readme has two steps
sign $DMG $WITH
notarize $DMG $WITH"

builds 'signs the app, then the DMG, and keeps the secrets from the build' 0 "$SIGNED" \
  '::warning::published without'

REFUSED=notarize builds 'stops at a DMG that Apple refuses' 1 "$SIGNED" '::error::Apple said no'

REFUSED=sign builds 'stops at an app that could not be signed' 1 "flutter sees APP_STORE_CONNECT_ISSUER_ID MACOS_NOTARY_KEY_ID
sign qUnleashed.app $WITH" '::error::Apple said no'

unset MACOS_CERTIFICATE_P12_BASE64 MACOS_CERTIFICATE_PASSWORD MACOS_NOTARY_KEY_P8 MACOS_NOTARY_KEY_ID APP_STORE_CONNECT_ISSUER_ID
builds 'makes an unsigned DMG without a certificate, and says so' 0 "flutter sees
a DMG of the unsigned app, readme says how to open it" '::notice::The DMG is not signed'

if ((failures)); then
  printf '\n%d failed\n' "$failures"
  exit 1
fi
printf '\nall passed\n'
