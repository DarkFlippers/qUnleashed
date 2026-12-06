#!/usr/bin/env bash
# Covers build/linux_launcher.sh, the front of the Linux release asset. Nothing
# else runs it before a user does. For every release up to #542 it left a whole
# unpacked app in /tmp on each launch, and nothing reported that, because the
# launch itself worked.
#
# The asset under test is assembled the way build/linux.sh assembles it: the
# launcher with a tar.gz appended. The app inside is a stand-in that records
# where it ran from and its arguments, then exits or waits to be released.
# The paths contain spaces, so every case also checks the quoting.
#
# What matters most is that a copy is never removed while its app runs. So the
# signal cases check the copy while the app is held, and the lock is exercised
# from both sides: by a launcher's own cleanup after an untrapped signal, and by
# the next launch after a launcher was killed outright.
#
# Linux only: the launcher reads /proc. Signals go to a launcher started with
# their default dispositions restored. A script's background job starts with
# SIGINT ignored, and a launcher started that way would pass the SIGINT case
# without ever receiving the signal.
set -Eeuo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LAUNCHER="$HERE/build/linux_launcher.sh"
TMP="$(mktemp -d)"
held_pid=""
cleanup() {
  # Release any held app first: a launcher defers TERM until its app exits.
  : >"$TMP/release" 2>/dev/null || true
  if [[ -n "$held_pid" ]]; then kill "$held_pid" 2>/dev/null || true; fi
  chmod -R u+w "$TMP" 2>/dev/null || true
  # The run-as-root case leaves root's files if it fails part way.
  rm -rf "$TMP" 2>/dev/null || sudo -n rm -rf "$TMP" 2>/dev/null || true
}
trap cleanup EXIT
failures=0

pass() { printf '  ok    %s\n' "$1"; }
# A case this machine cannot run. On a GitHub runner every case can, so there
# it fails rather than going quietly missing.
skip() {
  if [[ "${GITHUB_ACTIONS:-}" == true ]]; then
    fail "$1" "skipped on a GitHub runner, which can run it: $2"
  else
    printf '  skip  %s (%s)\n' "$1" "$2"
  fi
}
fail() {
  printf '  FAIL  %s\n' "$1"
  [[ -n "${2:-}" ]] && printf '%s\n' "$2" | sed 's/^/          /'
  failures=$((failures + 1))
}

echo "linux_launcher.sh"

# --- fixtures ---------------------------------------------------------------

ROOT="$TMP/t mp"        # the launcher's TMPDIR
REPORT="$TMP/report"    # where the stand-in app writes
mkdir -p "$ROOT" "$REPORT" "$TMP/payload" "$TMP/as set"

# The report appears in one rename, after the arguments, so a waiter never
# reads it half written. A held app gives up after 20 s, so an aborted run
# leaves nothing behind.
cat >"$TMP/payload/qunleashed" <<'APP'
#!/usr/bin/env bash
printf '%s\n' "$@" >"$REPORT/args"
stat -c %u "$0" >"$REPORT/owner"
dirname "$0" >"$REPORT/dir.new" && mv "$REPORT/dir.new" "$REPORT/dir"
if [[ -n "${HOLD:-}" ]]; then
  for ((i = 0; i < 400; i++)); do
    [[ -e "$HOLD" ]] && break
    sleep 0.05
  done
fi
exit "${APP_STATUS:-0}"
APP
chmod +x "$TMP/payload/qunleashed"
# Owned by a user this machine does not have, as the release's files are owned
# by the build machine's uid. NAME:UID, because tar 1.30 takes "+4242" for a
# user name, finds no such user, and extracts as root, which tests nothing.
tar -C "$TMP/payload" --owner=qunleashed-test:4242 --group=qunleashed-test:4242 -czf "$TMP/payload.tar.gz" .
ASSET="$TMP/as set/qunleashed_test_linux_x64"
cat "$LAUNCHER" "$TMP/payload.tar.gz" >"$ASSET"
chmod +x "$ASSET"

