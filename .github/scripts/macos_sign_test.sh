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
args, name = sys.argv[1:], pathlib.Path(sys.argv[-1]).name
words = ["verify"] if "--verify" in args else ["sign"]
words += [word for word in ("--timestamp", "runtime") if word in args]
if "--entitlements" in args:
    words.append(pathlib.Path(args[args.index("--entitlements") + 1]).name)
print(*words, name, file=open(os.environ["TOOL_LOG"], "a"))
if name == os.environ.get("REFUSED"):
    sys.exit("no identity found")
STUB

cat >"$TMP/bin/xcrun" <<'STUB'
#!/usr/bin/env python3
import json, os, pathlib, sys
tool, command, subject = sys.argv[1:4]
print(tool, command, pathlib.Path(subject).name, file=open(os.environ["TOOL_LOG"], "a"))
if tool == "stapler":
    sys.exit(int(os.environ.get("STAPLER", 0)))
arg = lambda name: sys.argv[sys.argv.index(name) + 1]
assert pathlib.Path(arg("--key")).read_text() == "the key"
assert (arg("--key-id"), arg("--issuer")) == ("KEY", "ISSUER")
if command == "submit":
    print(json.dumps({"id": "id-1"}))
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
SENT="notarytool submit q.dmg
notarytool wait id-1
notarytool info id-1"

does 'the app is signed last, with what it may do' sign qUnleashed.app 0 "$OPEN
sign --timestamp runtime A.framework
sign --timestamp runtime B.framework
sign --timestamp runtime Release.entitlements qUnleashed.app
$CLOSE
verify qUnleashed.app" 'Signed qUnleashed.app'

does 'a DMG is one signature' sign q.dmg 0 "$OPEN
sign --timestamp q.dmg
$CLOSE
verify q.dmg" 'Signed q.dmg'

REFUSED=A.framework does 'a signature that fails stops it, and the keychain still goes' sign qUnleashed.app 1 "$OPEN
sign --timestamp runtime A.framework
$CLOSE" 'codesign --force failed (1)'

does "Apple's answer goes into the DMG" notarize q.dmg 0 "$SENT
stapler staple q.dmg" 'Apple checked q.dmg'

STATUS=Invalid does 'a DMG that Apple refuses fails, with the reasons' notarize q.dmg 1 "$SENT
notarytool log id-1" "Apple's answer is Invalid"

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
