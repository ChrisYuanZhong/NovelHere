#!/usr/bin/env python3
"""App Store Connect's checks on App Intents text that the build itself does not make.

release.sh runs this on the archive before anything is exported. App Store Connect turned
down build 219 (2026-12-12, error 90626 "Invalid Siri Support") because two App Intent
descriptions said "Siri"; the upload succeeded and the build failed in processing. This
reads every description in the app's App Intents metadata (Metadata.appintents) and its
translation in each language's Localizable.strings, and fails if any says "Siri".

    python3 scripts/release/check-intents.py path/to/NovelHere.app

Names each description it refuses and exits 1; prints "clean" and exits 0 if none does.
"""

import json
import pathlib
import plistlib
import re
import sys

SIRI = re.compile("siri", re.IGNORECASE)


def description_keys(node, inside=False):
    """Every localization key under a field whose name says it is a description."""
    if isinstance(node, dict):
        for name, value in node.items():
            here = inside or "description" in name.lower()
            if here and name == "key" and isinstance(value, str):
                yield value
            else:
                yield from description_keys(value, here)
    elif isinstance(node, list):
        for value in node:
            yield from description_keys(value, inside)


def main(argv):
    if len(argv) != 2:
        print("usage: check-intents.py path/to/NovelHere.app", file=sys.stderr)
        return 2
    app = pathlib.Path(argv[1])
    metadata = app / "Metadata.appintents" / "extract.actionsdata"
    if not metadata.is_file():
        print(f"check-intents: {metadata} is missing", file=sys.stderr)
        return 1
    keys = sorted(set(description_keys(json.loads(metadata.read_text()))))
    if not keys:
        print("check-intents: the App Intents metadata has no descriptions", file=sys.stderr)
        return 1

    refused = [("source", key) for key in keys if SIRI.search(key)]
    tables = sorted(app.glob("*.lproj/Localizable.strings"))
    for table in tables:
        with table.open("rb") as file:
            strings = plistlib.load(file)
        language = table.parent.stem
        refused += [(language, strings[key]) for key in keys
                    if isinstance(strings.get(key), str) and SIRI.search(strings[key])]

    if refused:
        for language, text in refused:
            print(f"check-intents: {language}: an App Intent description says \"Siri\", "
                  f"which App Store Connect refuses (90626): {text}", file=sys.stderr)
        return 1
    print(f"check-intents: clean ({len(keys)} App Intent descriptions, "
          f"{len(tables)} languages: none says \"Siri\")")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