# Everything below tests this launcher, so it has to be the one the release
# ships. A merge that brought back the old inline launcher, which nothing else
# here would notice, would leave this suite green and testing nothing.
build="$HERE/build/linux.sh"
if grep -qF 'cat "$ROOT_DIR/.github/scripts/build/linux_launcher.sh" "$ARCHIVE" > "$OUT_FILE"' "$build" &&
  (($(grep -c '> *"$OUT_FILE"' "$build") == 1)); then
  pass "build/linux.sh writes the asset once, from this launcher"
else
  fail "build/linux.sh writes the asset once, from this launcher" \
    "$(grep -n 'OUT_FILE' "$build")"
fi

# Restores the default dispositions of the signals this suite sends, and of
# the two Python itself ignores, then execs the rest of the line. Python
# because `env --default-signal` needs coreutils 8.31, and the Ubuntu 20.04
# that WSL often runs has 8.30.
DEFAULT_SIGNALS='import os, signal, sys
for s in ("SIGHUP", "SIGINT", "SIGTERM", "SIGUSR1", "SIGPIPE", "SIGXFSZ"):
    signal.signal(getattr(signal, s), signal.SIG_DFL)
os.execvp(sys.argv[1], sys.argv[1:])'

# An array rather than a function: a backgrounded function runs in a subshell,
# so `$!` would be the subshell's pid. Everything here execs the next thing, so
# `$!` is the launcher's. A case that needs another PATH passes it after this:
# env applies its assignments in order, so the last PATH wins.
LAUNCH=(python3 -I -c "$DEFAULT_SIGNALS"
  env -i PATH="$PATH" TMPDIR="$ROOT" REPORT="$REPORT")

