#!/usr/bin/env python3
"""App Store Connect's checks on App Intents text that the build itself does not make.

release.sh runs this on the archive before anything is exported. App Store Connect turned
down build 219 (2026-12-12, error 90626 "Invalid Siri Support") because two App Intent
descriptions said "Siri"; the upload succeeded and the build failed in processing. Apple
does not document the check; others report the same error for "iPhone" and "Apple". This
reads every description in the app's App Intents metadata (Metadata.appintents) and its
translation in each language's Localizable.strings and .stringsdict (every variation), and
fails if any says one of those words. The app has no extensions or frameworks, whose
metadata it would have to read too; it stops if one appears.

    python3 scripts/release/check-intents.py path/to/NovelHere.app

Names each description it refuses and exits 1; prints "clean" and exits 0 if none does.
"""

import json
import pathlib
import plistlib
import re
import sys

REFUSED = re.compile("siri|iphone|apple", re.IGNORECASE)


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


def texts(node):
    """Every string in a localized value: a plain string, or a .stringsdict variation tree."""
    if isinstance(node, str):
        yield node
    elif isinstance(node, dict):
        for value in node.values():
            yield from texts(value)


def main(argv):
    if len(argv) != 2:
        print("usage: check-intents.py path/to/NovelHere.app", file=sys.stderr)
        return 2
    app = pathlib.Path(argv[1])
    for extra in ("Frameworks", "PlugIns", "Extensions"):
        if (app / extra).exists():
            print(f"check-intents: {app / extra} exists; this check reads only the app's own "
                  "metadata: extend it first", file=sys.stderr)
            return 1
    metadata = app / "Metadata.appintents" / "extract.actionsdata"
    if not metadata.is_file():
        print(f"check-intents: {metadata} is missing", file=sys.stderr)
        return 1
    keys = sorted(set(description_keys(json.loads(metadata.read_bytes()))))
    if not keys:
        print("check-intents: the App Intents metadata has no descriptions", file=sys.stderr)
        return 1

    refused = [("source", key) for key in keys if REFUSED.search(key)]
    tables = sorted(app.glob("*.lproj/Localizable.strings")) + \
        sorted(app.glob("*.lproj/Localizable.stringsdict"))
    for table in tables:
        with table.open("rb") as file:
            strings = plistlib.load(file)
        language = table.parent.stem
        refused += [(language, text) for key in keys for text in texts(strings.get(key))
                    if REFUSED.search(text)]

    if refused:
        for language, text in refused:
            word = REFUSED.search(text).group(0)
            print(f"check-intents: {language}: an App Intent description says \"{word}\", "
                  f"which App Store Connect refuses (90626): {text}", file=sys.stderr)
        return 1
    languages = len({table.parent for table in tables})
    print(f"check-intents: clean ({len(keys)} App Intent descriptions, "
          f"{languages} languages: none says Siri, iPhone or Apple)")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
