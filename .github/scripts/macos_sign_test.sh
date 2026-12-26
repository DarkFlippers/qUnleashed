#!/usr/bin/env bash
# Covers macos_sign.py, with stand-ins for Apple's tools: what is signed and in
# which order, and what becomes of each answer Apple can give.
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

mkdir "$TMP/bin"
export TOOL_LOG="$TMP/log" PATH="$TMP/bin:$PATH"

# Holds the keychain list that somebody's Mac has, and says what became of it.
cat >"$TMP/bin/security" <<'STUB'
#!/usr/bin/env python3
import os, pathlib, sys
log = lambda *words: print("security", *words, file=open(os.environ["TOOL_LOG"], "a"))
command, rest = sys.argv[1], sys.argv[2:]
if command == "list-keychains":
    if "-s" in rest:
        log("list", *(pathlib.Path(path).name for path in rest[rest.index("-s") + 1:]))
    else:
        print('    "/Users/me/login.keychain-db"\n    "/Library/System.keychain"')
if command == "import":
    log("import", pathlib.Path(rest[0]).read_text(), rest[rest.index("-P") + 1])
if command == "delete-keychain":
    log("delete", pathlib.Path(rest[0]).name)
STUB

cat >"$TMP/bin/codesign" <<'STUB'
#!/usr/bin/env python3
import os, pathlib, sys
args = sys.argv[1:]
words = [word.strip("-") for word in args if word in ("--verify", "--deep", "--strict", "--timestamp", "runtime")]
if "--sign" in args:
    words.insert(0, args[args.index("--sign") + 1])
if "--entitlements" in args:
    words.append(pathlib.Path(args[args.index("--entitlements") + 1]).name)
line = " ".join([*words, pathlib.Path(args[-1]).name])
print(line, file=open(os.environ["TOOL_LOG"], "a"))
if line == os.environ.get("REFUSED"):
    sys.exit("codesign said no")
STUB

cat >"$TMP/bin/xcrun" <<'STUB'
#!/usr/bin/env python3
import json, os, pathlib, sys
tool, command, subject = sys.argv[1:4]
limit = sys.argv[4:6] if command == "wait" else []
print(tool, command, pathlib.Path(subject).name, *limit, file=open(os.environ["TOOL_LOG"], "a"))
if tool == "stapler":
    sys.exit(int(os.environ.get("STAPLER", 0)))
arg = lambda name: sys.argv[sys.argv.index(name) + 1]
assert pathlib.Path(arg("--key")).read_text() == "the key"
assert (arg("--key-id"), arg("--issuer")) == ("KEY", "ISSUER")
if command == "submit":
    print(os.environ.get("NOT_SENT") or json.dumps({"id": "id-1"}))
    sys.exit(bool(os.environ.get("NOT_SENT")))
if command == "wait":
    sys.exit(1)
if command == "info":
    print(json.dumps({"id": "id-1", "status": os.environ["STATUS"]}))
if command == "log":
    print("the binary is not signed")
STUB
chmod +x "$TMP/bin/"*

mkdir -p "$TMP/qUnleashed.app/Contents/Frameworks/"{B,A}.framework
: >"$TMP/q.dmg"

MACOS_CERTIFICATE_P12_BASE64="$(printf 'the p12' | base64)"
export MACOS_CERTIFICATE_P12_BASE64 MACOS_CERTIFICATE_PASSWORD=pass
export APP_STORE_CONNECT_KEY_ID=KEY APP_STORE_CONNECT_ISSUER_ID=ISSUER
export APP_STORE_CONNECT_KEY_P8="the key" STATUS=Accepted

# does <name> <command> <file> <exit code> <what the tools were asked> [words it says]
does() {
  local out code=0
  : >"$TOOL_LOG"
  out="$(python3 "$SCRIPT" "$2" "$TMP/$3" 2>&1)" || code=$?
  if [[ "$code" != "$4" ]]; then
    fail "$1" "exit $code: $out"
  elif [[ "$(cat "$TOOL_LOG")" != "$5" ]]; then
    fail "$1" "the tools were asked: $(cat "$TOOL_LOG")"
  elif [[ "$out" != *"${6:-}"* ]]; then
    fail "$1" "it said: $out"
  else
    pass "$1"
  fi
}

OPEN="security import the p12 pass
security list signing.keychain-db login.keychain-db System.keychain"
CLOSE="security delete signing.keychain-db"
BY="Developer ID Application timestamp"
SENT="notarytool submit q.dmg
notarytool wait id-1 --timeout 15m
notarytool info id-1"

does 'the app is signed last, with what it may do' sign qUnleashed.app 0 "$OPEN
$BY runtime A.framework
$BY runtime B.framework
$BY runtime Release.entitlements qUnleashed.app
$CLOSE
verify deep strict qUnleashed.app" 'Signed qUnleashed.app'

does 'a DMG is one signature' sign q.dmg 0 "$OPEN
$BY q.dmg
$CLOSE
verify deep strict q.dmg" 'Signed q.dmg'

REFUSED='verify deep strict q.dmg' does 'a signature that does not hold is a failure' sign q.dmg 1 "$OPEN
$BY q.dmg
$CLOSE
verify deep strict q.dmg" 'codesign --verify failed (1)'

REFUSED="$BY runtime A.framework" does 'one that cannot be made stops it, and the keychain still goes' sign qUnleashed.app 1 "$OPEN
$BY runtime A.framework
$CLOSE" 'codesign --force failed (1)'

does "Apple's answer goes into the DMG" notarize q.dmg 0 "$SENT
stapler staple q.dmg" 'Apple checked q.dmg'

STATUS=Invalid does 'a DMG that Apple refuses fails, with the reasons' notarize q.dmg 1 "$SENT
notarytool log id-1" "Apple's answer is Invalid"

STATUS=Rejected does 'and so does one that Apple rejects' notarize q.dmg 1 "$SENT
notarytool log id-1" "Apple's answer is Rejected"

NOT_SENT='an agreement has expired' does 'a DMG that could not be sent fails, with the reason' notarize q.dmg 1 \
  'notarytool submit q.dmg' 'an agreement has expired'

STATUS='In Progress' does 'no answer yet does not hold the release' notarize q.dmg 0 "$SENT" \
  '::warning::q.dmg is published without'

STAPLER=65 does 'nor does an answer that could not be put into the DMG' notarize q.dmg 0 "$SENT
stapler staple q.dmg" '::warning::q.dmg is published without'

MACOS_CERTIFICATE_PASSWORD='' does 'a missing password is named' sign q.dmg 1 '' \
  'MACOS_CERTIFICATE_PASSWORD not set'

APP_STORE_CONNECT_KEY_P8='' does 'and so is a missing key' notarize q.dmg 1 '' \
  'APP_STORE_CONNECT_KEY_P8 not set'

if ((failures)); then
  printf '\n%d failed\n' "$failures"
  exit 1
fi
printf '\nall passed\n'