# PATH directories holding every tool but flock: one with no flock at all, and
# one whose flock fails as util-linux's does on a filesystem with no locks. One
# ln per folder rather than per tool, which took most of this suite's time.
NOFLOCK="$TMP/noflock-bin"
BROKEN="$TMP/broken-flock-bin"
for dir in "$NOFLOCK" "$BROKEN"; do
  mkdir -p "$dir"
  ln -sf -t "$dir" /usr/bin/*
  # /bin is a link to usr/bin wherever /usr is merged, as on every runner.
  [[ /bin -ef /usr/bin ]] || ln -sf -t "$dir" /bin/*
  rm -f "$dir/flock"
done
printf '%s\n' '#!/bin/sh' 'echo "flock: $*: No locks available" >&2' 'exit 71' >"$BROKEN/flock"
chmod +x "$BROKEN/flock"

# Runs the rest of the line every 50 ms until it succeeds, at most $1 times.
poll() {
  local tries="$1" i
  shift
  for ((i = 0; i < tries; i++)); do
    "$@" && return 0
    sleep 0.05
  done
  return 1
}

# Waits up to five seconds for a file to appear.
wait_for() { poll 100 test -e "$1"; }

gone() { ! kill -0 "$1"; }

# Waits up to ten seconds for a background launcher to end, and sets `status`
# to how it ended. One that does not end is killed, and says so in `status`.
finish() {
  # Quietly: bash reports a background job that a signal ended, on whatever
  # stderr it has when it reaps it.
  {
    # One that ends in the last moment is gone before the kill, which fails.
    poll 200 gone "$1" || kill -9 "$1" || true
    status=0
    wait "$1" || status=$?
  } 2>/dev/null
  held_pid=""
}

# Waits up to ten seconds for a copy's lock to come free, which is its app
# exiting. An app whose launcher was killed is not this shell's child, so this
# is the only way to wait for it.
wait_unlocked() {
  # Gone already, which an earlier case has reported. flock would otherwise
  # make a new lock file and wait on that.
  [[ -e "$1/.in-use" ]] || return 0
  poll 200 flock -n "$1/.in-use" true
}

copies() { find "$ROOT" -mindepth 1 -maxdepth 1 -name 'qunleashed-self-*' | sort; }

# A pid with nothing running under it: one that has just exited.
dead_pid() {
  true &
  local pid=$!
  wait "$pid"
  echo "$pid"
}

# Starts a launch whose app waits for $TMP/release, and sets `held_pid` and
# `ran_in`. What the launch prints goes to $TMP/held.out. Returns 1, already
# reported, if the app never started.
start_held() {
  rm -f "$REPORT/dir" "$TMP/release"
  "${LAUNCH[@]}" HOLD="$TMP/release" APP_STATUS="${1:-0}" "$ASSET" >"$TMP/held.out" 2>&1 &
  held_pid=$!
  if ! wait_for "$REPORT/dir"; then
    fail "the held app started" "no report after five seconds"
    : >"$TMP/release"
    finish "$held_pid"
    return 1
  fi
  ran_in="$(cat "$REPORT/dir")"
}

# --- a normal run -----------------------------------------------------------

status=0
"${LAUNCH[@]}" APP_STATUS=7 "$ASSET" "one two" three || status=$?
ran_in="$(cat "$REPORT/dir" 2>/dev/null || true)"

if ((status == 7)) && [[ "$(cat "$REPORT/args")" == $'one two\nthree' ]]; then
  pass "the app gets its arguments, and its exit status comes back"
else
  fail "the app gets its arguments, and its exit status comes back" \
    "status $status, arguments: $(cat "$REPORT/args" 2>/dev/null)"
fi

# The case #542 is about.
if [[ "$ran_in" == "$ROOT/qunleashed-self-"* && ! -e "$ran_in" && -z "$(copies)" ]]; then
  pass "the copy is removed when the app exits"
else
  fail "the copy is removed when the app exits" "ran in '$ran_in'; left: $(copies)"
fi

# --- a signal to the launcher while the app runs ------------------------------

# HUP and TERM are trapped so that bash waits for the app and then removes the
# copy. Without the trap the launcher ends at once and leaves the copy to the
# app's lock, so it is still there after the app exits; the status is 128+n
# either way. INT is not trapped: bash waits for the app by itself, and the
# status is then the app's own.
for signal in HUP:129 TERM:143 INT:5; do
  name="${signal%%:*}"
  want="${signal##*:}"
  start_held 5 || continue
  # Checked here because this is the one place the launcher's pid is known:
  # the sweep reads a copy's owner from this part of its name.
  if [[ "${ran_in##*/}" =~ ^qunleashed-self-$held_pid\.[A-Za-z0-9]{6}$ ]]; then
    pass "SIG$name: the copy is named after the launcher's pid, with a random suffix"
  else
    fail "SIG$name: the copy is named after the launcher's pid, with a random suffix" \
      "launcher $held_pid, copy '$ran_in'"
  fi
  kill -s "$name" "$held_pid"
  sleep 0.3
  if [[ -x "$ran_in/qunleashed" ]]; then
    pass "SIG$name to the launcher leaves the copy while the app runs"
  else
    fail "SIG$name to the launcher leaves the copy while the app runs" \
      "'$ran_in' is gone while the app is still running"
  fi
  : >"$TMP/release"
  finish "$held_pid"
  if ((status == want)) && [[ ! -e "$ran_in" ]]; then
    pass "SIG$name: the copy is removed once the app exits, status $want"
  else
    fail "SIG$name: the copy is removed once the app exits, status $want" \
      "status $status; '$ran_in' $([[ -e "$ran_in" ]] && echo exists || echo is gone)"
  fi
done

