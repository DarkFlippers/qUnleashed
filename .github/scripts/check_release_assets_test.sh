#!/usr/bin/env bash
# Covers check_release_assets.sh, which runs only in the job that publishes.
set -Eeuo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="$HERE/check_release_assets.sh"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
failures=0

pass() { printf '  ok    %s\n' "$1"; }
fail() {
  printf '  FAIL  %s\n' "$1"
  [[ -n "${2:-}" ]] && printf '%s\n' "$2" | sed 's/^/          /'
  failures=$((failures + 1))
}

# Spelled out rather than built up the way the script does it, so a mistake in
# that is not repeated here. These are the files 0.20.0 was published with,
# without SHA256SUMS, which is written after the check.
release_files() {
  local v="$1"
  cat <<LIST
RELEASE_NOTES.md
qunleashed_${v}_android_arm64-v8a.apk
qunleashed_${v}_android_armeabi-v7a.apk
qunleashed_${v}_android_universal.apk
qunleashed_${v}_android_x86_64.apk
qunleashed_${v}_ios_arm64.ipa
qunleashed_${v}_linux_arm64.AppImage
qunleashed_${v}_linux_arm64.deb
qunleashed_${v}_linux_arm64.pkg.tar.zst
qunleashed_${v}_linux_arm64.rpm
qunleashed_${v}_linux_x64.AppImage
qunleashed_${v}_linux_x64.deb
qunleashed_${v}_linux_x64.pkg.tar.zst
qunleashed_${v}_linux_x64.rpm
qunleashed_${v}_macos_universal.dmg
qunleashed_${v}_windows_x64.exe
LIST
}

# A fresh directory with a whole release of version $1 in it.
dist() {
  rm -rf "$TMP/dist"
  mkdir "$TMP/dist"
  local name
  while IFS= read -r name; do : > "$TMP/dist/$name"; done < <(release_files "$1")
}

# run <wanted exit code> <label> <args…>: runs the script, keeps its output.
out=""
run() {
  local want="$1" label="$2" got=0
  shift 2
  out="$(bash "$SCRIPT" "$@" 2>&1)" || got=$?
  if (( got == want )); then pass "$label"; else fail "$label (exit $got, want $want)" "$out"; fi
}
says()     { if grep -Fq -- "$2" <<<"$out"; then pass "$1"; else fail "$1" "$out"; fi; }
errors()   { grep -c '^::error::' <<<"$out" || true; }
says_only() {
  says "$1" "$2"
  if [[ "$(errors)" == 1 ]]; then pass "and nothing else"; else fail "and nothing else" "$out"; fi
}

echo "check_release_assets.sh"

dist 0.20.0
run 0 "a whole release passes" 0.20.0 "$TMP/dist"
dist 0.20.1-dev.121490
run 0 "a whole dev build passes" 0.20.1-dev.121490 "$TMP/dist"

missed=""
while IFS= read -r name; do
  dist 0.20.0
  rm "$TMP/dist/$name"
  if out="$(bash "$SCRIPT" 0.20.0 "$TMP/dist" 2>&1)" ||
     ! grep -Fxq "::error::The release has no $name." <<<"$out"; then
    missed+="$name"$'\n'
  fi
done < <(release_files 0.20.0)
if [[ -z "$missed" ]]; then
  pass "a release without any one of its files is refused, by name"
else
  fail "missing, and not reported" "$missed"
fi

# The two cases of #45.
dist 0.20.0
rm "$TMP/dist/qunleashed_0.20.0_linux_arm64.deb"
run 1 "one architecture's package missing is refused" 0.20.0 "$TMP/dist"
says_only "and named" "The release has no qunleashed_0.20.0_linux_arm64.deb."

dist 0.20.0
: > "$TMP/dist/qunleashed_0.20.0_android.aab"
run 1 "a file no release publishes is refused" 0.20.0 "$TMP/dist"
says_only "and named" "qunleashed_0.20.0_android.aab is not a file a release publishes."

dist 0.20.0
: > "$TMP/dist/.leftover"
run 1 "so is a hidden one, which the publish step would take" 0.20.0 "$TMP/dist"
says_only "and named" ".leftover is not a file a release publishes."

# Everything at once, so one failed release says all there is to fix.
dist 0.20.0
rm "$TMP/dist/qunleashed_0.20.0_ios_arm64.ipa" "$TMP/dist/RELEASE_NOTES.md"
: > "$TMP/dist/notes.txt"
run 1 "several faults are one run" 0.20.0 "$TMP/dist"
if [[ "$(errors)" == 3 ]]; then pass "and all of them are named"; else fail "and all of them are named" "$out"; fi

# Names the list has only as a part of one - its end, its start - and one that
# matches an entry only when it is read as a pattern.
near=(
  "0.20.0_linux_x64.deb"
  "qunleashed_0.20.0_linux_x64.pkg.tar"
  "qunleashed_0.20.0_linux_x64.[d]eb"
)
dist 0.20.0
for name in "${near[@]}"; do : > "$TMP/dist/$name"; done
run 1 "a name that is nearly on the list is refused" 0.20.0 "$TMP/dist"
for name in "${near[@]}"; do says "and named: $name" "::error::$name is not"; done

# A dev build's files under the release's version, and the other way round.
dist 0.20.0-dev.121480
run 1 "a dev build is not the release of its cycle" 0.20.0 "$TMP/dist"
dist 0.20.0
run 1 "nor the release a dev build" 0.20.0-dev.121480 "$TMP/dist"

mkdir "$TMP/empty"
run 1 "an empty directory is refused" 0.20.0 "$TMP/empty"
run 1 "a missing directory is refused" 0.20.0 "$TMP/does-not-exist"
says "and called that" "is not a directory"

run 2 "an empty version is refused" "" "$TMP/dist"
says "and not reported as missing files" "is not the version of a release's files"
run 2 "so is a tag" v0.20.0 "$TMP/dist"
run 2 "no arguments is a usage error"
run 2 "so is an unknown flag" --help
run 2 "so is a third argument" 0.20.0 "$TMP/dist" extra

if (( failures )); then
  echo "$failures failure(s)" >&2
  exit 1
fi
echo "All passed."
