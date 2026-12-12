#!/bin/bash
# What must never ship in NovelHere's App Store build (README "Release"; release.sh runs this
# on the archive before anything is exported): coverage counters (`__llvm_prf` sections, from
# a build with code coverage on) and DEBUG-only code, found by its strings.
#
#   scripts/release/check-binary.sh path/to/NovelHere.app   names what it found and exits 1;
#                                                          prints "clean" and exits 0 if none
#   scripts/release/check-binary.sh --markers              prints the strings it looks for
#
# The strings: every DEBUG launch argument (`-HB...`, read only inside `#if DEBUG`; listed in
# NovelHere/AppModel+Debug.swift; release.sh refuses to run when the code reads one this list
# lacks), the DEBUG fixtures, and the names of DEBUG-only types. An optimized build folds a
# string literal of 15 bytes or fewer into instructions, so in a Release build the longer
# names and the type names (which the Swift metadata keeps) are the ones that find DEBUG
# code; the short ones find an unoptimized build. Checked 2026-12-10: a Release build with
# DEBUG compiled in shows 44 of these strings, a Debug build 66, a Release archive none.
# Coverage: `xcodebuild build -scheme NovelHere` instruments even Release (the scheme's
# generated test plan gathers coverage); `xcodebuild archive` does not, and that archive
# was clean.
# (NHImportConfig, removed by decision 87, and addFixtureVoices, a function name the
# mangling splits, match nothing today; they stay listed in case they come back as strings.)
#
# Sourced, this file runs nothing. Run by zsh, it stops: zsh ends a script at a top-level
# `return`, so bash's sourcing test would end the run silently with status 0.
if [ -n "${ZSH_VERSION:-}" ]; then
    case "${ZSH_EVAL_CONTEXT:-}" in
        *:file*) return 0 ;;
    esac
    echo "check-binary.sh: run it with bash or directly (scripts/release/check-binary.sh), not with zsh" >&2
    exit 2
fi
(return 0 2>/dev/null) && return 0

set -euo pipefail

markers() {
    cat <<'MARKERS'
NHAddAzureVoice
NHAddReplacement
NHAddReplacementAfter
NHAheadTargetOverride
NHAzureBudget
NHAzureBudgetRemainder
NHAzureBudgetReset
NHDownloadCapCharacters
NHDownloadFont
NHDownloadHours
NHDownloadStates
NHFakeActiveVoice
NHFakeContinuedTask
NHFakeContinuedTaskAttachDelay
NHFakeContinuedTaskExpiry
NHFakePath
NHFakeReaderSheet
NHFontAllowCellular
NHFontDownloadFail
NHFontNetwork
NHFontReport
NHGrantConsent
NHImportBook
NHImportConfig
NHInitialTab
NHInjectDownloadFault
NHLoseAudioOutput
NHMeasureLocalRates
NHNoticeAXProbe
NHOpenContents
NHOpenFirstBook
NHOpenReaderPlayer
NHPageTurn
NHPagedBenchScrub
NHPlay
NHPlayFirst
NHPostDownloadNotification
NHRemotePlayAfter
NHRequestSizeOverride
NHResetData
NHReturnBench
NHScrollBench
NHScrollBenchScrub
NHSeedVoiceList
NHSetRateAfter
NHShowClearQuestion
NHShowFirstRun
NHShowNotice
NHShowNoticeHold
NHStopAfter
NHVerifyVoices
NHVoiceListStub
LocalAzureFixture
addFixtureVoices
FixtureVoiceIdentity
FixtureVoicesResult
AzureSpendGuard
UserDefaultsSpendGuardStore
CTFontAllowCellular
DebugContinuedProcessing
DebugContinuedTask
DebugDownloads
DebugFonts
DebugLaunch
DebugListening
DebugOfflineCloud
DebugOutputLoss
DebugPathMonitor
DebugVoices
DownloadsDebug
NoticeDebug
ScriptedFailureFontMatcher
PagedScrubBench
MARKERS
}

usage() {
    echo "usage: scripts/release/check-binary.sh path/to/NovelHere.app | --markers" >&2
    exit 2
}

[ $# -eq 1 ] || usage
if [ "$1" = "--markers" ]; then
    markers
    exit 0
fi
app=$1
[ -d "$app" ] || usage

list=$(mktemp)
trap 'rm -f "$list"' EXIT
markers > "$list"

found=0
checked=0
while IFS= read -r -d '' file; do
    case "$(file -b "$file")" in
        *Mach-O*) ;;
        *) continue ;;
    esac
    checked=$((checked + 1))
    # grep without -q reads to the end: with pipefail, an early exit would fail the pipe.
    if otool -l "$file" | grep '__llvm_prf' >/dev/null; then
        echo "check-binary: ${file#"$app"/} has coverage counters (__llvm_prf sections)"
        found=1
    fi
    # Through `strings`: grep -o with many patterns over a whole binary takes minutes.
    hits=$(strings -a "$file" | LC_ALL=C grep -oF -f "$list" | sort -u || true)
    if [ -n "$hits" ]; then
        for hit in $hits; do
            echo "check-binary: ${file#"$app"/} contains the DEBUG-only string $hit"
        done
        found=1
    fi
done < <(find "$app" -type f -print0)

[ "$checked" -gt 0 ] || { echo "check-binary: no Mach-O file in $app" >&2; exit 1; }
if [ "$found" -ne 0 ]; then
    exit 1
fi
echo "check-binary: clean ($checked Mach-O files in ${app##*/}: no coverage counters, none of $(wc -l < "$list" | tr -d ' ') DEBUG strings)"