# USR1 has no trap, so it ends the launcher while the app runs on. Cleanup then
# runs with the app still holding the lock, and must leave the copy alone.
if start_held; then
  kill -s USR1 "$held_pid"
  finish "$held_pid"
  if ((status == 138)) && [[ -x "$ran_in/qunleashed" ]]; then
    pass "an untrapped signal ends the launcher, and its cleanup leaves the running app's copy"
  else
    fail "an untrapped signal ends the launcher, and its cleanup leaves the running app's copy" \
      "status $status; '$ran_in' $([[ -e "$ran_in" ]] && echo exists || echo is gone)"
  fi
  : >"$TMP/release"
  wait_unlocked "$ran_in" || fail "the orphaned app exits" "its lock is still held"
  "${LAUNCH[@]}" "$ASSET" >/dev/null || fail "a launch after an orphaned app" "status $?"
  if [[ ! -e "$ran_in" ]]; then
    pass "the next launch removes that copy once the app has exited"
  else
    fail "the next launch removes that copy once the app has exited" "'$ran_in' is still there"
  fi
fi

# A launcher killed outright runs no cleanup at all, and its pid is gone, so
# only the lock the app inherited keeps the next launch off its copy. A launch
# that cannot ask about a lock file that is there has to keep the copy too.
if start_held; then
  kill -9 "$held_pid"
  finish "$held_pid"
  for how in "with flock:$PATH" "without flock:$NOFLOCK" "with a failing flock:$BROKEN"; do
    "${LAUNCH[@]}" PATH="${how#*:}" "$ASSET" >/dev/null 2>&1 ||
      fail "a launch ${how%%:*} beside a killed launcher's app" "status $?"
    if [[ -x "$ran_in/qunleashed" ]]; then
      pass "a killed launcher's copy is kept while its app runs, by a launch ${how%%:*}"
    else
      fail "a killed launcher's copy is kept while its app runs, by a launch ${how%%:*}" \
        "'$ran_in' was removed while its app was still running"
    fi
  done
  : >"$TMP/release"
  wait_unlocked "$ran_in" || fail "the orphaned app exits" "its lock is still held"
fi

# --- the asset replaced while the app runs ------------------------------------

# Saving a new download over the asset writes into the same file, and bash
# reads a script as it runs it. Without `main`, the launcher would carry on
# from the new file at its old offset once the app exits.
if start_held 4; then
  if [[ "$(stat -c %a "$ran_in")" == 700 ]]; then
    pass "only its own user can open the copy"
  else
    fail "only its own user can open the copy" "'$ran_in' is $(stat -c %a "$ran_in")"
  fi
  for ((i = 0; i < 500; i++)); do echo "echo replaced $i"; done >"$ASSET"
  : >"$TMP/release"
  finish "$held_pid"
  cat "$LAUNCHER" "$TMP/payload.tar.gz" >"$ASSET"
  if ((status == 4)) && [[ ! -s "$TMP/held.out" ]]; then
    pass "an asset replaced while the app runs does not change how the launch ends"
  else
    fail "an asset replaced while the app runs does not change how the launch ends" \
      "status $status; printed: $(head -3 "$TMP/held.out")"
  fi
fi

# --- without working locks --------------------------------------------------

# flock is util-linux's, which every distribution this supports installs, but
# a launcher that took its absence, or a filesystem with no locks, for a held
# lock would never remove anything.
for how in "without flock:$NOFLOCK" "with a failing flock:$BROKEN"; do
  rm -f "$REPORT/dir"
  status=0
  "${LAUNCH[@]}" PATH="${how#*:}" APP_STATUS=3 "$ASSET" 2>"$TMP/flock.err" || status=$?
  ran_in="$(cat "$REPORT/dir" 2>/dev/null || true)"
  if ((status == 3)) && [[ -n "$ran_in" && ! -e "$ran_in" && ! -s "$TMP/flock.err" ]]; then
    pass "${how%%:*}, the app still starts and its copy is still removed, quietly"
  else
    fail "${how%%:*}, the app still starts and its copy is still removed, quietly" \
      "status $status; ran in '$ran_in'; printed: $(cat "$TMP/flock.err")"
  fi
done

# --- copies earlier launches left -------------------------------------------

