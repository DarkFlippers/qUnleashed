#!/usr/bin/env bash
# The front of the Linux release asset. build/linux.sh appends the bundle to
# this file as a tar.gz, after the marker line that ends it, and every start of
# the asset unpacks the bundle into a fresh copy under $TMPDIR and runs the app
# from there. linux_launcher_test.sh is its test.
#
# Removing the copy is the launcher's job, and until #542 no launch that
# reached the app did it: the app was started with `exec`, which replaced this
# shell, so the EXIT trap that would have removed the copy never ran.
#
# Everything runs inside `main`, which bash parses whole before running any of
# it. The app is a child now, so this shell is still reading the file when the
# app exits, and an asset overwritten in place while the app ran would
# otherwise be read from the new file at the old offset.
set -Eeuo pipefail

APP_NAME="qunleashed"
TMP_ROOT="${TMPDIR:-/tmp}"
# A copy is named PREFIX<pid of the launcher that made it>. Since #542 a dot and
# a random suffix follow: mktemp creates the folder itself, and only if no
# folder of that name exists yet. The old fixed name let a folder another user
# had created first be unpacked into and run from.
PREFIX="${TMP_ROOT%/}/${APP_NAME}-self-"
MARKER="__QUNLEASHED_PAYLOAD_BELOW__"
# A lock file in the copy. The launcher takes the lock, and the descriptor it
# passes down holds it for the app and whatever the app starts. So the lock
# outlives a launcher that was killed, and any other launch can see it, from
# another pid namespace or through another path to the folder.
LOCK_NAME=".in-use"

# Is the copy's lock held? A copy with no lock file has no lock, and its
# launcher's pid alone decides. For one with a lock file, without a working
# flock the question cannot be asked, and the answer is yes: a copy kept by
# mistake costs space, but a copy removed by mistake takes a running app's
# files away.
locked() {
  [[ -e "$1/$LOCK_NAME" ]] && ! flock -n "$1/$LOCK_NAME" true 2>/dev/null
}

# Removes the copies earlier launches left: one per launch before #542, and
# one whenever a launcher is killed outright. A copy stays while the launcher
# named in it is alive or while its lock is held. Copies from before #542 have
# no lock, but their app ran under the launcher's pid, because `exec` keeps it.
# A reused pid keeps a stale copy, which is the safe direction.
remove_stale_copies() {
  local dir pid
  for dir in "$PREFIX"*; do
    pid="${dir#"$PREFIX"}"
    pid="${pid%%.*}"
    [[ -d "$dir" && -O "$dir" && "$pid" =~ ^[0-9]+$ ]] || continue
    [[ -e "/proc/$pid" ]] && continue
    locked "$dir" && continue
    # Best effort: one copy that cannot be removed must not stop the app.
    rm -rf -- "$dir" || true
  done
}

cleanup() {
  # This shell's hold on the lock goes first, so whatever still holds it is
  # the app. That happens when a signal with no trap below ends this shell
  # while the app runs. The copy then stays, for a later launch to remove.
  exec 9>&-
  locked "$WORK_DIR" && return
  rm -rf -- "$WORK_DIR" || echo "Could not remove $WORK_DIR; the next start will retry." >&2
}

main() {
  remove_stale_copies

  # Until the lock below is taken the copy has none, so for that moment a
  # launch in another pid namespace, which cannot see this pid, may remove it.
  # This launch then fails before the app starts; nothing running is lost.
  WORK_DIR="$(mktemp -d "$PREFIX$$.XXXXXX")"
  trap cleanup EXIT
  # Without a trap of its own, HUP or TERM ends this shell at once while the
  # app runs on, and the copy is left to the lock. With one, bash waits for the
  # app to exit and then removes the copy. INT needs no trap: bash already waits
  # for a foreground child on SIGINT.
  trap 'exit 129' HUP
  trap 'exit 143' TERM

  exec 9>"$WORK_DIR/$LOCK_NAME"
  # The folder is new, so only another launch's check, which holds the lock for
  # an instant, can be in the way, and a second rules that out. What fails is
  # then a missing flock or a filesystem with no locks, and the lock file goes
  # too: left there, it would read as held for good, and the copy would never
  # be removed. The copy is then judged by its launcher's pid alone.
  if ! flock -w 1 9 2>/dev/null; then
    exec 9>&-
    rm -f -- "$WORK_DIR/$LOCK_NAME"
  fi

  local archive_line status=0
  archive_line="$(awk "/^$MARKER$/ { print NR + 1; exit 0; }" "$0")"
  if [[ -z "$archive_line" ]]; then
    echo "Embedded payload marker not found." >&2
    exit 1
  fi

  # --no-same-owner: run as root, tar would otherwise give every file the build
  # machine's uid, which on this machine can be another user's.
  tail -n +"$archive_line" "$0" | tar --no-same-owner -xz -C "$WORK_DIR"
  # The archive's entry for the folder itself gives it the build's 755. Back to
  # mktemp's 700, so that no other user can open the lock and pin the copy.
  chmod 700 "$WORK_DIR"
  # A child, not `exec`, so that this shell is still here to clean up (#542).
  "$WORK_DIR/$APP_NAME" "$@" || status=$?
  exit "$status"
}

main "$@"; exit

__QUNLEASHED_PAYLOAD_BELOW__
