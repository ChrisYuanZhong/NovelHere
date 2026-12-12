#!/usr/bin/env python3
"""Every required-reason API the app's binary uses has its category in the privacy manifest.

release.sh runs this on the archive before anything is exported. Apple's "Describing use of
required reason API" lists APIs an app may use only for a declared reason, by category, in
PrivacyInfo.xcprivacy; App Store Connect answers an upload that uses one undeclared with
ITMS-91053. Builds 219 and 220 read ProcessInfo.systemUptime (system boot time) and
declared only disk space, user defaults and file timestamps.

This finds the APIs in the app's executable, the one Mach-O file (the packages are linked
in statically): the C functions and Foundation constants it imports (nm -u), and the
Objective-C selectors it names. It compares their categories with the app's own manifest,
which has to cover all of them. A category is reported once, with what was found. Every
reason in the manifest must be one Apple lists for its category (else ITMS-91055). The app
has no extensions or frameworks, which would need their own manifests; it stops if one
appears.

    python3 scripts/release/check-privacy.py path/to/NovelHere.app

Names each undeclared category and exits 1; prints "clean" and exits 0 if none.
"""

import pathlib
import plistlib
import subprocess
import sys

# From Apple's NSPrivacyAccessedAPIType reference, as they appear in a binary.
CATEGORIES = {
    "NSPrivacyAccessedAPICategoryFileTimestamp": {
        "imports": ["_stat", "_fstat", "_fstatat", "_lstat", "_getattrlist", "_getattrlistbulk",
                    "_fgetattrlist", "_getattrlistat", "_NSFileCreationDate",
                    "_NSFileModificationDate", "_NSURLContentModificationDateKey",
                    "_NSURLCreationDateKey"],
        "selectors": ["fileModificationDate", "fileCreationDate"],
    },
    "NSPrivacyAccessedAPICategorySystemBootTime": {
        "imports": ["_mach_absolute_time"],
        "selectors": ["systemUptime"],
    },
    "NSPrivacyAccessedAPICategoryDiskSpace": {
        "imports": ["_statfs", "_statvfs", "_fstatfs", "_fstatvfs",
                    "_NSURLVolumeAvailableCapacityKey",
                    "_NSURLVolumeAvailableCapacityForImportantUsageKey",
                    "_NSURLVolumeAvailableCapacityForOpportunisticUsageKey",
                    "_NSURLVolumeTotalCapacityKey", "_NSFileSystemFreeSize", "_NSFileSystemSize",
                    "_getattrlist", "_fgetattrlist", "_getattrlistat"],
        "selectors": ["volumeAvailableCapacity", "volumeAvailableCapacityForImportantUsage",
                      "volumeAvailableCapacityForOpportunisticUsage", "volumeTotalCapacity"],
    },
    "NSPrivacyAccessedAPICategoryActiveKeyboards": {
        "imports": [],
        "selectors": ["activeInputModes"],
    },
    "NSPrivacyAccessedAPICategoryUserDefaults": {
        "imports": ["_OBJC_CLASS_$_NSUserDefaults"],
        "selectors": ["standardUserDefaults"],
    },
}

# The reasons an app may give for its own use, per category (the SDK-only 0A2A.1 and
# C56D.1 are left out: they are for third-party SDKs' manifests).
REASONS = {
    "NSPrivacyAccessedAPICategoryFileTimestamp": {"DDA9.1", "C617.1", "3B52.1"},
    "NSPrivacyAccessedAPICategorySystemBootTime": {"35F9.1", "8FFB.1", "3D61.1"},
    "NSPrivacyAccessedAPICategoryDiskSpace": {"85F4.1", "E174.1", "7D9E.1", "B728.1"},
    "NSPrivacyAccessedAPICategoryActiveKeyboards": {"3EC4.1", "54BD.1"},
    "NSPrivacyAccessedAPICategoryUserDefaults": {"CA92.1", "1C8F.1", "AC6B.1"},
}


def main(argv):
    if len(argv) != 2:
        print("usage: check-privacy.py path/to/NovelHere.app", file=sys.stderr)
        return 2
    app = pathlib.Path(argv[1])
    for extra in ("Frameworks", "PlugIns", "Extensions"):
        if (app / extra).exists():
            print(f"check-privacy: {app / extra} exists; this check reads only the app's own "
                  "executable and manifest: extend it first", file=sys.stderr)
            return 1
    with (app / "Info.plist").open("rb") as file:
        executable = app / plistlib.load(file)["CFBundleExecutable"]
    manifest_path = app / "PrivacyInfo.xcprivacy"
    if not manifest_path.is_file():
        print(f"check-privacy: {manifest_path} is missing", file=sys.stderr)
        return 1
    with manifest_path.open("rb") as file:
        manifest = plistlib.load(file)
    entries = manifest.get("NSPrivacyAccessedAPITypes", [])
    declared = {entry.get("NSPrivacyAccessedAPIType") for entry in entries
                if entry.get("NSPrivacyAccessedAPITypeReasons")}
    invalid = [(entry.get("NSPrivacyAccessedAPIType"), reason) for entry in entries
               for reason in entry.get("NSPrivacyAccessedAPITypeReasons") or [None]
               if reason not in REASONS.get(entry.get("NSPrivacyAccessedAPIType"), ())]

    imports = set(subprocess.run(["xcrun", "nm", "-u", "-j", str(executable)], check=True,
                                 capture_output=True, text=True).stdout.split())
    listing = subprocess.run(["xcrun", "otool", "-v", "-s", "__TEXT", "__objc_methname",
                              str(executable)], check=True, capture_output=True, text=True).stdout
    selectors = {fields[1] for fields in (line.split(None, 1) for line in listing.splitlines()[2:])
                 if len(fields) == 2}

    used = {}
    for category, markers in CATEGORIES.items():
        found = [name for name in markers["imports"] if name in imports]
        found += [name for name in markers["selectors"] if name in selectors]
        if found:
            used[category] = found

    undeclared = {category: found for category, found in used.items() if category not in declared}
    for category, found in undeclared.items():
        print(f"check-privacy: the binary uses {', '.join(found)}, which needs "
              f"{category} with a reason in PrivacyInfo.xcprivacy (ITMS-91053)", file=sys.stderr)
    for category, reason in invalid:
        print(f"check-privacy: PrivacyInfo.xcprivacy gives {category} the reason {reason}, "
              f"which is not one Apple lists for it (ITMS-91055)", file=sys.stderr)
    if undeclared or invalid:
        return 1
    names = ", ".join(category.removeprefix("NSPrivacyAccessedAPICategory") for category in used)
    print(f"check-privacy: clean (required-reason APIs used: {names}; all declared)")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
