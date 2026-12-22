#!/usr/bin/env python3
"""App Store Connect's checks on App Intents text that the build itself does not make.

release.sh runs this on the archive before anything is exported. App Store Connect turned
down build 219 (2026-12-12, error 90626 "Invalid Siri Support") because two App Intent
descriptions said "Siri"; the upload succeeded and the build failed in processing. Apple
does not document the check; others report the same error for "iPhone" and "Apple". This
reads every description in the app's App Intents metadata (Metadata.appintents) and its
translation in each language's Localizable.strings and .stringsdict (every variation), and
fails if any says one of those words. It reads the widget extension's metadata the same
way (its one intent has no description today). Any other extension or a framework would
have metadata of its own too; it stops if one appears.

    python3 scripts/release/check-intents.py path/to/NovelHere.app

Names each description it refuses and exits 1; prints "clean" and exits 0 if none does.
"""

import json
import pathlib
import plistlib
import re
import sys

REFUSED = re.compile("siri|iphone|apple", re.IGNORECASE)

# The app's one extension: its Live Activity and Control Center control (decision 151).
WIDGETS = "NovelHereWidgets.appex"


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


def descriptions(bundle):
    """A bundle's App Intent description keys, its languages, and the texts it may not use."""
    metadata = bundle / "Metadata.appintents" / "extract.actionsdata"
    keys = sorted(set(description_keys(json.loads(metadata.read_bytes()))))
    refused = [("source", key) for key in keys if REFUSED.search(key)]
    tables = sorted(bundle.glob("*.lproj/Localizable.strings")) + \
        sorted(bundle.glob("*.lproj/Localizable.stringsdict"))
    for table in tables:
        with table.open("rb") as file:
            strings = plistlib.load(file)
        language = table.parent.stem
        refused += [(language, text) for key in keys for text in texts(strings.get(key))
                    if REFUSED.search(text)]
    return keys, {table.parent.stem for table in tables}, refused


def main(argv):
    if len(argv) != 2:
        print("usage: check-intents.py path/to/NovelHere.app", file=sys.stderr)
        return 2
    app = pathlib.Path(argv[1])
    plug_ins = app / "PlugIns"
    extensions = sorted(plug_ins.iterdir()) if plug_ins.is_dir() else []
    unknown = [app / extra for extra in ("Frameworks", "Extensions") if (app / extra).exists()]
    unknown += [item for item in extensions if item.name != WIDGETS]
    if unknown:
        print(f"check-intents: {unknown[0]} exists; this check reads only the app and {WIDGETS}: "
              "extend it first", file=sys.stderr)
        return 1
    bundles = [app, *extensions]
    for bundle in bundles:
        if not (bundle / "Metadata.appintents" / "extract.actionsdata").is_file():
            print(f"check-intents: {bundle.name} has no App Intents metadata", file=sys.stderr)
            return 1

    found = [descriptions(bundle) for bundle in bundles]
    keys, languages, _ = found[0]
    if not keys:
        print("check-intents: the App Intents metadata has no descriptions", file=sys.stderr)
        return 1
    refused = [item for _, _, items in found for item in items]
    if refused:
        for language, text in refused:
            word = REFUSED.search(text).group(0)
            print(f"check-intents: {language}: an App Intent description says \"{word}\", "
                  f"which App Store Connect refuses (90626): {text}", file=sys.stderr)
        return 1
    print(f"check-intents: clean ({sum(len(keys) for keys, _, _ in found)} App Intent "
          f"descriptions, {len(languages)} languages: none says Siri, iPhone or Apple)")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
