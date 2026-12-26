#!/usr/bin/env python3
"""Writes Google Play's "What's new" text to stdout, from the release page.

    play_whats_new.py --channel dev|release <page>

The page is what `release_body.sh` wrote for this build. That script decides
what is new and since which build, so the two cannot disagree.

Google Play takes 500 characters of plain text:

- **A dev build** gets every entry on its page: what the previous dev build did
  not have. Where there is none to show, it gets a line that does not claim
  nothing changed: code can change without an entry.
- **A release** gets the main changes, then a line saying where the rest is.

An entry that does not fit is skipped and the ones after it are still tried. No
authors, no pull request or issue numbers, and nothing only about a platform
Google Play does not serve. Entries left out for either reason go to stderr,
which is the run's log.
"""

import argparse
import re
import sys
from pathlib import Path

LIMIT = 500
FULL_LIST = "Full list on GitHub"
NO_ENTRY = f"Small internal changes. {FULL_LIST}"

# How `release_body.sh` starts the notes of a commit it already published.
REBUILD = "Nothing new: this is a rebuild"

# `check_changelog.sh` holds every entry to this shape. The commit subjects a
# page lists when nothing was added do not have it.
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


def for_android(page: str) -> list[str]:
    """The entries on [page], each as Google Play shows it."""
    entries = []
    for line in page.split("\n"):
        entry = ENTRY.match(line)
        if not entry:
            continue
        text = f"• {entry['area']}: {entry['title']}"
        if is_elsewhere(entry["area"], entry["title"]):
            print(f"Not for Android: {text}", file=sys.stderr)
        else:
            entries.append(text)
    return entries


def fitting(entries: list[str], *last: str) -> str:
    """The [entries] that fit, with [last] under them."""
    said: list[str] = []
    for text in entries:
        if len("\n".join([*said, text, *last])) > LIMIT:
            print(f"Did not fit: {text}", file=sys.stderr)
        else:
            said.append(text)
    return "\n".join([*said, *last])


def whats_new(channel: str, page: str) -> str:
    if channel == "release":
        main = page.partition("## Main changes")[2].partition("\n## ")[0]
        return fitting(for_android(main), FULL_LIST)
    entries = for_android(page)
    # Not for a rebuild. Google Play refuses a number it already has, so it
    # shows this text only if it never got the first build, and what was new in
    # that one is not known here.
    if not entries and f"\n{REBUILD}" not in page:
        return NO_ENTRY
    # That line alone for a rebuild, and when no entry fits.
    return fitting(entries) or FULL_LIST


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--channel", required=True, choices=["dev", "release"])
    parser.add_argument("page", type=Path)
    args = parser.parse_args()
    sys.stderr.reconfigure(encoding="utf-8")
    sys.stdout.reconfigure(encoding="utf-8", newline="\n")
    page = args.page.read_text(encoding="utf-8")
    # No line break at the end: Google Play counts it.
    sys.stdout.write(whats_new(args.channel, page))


if __name__ == "__main__":
    main()
