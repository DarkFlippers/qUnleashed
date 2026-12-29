#!/usr/bin/env bash
# Fails the build when a Dart FFI entry point is missing from an Apple app
# bundle.
#
# This is the backstop, not the first line of defence: test/ffi_export_test.dart
# catches on every PR, on Linux, the regressions that are visible in source
# text: a lost `used`, a pod dropped from a Podfile. What only a linked bundle
# can answer is whether ld64 kept the symbols - see the note in
# lib/modules/cpp/qunleashed_export.h for when that is in doubt. Dart resolves
# these by name through DynamicLibrary.process(), which nothing in `flutter test`
# can exercise: that suite never links a Mach-O.
#
# The rule: for every architecture the main executable is built for, each symbol
# must be exported by the executable or by a framework that the bundle ships and
# the executable links, because one that nothing links is never loaded. (dyld
# would also load what those frameworks link; no library here is wired that way.)
# Deliberately not "which binary": every library is a framework of its own today,
# one of them was compiled into the executable before that, and Dart cannot tell
# the difference.
#
# `nm` reads the symbol table, while DynamicLibrary.process() resolves through
# dyld's export trie. They agree for the artifact checked here, which is the
# pre-strip `flutter build` product; they would not for a stripped archive, so
# do not repoint this at one without revisiting the tool.
#
# NM, LIPO and OTOOL are overridable so check_ffi_exports_test.sh can drive the
# comparison with stubs on a Linux runner.
set -Eeuo pipefail

NM="${NM:-nm}"
LIPO="${LIPO:-lipo}"
OTOOL="${OTOOL:-otool}"

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
CPP_DIR="${QUNLEASHED_CPP_DIR:-$ROOT_DIR/lib/modules/cpp}"

BINARY="${1:-}"
BUNDLE="${2:-}"

# `--list-symbols` prints the names this guard expects and exits.
#
# It exists so check_ffi_exports_test.sh can build its stub from the same
# derivation rather than a second copy of it. The test used to re-implement the
# extraction, which is how it came to miss a pointer-returning export that the
# guard had started finding - the test's own comment warns against keeping a
# second copy of the export list and then kept one.
if [[ "$BINARY" == "--list-symbols" ]]; then
  LIST_ONLY=1
  BINARY=""
else
  LIST_ONLY=0
fi

if ((!LIST_ONLY)) && [[ -z "$BINARY" || -z "$BUNDLE" ]]; then
  echo "::error::Usage: ${BASH_SOURCE[0]} <main-executable> <app-bundle-dir>" >&2
  echo "::error::   or: ${BASH_SOURCE[0]} --list-symbols" >&2
  exit 1
fi
if ((!LIST_ONLY)); then
  if [[ ! -f "$BINARY" ]]; then
    echo "::error::Main executable not found: $BINARY" >&2
    exit 1
  fi
  if [[ ! -d "$BUNDLE" ]]; then
    echo "::error::App bundle not found: $BUNDLE" >&2
    exit 1
  fi

  for command_name in "$NM" "$LIPO" "$OTOOL"; do
    if ! command -v "$command_name" >/dev/null 2>&1; then
      echo "::error::$command_name is required." >&2
      exit 1
    fi
  done
fi

# Read the expected names off the definitions rather than restating them, so an
# entry point added to any library is covered the day it is added.
#
# Read in a loop rather than with `mapfile`: this runs on macOS, whose /bin/bash
# is still 3.2 and has no such builtin.
SYMBOLS=()
while IFS= read -r symbol; do
  SYMBOLS+=("$symbol")
done < <(
  # `.*[^A-Za-z0-9_]` for the return type rather than one identifier: an
  # export returning a pointer spells it `const char *name(`, which is two
  # tokens and a star. The single-token version missed exactly those, and
  # the count check below is what would have caught it.
  find "$CPP_DIR" -name '*.c' -exec sed -nE \
    's/^QUNLEASHED_EXPORT[[:space:]]+.*[^A-Za-z0-9_](qunleashed_[A-Za-z0-9_]+)\(.*/\1/p' {} + |
    sort -u
)

