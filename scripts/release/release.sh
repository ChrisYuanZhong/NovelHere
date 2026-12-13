#!/bin/bash
# NovelHere's App Store release (README "Release"): archive, check, export, and only with
# --upload, upload to App Store Connect and tag the commit.
#
#   scripts/release/release.sh <TEAM_ID> [--upload]
#
# - TEAM_ID: the personal paid team's ID (developer.apple.com/account > Membership details).
#   An empty ID is refused, and so is every ID in scripts/release/refused-teams.local.txt
#   (gitignored, one team ID per line); the run stops when that file is missing, lists no
#   ID, or has a line that is not a team ID.
# - The working tree must be clean (no changes, no untracked files), so the build is exactly
#   the commit it is numbered after.
# - Version: the project's MARKETING_VERSION. Build number (CFBundleVersion): the commit count,
#   `git rev-list --count HEAD`, set when archiving (ExportOptions.plist keeps Xcode from
#   changing it). Commit before every new upload so the number rises.
# - Output, in build/release/v<version>-build<N>/ (gitignored): the archive and its log, the
#   filled export options, the exported .ipa (export/), and with --upload the upload (upload/).
#   A run replaces an earlier export-only run of the same build; it never deletes a folder
#   that holds an upload (the archive there is the only copy of that build's dSYMs).
# - Packages: the archive takes exactly the versions in the project's Package.resolved
#   (-onlyUsePackageVersionsFromResolvedFile) and stops if they would have to change, so a
#   fresh clone or a clean derived-data folder can't float a dependency to a newer release.
# - Before anything is exported, the archive is checked: its team and bundle ID, the app's
#   bundle ID, version, build and signing team, its binary (check-binary.sh: no coverage
#   counters, no DEBUG-only code), its App Intents text (check-intents.py: no description
#   says Siri, iPhone or Apple, which App Store Connect refuses in processing, after the
#   upload) and its privacy manifest (check-privacy.py: every required-reason API the binary
#   uses is declared, with reasons Apple lists for it).
# - --upload: uploads with the account signed in to Xcode, then tags v<version>-build<N>
#   (a local tag; push it yourself). Any run is refused when that tag exists or that build's
#   folder holds an upload: App Store Connect takes each build number once.
#
# Sourced, this file runs nothing. Run by zsh, it stops: zsh ends a script at a top-level
# `return`, so bash's sourcing test would end the run silently with status 0.
if [ -n "${ZSH_VERSION:-}" ]; then
    case "${ZSH_EVAL_CONTEXT:-}" in
        *:file*) return 0 ;;
    esac
    echo "release.sh: run it with bash or directly (scripts/release/release.sh), not with zsh" >&2
    exit 2
fi
(return 0 2>/dev/null) && return 0

set -euo pipefail

readonly bundle_id="com.chriszhong.NovelHere"
readonly refused_teams_file="$(cd "$(dirname "$0")" && pwd)/refused-teams.local.txt"

fail() {
    echo "release: $*" >&2
    exit 1
}

usage() {
    echo "usage: scripts/release/release.sh <TEAM_ID> [--upload]" >&2
    exit 2
}

# MARK: The arguments

team=""
team_given=0
upload=0
for argument in "$@"; do
    case "$argument" in
        --upload) upload=1 ;;
        -h | --help) usage ;;
        -*) fail "unknown option $argument" ;;
        *)
            [ "$team_given" -eq 0 ] || usage
            team=$argument
            team_given=1
            ;;
    esac
done

[ -n "$team" ] || fail "no team ID: pass the personal paid team's ID (developer.apple.com/account > Membership details)"
team=$(printf '%s' "$team" | tr '[:lower:]' '[:upper:]')
[ -f "$refused_teams_file" ] || fail "missing $refused_teams_file: list the team IDs NovelHere must never be released under, one per line"
# Only letters and digits count, so a byte order mark, CRLF line ends or spaces can't hide an
# ID. Each line that is not blank must be a team ID, and the file must list one: it fails safe.
refused_count=0
while IFS= read -r refused || [ -n "$refused" ]; do
    refused=$(printf '%s' "$refused" | LC_ALL=C tr -cd '[:alnum:]' | LC_ALL=C tr '[:lower:]' '[:upper:]')
    [ -n "$refused" ] || continue
    [[ $refused =~ ^[A-Z0-9]{10}$ ]] || fail "$refused_teams_file has a line that is not a team ID (10 letters and digits)"
    refused_count=$((refused_count + 1))
    [ "$team" != "$refused" ] || fail "$team is on the refused list (refused-teams.local.txt): NovelHere is released only under the personal team"
done <"$refused_teams_file"
[ "$refused_count" -gt 0 ] || fail "$refused_teams_file lists no team IDs: list the team IDs NovelHere must never be released under, one per line"
[[ $team =~ ^[A-Z0-9]{10}$ ]] || fail "'$team' is not a team ID (10 letters and digits)"

# MARK: The repository

script_dir=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$script_dir/../.." && pwd)
cd "$root"
[ -d NovelHere.xcodeproj ] || fail "$root is not the NovelHere repository"
[ -z "$(git status --porcelain)" ] || fail "the working tree is not clean (git status): commit first, so the build number says what was built"
head=$(git rev-parse HEAD)

