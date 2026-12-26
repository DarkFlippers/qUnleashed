#!/usr/bin/env python3
"""Writes Google Play's "What's new" text to stdout, from CHANGELOG.md.

    play_whats_new.py --channel dev|release

Google Play takes 500 characters of plain text. That is a few entries, so:

- **A dev build** gets every entry, newest first. The file holds what changed
  since the last release, and a tester on Google Play rarely has the build right
  before this one: a new upload cancels the review of the one before it.
- **A release** gets the main changes in the order the file has them, then a
  line saying where the rest is.

An entry that does not fit is skipped and the ones after it are still tried. No
authors, no pull request or issue numbers, and nothing only about a platform
Google Play does not serve.

A dev build with nothing to say prints nothing. What was left out, and why, goes to
stderr, which is the run's log.

QU_REPO_ROOT points the test at a repository of its own.
"""

import argparse
import os
import re
import subprocess
import sys
from pathlib import Path

LIMIT = 500
FULL_LIST = "Full list on GitHub"

# `check_changelog.sh` holds every entry to this shape.
ENTRY = re.compile(r"- (?P<area>[^:]+): \*\*(?P<title>.+)\*\* \(")

# Most entries about one platform have it as their area, but not all: "Firmware:
# An install over USB no longer stops partway on Macs". So the title is read
# too, and there a word for Android or a phone keeps the entry. An area that
# names Android always does. Case matters: "Windows" is not the app's windows,
# nor "Mac" a MAC address.
OTHER_PLATFORM = re.compile(
    r"\b(Windows|macOS|Macs?|Linux|iOS|iPadOS|iPhones?|iPads?|PCs?"
    r"|[Dd]esktops?|[Cc]omputers?)\b"
)
ANDROID = re.compile(r"\b(Android|[Pp]hones?|[Tt]ablets?|[Mm]obile)\b")


def is_elsewhere(area: str, title: str) -> bool:
    if ANDROID.search(area):
        return False
    if OTHER_PLATFORM.search(area):
        return True
    return bool(OTHER_PLATFORM.search(title)) and not ANDROID.search(title)


def git(root: Path, *args: str) -> str:
    return subprocess.run(
        ["git", "-C", str(root), *args],
        check=True,
        stdout=subprocess.PIPE,
        encoding="utf-8",
    ).stdout


def newest_first(root: Path) -> list[str]:
    """The file's lines, by when each was committed.

    Not by pull request number: one opened long ago can be merged last. Lines
    of one commit keep their order.
    """
    # Every line would be dated to the one commit a shallow checkout has.
    if git(root, "rev-parse", "--is-shallow-repository").strip() == "true":
        sys.exit("The checkout is shallow, so the entries have no dates.")
    dated, time = [], 0
    for line in git(root, "blame", "--line-porcelain", "CHANGELOG.md").split("\n"):
        if line.startswith("committer-time "):
            time = int(line.split()[1])
        elif line.startswith("\t"):
            dated.append((time, line[1:]))
    return [line for _, line in sorted(dated, key=lambda d: d[0], reverse=True)]


def main_changes(root: Path) -> list[str]:
    text = (root / "CHANGELOG.md").read_text(encoding="utf-8")
    return text.split("## Main changes\n")[1].split("\n## ")[0].split("\n")


def whats_new(lines: list[str], *last: str) -> str:
    """The entries among [lines] that fit, with [last] under them."""
    said: list[str] = []
    for line in lines:
        entry = ENTRY.match(line)
        if not entry:
            continue  # A heading, or the version.
        text = f"• {entry['area']}: {entry['title']}"
        if is_elsewhere(entry["area"], entry["title"]):
            print(f"Not for Android: {text}", file=sys.stderr)
        elif len("\n".join([*said, text, *last])) > LIMIT:
            print(f"Did not fit: {text}", file=sys.stderr)
        else:
            said.append(text)
    return "\n".join([*said, *last])


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--channel", required=True, choices=["dev", "release"])
    channel = parser.parse_args().channel
    root = Path(os.environ.get("QU_REPO_ROOT") or Path(__file__).resolve().parents[2])
    sys.stderr.reconfigure(encoding="utf-8")
    if channel == "dev":
        text = whats_new(newest_first(root))
    else:
        text = whats_new(main_changes(root), FULL_LIST)
    sys.stdout.reconfigure(encoding="utf-8", newline="\n")
    sys.stdout.write(text)  # No line break at the end: Google Play counts it.


if __name__ == "__main__":
    main()