# A regex that silently matched nothing would turn this guard into a rubber
# stamp - the exact failure it exists to prevent.
if ((${#SYMBOLS[@]} == 0)); then
  echo "::error::No QUNLEASHED_EXPORT definitions found under $CPP_DIR." >&2
  echo "::error::The guard can check nothing; fix its sed before trusting a green build." >&2
  exit 1
fi

# And one that matched *some* of them would be worse, because it looks like it
# worked. Counting the definitions a different way and comparing is the only
# thing that notices: the extraction above missed a pointer-returning export
# for as long as one existed, and the zero check above could not see it.
DEFINED=$(find "$CPP_DIR" -name '*.c' -exec grep -chE '^QUNLEASHED_EXPORT[[:space:]]' {} + |
  awk '{ total += $1 } END { print total + 0 }')
if ((${#SYMBOLS[@]} != DEFINED)); then
  echo "::error::Found $DEFINED QUNLEASHED_EXPORT definitions but extracted" \
    "${#SYMBOLS[@]} symbol names. The guard would check only some of them;" \
    "fix its sed before trusting a green build." >&2
  printf '::error::extracted: %s\n' "${SYMBOLS[*]}" >&2
  exit 1
fi

if ((LIST_ONLY)); then
  printf '%s
' "${SYMBOLS[@]}"
  exit 0
fi

# The main executable plus every Mach-O the bundle embeds. Non-Mach-O files in
# the framework directories (Info.plist, resources) make `nm` fail and are
# skipped by the `|| true` below rather than filtered up front.
IMAGES=("$BINARY")
while IFS= read -r candidate; do
  IMAGES+=("$candidate")
done < <(find "$BUNDLE" -path '*.framework/*' -type f -print 2>/dev/null)

# Read before the loop and not in its header, where a failure is ignored: with no
# architecture the loop compares nothing and the guard would pass.
if ! archs="$("$LIPO" -archs "$BINARY")" || [[ -z "$archs" ]]; then
  echo "::error::Could not read the architectures of $BINARY, so no entry point was checked." >&2
  exit 1
fi

missing=()
for arch in $archs; do
  # Nothing read here leaves every framework out, and so ends in the error below.
  linked="$("$OTOOL" -arch "$arch" -L "$BINARY" || true)"
  # -g external, -U defined only: exactly what dlsym can resolve. An image
  # without this slice, or that is not Mach-O at all, contributes nothing.
  exported=""
  for image in "${IMAGES[@]}"; do
    framework="${image%%.framework/*}"
    if [[ "$image" != "$BINARY" && "$linked" != *"/${framework##*/}.framework/"* ]]; then
      continue
    fi
    exported+="$("$NM" -gU -arch "$arch" "$image" 2>/dev/null || true)"$'\n'
  done
  for symbol in "${SYMBOLS[@]}"; do
    # The leading underscore is Mach-O's C symbol mangling.
    if ! grep -q "[[:space:]]_${symbol}\$" <<<"$exported"; then
      missing+=("$arch/$symbol")
    fi
  done
done

if ((${#missing[@]} > 0)); then
  echo "::error::Dart FFI entry points missing from $BUNDLE: ${missing[*]}" >&2
  echo "::error::The key and seed recovery tools that use them will fail at runtime." >&2
  echo "::error::Check lib/modules/cpp/qunleashed_export.h, that the library's" >&2
  echo "::error::apple/*_unity.c includes the source, that its pod is still in" >&2
  echo "::error::ios|macos/Podfile and built for that architecture, and that the" >&2
  echo "::error::bundle embeds its framework and the executable links it." >&2
  exit 1
fi

echo "FFI entry points present in $BUNDLE: ${SYMBOLS[*]}"