# Every DEBUG launch argument the code reads is one check-binary.sh looks for.
markers=$("$script_dir/check-binary.sh" --markers)
for key in $(grep -rhoE '"NH[A-Za-z]+"' --include='*.swift' NovelHere NovelHereCore/Sources | tr -d '"' | sort -u || true); do
    grep -qx "$key" <<<"$markers" || fail "check-binary.sh does not look for the launch argument $key: add it to its list"
done

build=$(git rev-list --count HEAD)
version=$(xcodebuild -showBuildSettings -project NovelHere.xcodeproj -target NovelHere -configuration Release 2>/dev/null |
    awk -F' = ' '$1 ~ /^ *MARKETING_VERSION$/ && !seen { print $2; seen = 1 }' || true)
[ -n "$version" ] || fail "could not read MARKETING_VERSION"
tag="v$version-build$build"
out="$root/build/release/$tag"
archive="$out/NovelHere.xcarchive"
app="$archive/Products/Applications/NovelHere.app"
if git rev-parse -q --verify "refs/tags/$tag" >/dev/null; then
    fail "tag $tag exists: build $build was uploaded already, and App Store Connect takes a build number once. Commit, then run again."
fi
# An upload's folder is never replaced: its archive is the only copy of that build's dSYMs.
if [ -e "$out/upload" ] || [ -e "$out/upload.log" ]; then
    fail "$out holds an upload of build $build (upload.log): it is kept. Commit, then run again; if that upload never reached App Store Connect, move the folder away first."
fi
rm -rf "$out"
mkdir -p "$out"

# MARK: Archive

echo "release: archiving NovelHere $version ($build) for team $team (log: $out/archive.log)"
if ! xcodebuild archive \
    -project NovelHere.xcodeproj -scheme NovelHere -configuration Release \
    -destination 'generic/platform=iOS' -archivePath "$archive" -allowProvisioningUpdates \
    -onlyUsePackageVersionsFromResolvedFile \
    DEVELOPMENT_TEAM="$team" CODE_SIGN_STYLE=Automatic CURRENT_PROJECT_VERSION="$build" \
    >"$out/archive.log" 2>&1; then
    tail -n 30 "$out/archive.log" >&2
    fail "the archive failed (log: $out/archive.log)"
fi

# MARK: Check

value() {
    /usr/libexec/PlistBuddy -c "Print :$2" "$1" 2>/dev/null || true
}

expect() {
    [ "$2" = "$3" ] || fail "$1 is '$2', not '$3'; nothing was exported"
    echo "release: $1: $2"
}

[ -d "$app" ] || fail "the archive has no NovelHere.app"
expect "the archive's team" "$(value "$archive/Info.plist" ApplicationProperties:Team)" "$team"
expect "the archive's bundle ID" "$(value "$archive/Info.plist" ApplicationProperties:CFBundleIdentifier)" "$bundle_id"
expect "the app's bundle ID" "$(value "$app/Info.plist" CFBundleIdentifier)" "$bundle_id"
expect "the app's version" "$(value "$app/Info.plist" CFBundleShortVersionString)" "$version"
expect "the app's build" "$(value "$app/Info.plist" CFBundleVersion)" "$build"
expect "the app's signing team" "$(codesign -dvv "$app" 2>&1 | awk -F= '$1 == "TeamIdentifier" { print $2 }')" "$team"
"$script_dir/check-binary.sh" "$app" || fail "the binary check failed; nothing was exported"
python3 -I "$script_dir/check-intents.py" "$app" || fail "the App Intents check failed; nothing was exported"
python3 -I "$script_dir/check-privacy.py" "$app" || fail "the privacy manifest check failed; nothing was exported"

# MARK: Export, and with --upload, upload

options="$out/ExportOptions.plist"
cp "$script_dir/ExportOptions.plist" "$options"
plutil -replace teamID -string "$team" "$options"
local_options="$out/ExportOptions-export.plist"
cp "$options" "$local_options"
plutil -replace destination -string export "$local_options"

echo "release: exporting (log: $out/export.log)"
if ! xcodebuild -exportArchive -archivePath "$archive" -exportOptionsPlist "$local_options" \
    -exportPath "$out/export" -allowProvisioningUpdates >"$out/export.log" 2>&1; then
    tail -n 30 "$out/export.log" >&2
    fail "the export failed (log: $out/export.log)"
fi
ipa="$out/export/NovelHere.ipa"
[ -f "$ipa" ] || fail "the export made no NovelHere.ipa (log: $out/export.log)"
echo "release: exported $ipa"

if [ "$upload" -eq 0 ]; then
    echo "release: not uploaded and not tagged; run again with --upload to upload build $build and tag $tag"
    exit 0
fi

echo "release: uploading to App Store Connect (log: $out/upload.log)"
if ! xcodebuild -exportArchive -archivePath "$archive" -exportOptionsPlist "$options" \
    -exportPath "$out/upload" -allowProvisioningUpdates >"$out/upload.log" 2>&1; then
    tail -n 30 "$out/upload.log" >&2
    fail "the upload failed (log: $out/upload.log)"
fi
[ "$(git rev-parse HEAD)" = "$head" ] || fail "HEAD moved during the release; not tagged"
git tag -a "$tag" -m "NovelHere $version ($build), uploaded to App Store Connect" "$head"
echo "release: uploaded NovelHere $version ($build) and tagged $tag (git push origin $tag to share the tag)"