stale_old="$ROOT/qunleashed-self-$(dead_pid)"          # before #542
stale_new="$ROOT/qunleashed-self-$(dead_pid).AbC123"   # a killed launcher's
live="$ROOT/qunleashed-self-$$.LiVe01"                 # this shell is alive
odd="$ROOT/qunleashed-self-notapid"
stuck="$ROOT/qunleashed-self-$(dead_pid).StUcK1"       # cannot be fully removed
for dir in "$stale_old" "$stale_new" "$live" "$odd" "$stuck"; do
  mkdir -p "$dir"
  : >"$dir/data"
done
mkdir -p "$stuck/ro"
: >"$stuck/ro/f"
chmod 500 "$stuck/ro"

# Root-owned, and empty, so that only the ownership check can keep it: the
# parent folder is ours, so an empty folder in it is removable whoever owns it.
foreign="$ROOT/qunleashed-self-$(dead_pid).Other1"
if ((EUID != 0)) && sudo -n mkdir "$foreign" 2>/dev/null; then
  have_foreign=1
else
  have_foreign=""
fi

rm -f "$REPORT/dir"
status=0
"${LAUNCH[@]}" "$ASSET" >/dev/null 2>"$TMP/stuck.err" || status=$?

if [[ ! -e "$stale_old" && ! -e "$stale_new" ]]; then
  pass "copies whose launcher is gone are removed, in both name formats"
else
  fail "copies whose launcher is gone are removed, in both name formats" "left: $(copies)"
fi

if [[ -e "$live/data" ]]; then
  pass "a copy whose launcher is still running is kept"
else
  fail "a copy whose launcher is still running is kept" "'$live' was removed"
fi

if [[ -e "$odd/data" ]]; then
  pass "a folder whose name carries no pid is left alone"
else
  fail "a folder whose name carries no pid is left alone" "'$odd' was removed"
fi

# Meaningless as root, which can remove the read-only folder too.
if ((EUID == 0)); then
  skip "a copy that cannot be removed does not stop the app" "running as root"
elif ((status == 0)) && [[ -e "$REPORT/dir" && -e "$stuck/ro/f" && ! -e "$stuck/data" ]]; then
  pass "a copy that cannot be removed does not stop the app"
else
  fail "a copy that cannot be removed does not stop the app" \
    "status $status; app ran: $([[ -e "$REPORT/dir" ]] && echo yes || echo no); $(cat "$TMP/stuck.err")"
fi

if [[ -z "$have_foreign" ]]; then
  skip "another user's copy is left alone" "needs a user other than root, with passwordless sudo"
elif [[ -d "$foreign" ]]; then
  pass "another user's copy is left alone"
  sudo -n rmdir "$foreign"
else
  fail "another user's copy is left alone" "'$foreign' was removed"
fi

# --- run as root ------------------------------------------------------------

# Last, because root's launch leaves root's files in the report folder.
#
# Someone starts the asset with sudo. tar run as root gives every file the
# owner the archive records unless told not to, and the release's is the build
# machine's uid, which on this machine can be another user's.
if ((EUID == 0)); then
  as_root=("${LAUNCH[@]}")
elif sudo -n true 2>/dev/null; then
  as_root=(sudo -n "${LAUNCH[@]}")
else
  as_root=()
fi
if ((${#as_root[@]} == 0)); then
  skip "run as root, the copy is root's and not the archive's owner's" "needs root or passwordless sudo"
else
  rm -f "$REPORT/owner"
  status=0
  "${as_root[@]}" APP_STATUS=6 "$ASSET" >/dev/null 2>&1 || status=$?
  owner="$(cat "$REPORT/owner" 2>/dev/null || true)"
  if ((status == 6)) && [[ "$owner" == 0 ]]; then
    pass "run as root, the copy is root's and not the archive's owner's"
  else
    fail "run as root, the copy is root's and not the archive's owner's" \
      "status $status; the app's owner was uid '$owner'"
  fi
fi

echo
if ((failures)); then
  echo "::error::linux_launcher.sh: $failures case(s) failed."
  exit 1
fi
echo "All checks passed."
