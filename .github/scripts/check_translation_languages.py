#!/usr/bin/env python3
"""Fails when two languages enabled in Crowdin would arrive as one file.

    check_translation_languages.py < project.json

project.json is what `GET /projects/{id}` answers.

`crowdin.yml` names a file by Crowdin's two-letter code, which has no country
in it: German and Austrian German are both `app_de.arb`. The download keeps one
of the two without an error, and an English variant would replace the source.
So this runs before it.

Another file name for the second one would not be enough. The app saves the
chosen language without its country, so it cannot hold two variants of one.
docs/adr/0016-the-translation-branch-has-one-owner.md has the rest.
"""

import json
import sys


def main() -> int:
    project = json.load(sys.stdin)["data"]
    files: dict[str, list[str]] = {}
    for language in [project["sourceLanguage"], *project["targetLanguages"]]:
        files.setdefault(language["twoLettersCode"], []).append(
            f"{language['name']} ({language['id']})"
        )

    shared = {code: names for code, names in files.items() if len(names) > 1}
    if not shared:
        print(f"{len(files)} languages, each with a file of its own.")
        return 0
    for code, names in shared.items():
        print(f"::error::{' and '.join(names)} would share app_{code}.arb.")
    print("The app holds one variant of a language. Disable the others in Crowdin.")
    return 1


if __name__ == "__main__":
    sys.exit(main())
