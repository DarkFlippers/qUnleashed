#!/usr/bin/env bash
# Covers testflight.py, with stand-ins for Apple's two tools.
#
# What Apple's side does with the app cannot be tried here. What can is that
# nothing is sent when the build is the wrong one, or was signed without its
# notifications: a number that has been uploaded once cannot be used again.
set -Eeuo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="$HERE/testflight.py"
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

# Says what it signed and with which entitlements, and shows the signature that
# the case under test asks for.
cat >"$TMP/bin/codesign" <<'STUB'
#!/usr/bin/env python3
import os, pathlib, plistlib, sys
if "--display" in sys.argv:
    push = os.environ["SIGNED_PUSH"]
    sys.stdout.buffer.write(plistlib.dumps({"aps-environment": push} if push else {}))
else:
    given = "--entitlements" in sys.argv
    push = plistlib.loads(pathlib.Path(sys.argv[-2]).read_bytes())["aps-environment"] if given else "none"
    print("sign", pathlib.Path(sys.argv[-1]).name, push, file=open(os.environ["TOOL_LOG"], "a"))
STUB

# Says what it was asked for, and "signs" by writing an app with the number that
# the case under test asks for.
cat >"$TMP/bin/xcodebuild" <<'STUB'
#!/usr/bin/env python3
import os, pathlib, plistlib, sys, zipfile
arg = lambda name: sys.argv[sys.argv.index(name) + 1]
options = plistlib.loads(pathlib.Path(arg("-exportOptionsPlist")).read_bytes())
archive = pathlib.Path(arg("-archivePath"))
app = plistlib.loads((archive / "Info.plist").read_bytes())["ApplicationProperties"]["ApplicationPath"]
assert (archive / "Products" / app / "Info.plist").is_file()
assert pathlib.Path(arg("-authenticationKeyPath")).read_text() == "the key"
print(
    options["destination"], options["teamID"], options["manageAppVersionAndBuildNumber"],
    arg("-authenticationKeyID"), arg("-authenticationKeyIssuerID"),
    file=open(os.environ["TOOL_LOG"], "a"),
)
if options["destination"] == os.environ.get("REFUSED"):
    sys.exit("Apple said no")
if options["destination"] == "export":
    out = pathlib.Path(arg("-exportPath"))
    out.mkdir()
    with zipfile.ZipFile(out / "Runner.ipa", "w") as ipa:
        ipa.writestr("Payload/Runner.app/Info.plist", plistlib.dumps(
            {"CFBundleShortVersionString": "0.21.0", "CFBundleVersion": os.environ["SIGNED_NUMBER"]}))
STUB
chmod +x "$TMP/bin/"*

python3 - "$TMP/app.ipa" <<'MAKE'
import plistlib, sys, zipfile
with zipfile.ZipFile(sys.argv[1], "w") as ipa:
    ipa.writestr("Payload/Runner.app/Info.plist", plistlib.dumps({
        "CFBundleIdentifier": "com.darkflippers.qunleashed",
        "CFBundleShortVersionString": "0.21.0",
        "CFBundleVersion": "121300",
    }))
    ipa.writestr("Payload/Runner.app/Frameworks/App.framework/App", "")
MAKE

export APPLE_TEAM_ID=TEAM APP_STORE_CONNECT_KEY_ID=KEY
export APP_STORE_CONNECT_ISSUER_ID=ISSUER APP_STORE_CONNECT_KEY_P8="the key"
export SIGNED_PUSH=production SIGNED_NUMBER=121300

SIGNED="sign App.framework none
sign Runner.app development"

# does <name> <build number> <exit code> <what the tools were asked> [words it says]
does() {
  local out code=0
  : >"$TOOL_LOG"
  out="$(python3 "$SCRIPT" "$TMP/app.ipa" 0.21.0 "$2" 2>&1)" || code=$?
  if [[ "$code" != "$3" ]]; then
    fail "$1" "exit $code: $out"
  elif [[ "$(cat "$TOOL_LOG")" != "$4" ]]; then
    fail "$1" "the tools were asked: $(cat "$TOOL_LOG")"
  elif [[ "$out" != *"${5:-}"* ]]; then
    fail "$1" "it said: $out"
  else
    pass "$1"
  fi
}

does 'signs, looks at the result, then uploads' 121300 0 "$SIGNED
export TEAM False KEY ISSUER
upload TEAM False KEY ISSUER" 'Sent 0.21.0 (121300)'

does 'another build is not sent' 121310 1 '' '0.21.0 (121300), and this run built 0.21.0 (121310)'

SIGNED_PUSH=development does 'an app that would get no notifications is not uploaded' 121300 1 "$SIGNED
export TEAM False KEY ISSUER" 'aps-environment development'

SIGNED_PUSH='' does 'nor is one that lost the entitlement' 121300 1 "$SIGNED
export TEAM False KEY ISSUER" 'aps-environment None'

REFUSED=upload does 'an upload that Apple refuses is a failure' 121300 1 "$SIGNED
export TEAM False KEY ISSUER
upload TEAM False KEY ISSUER" 'xcodebuild failed (1). What it said is above. The build may have arrived'

REFUSED=export does 'and one that Xcode cannot sign is not uploaded' 121300 1 "$SIGNED
export TEAM False KEY ISSUER" 'xcodebuild failed (1)'

SIGNED_NUMBER=121301 does 'an app that came back with another number is not uploaded' 121300 1 "$SIGNED
export TEAM False KEY ISSUER" '0.21.0 (121301)'

APP_STORE_CONNECT_KEY_P8='' does 'a missing setting is named' 121300 1 '' 'APP_STORE_CONNECT_KEY_P8 not set'

if ((failures)); then
  printf '\n%d failed\n' "$failures"
  exit 1
fi
printf '\nall passed\n'
