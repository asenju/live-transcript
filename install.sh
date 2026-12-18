#!/bin/bash
# Build and sign for this Mac. Never quit a running recorder or change saved meetings.
set -euo pipefail
umask 077
cd "$(dirname "$0")"
fail() { printf '%s\n' "$1" >&2; exit 1; }
[[ $# == 0 || ( $# == 1 && "$1" == "--no-open" ) ]] || fail 'Usage: ./install.sh [--no-open]'
[[ "$(uname -s)" == Darwin && "$(sw_vers -productVersion | cut -d. -f1)" -ge 14 ]] || fail 'Requires macOS 14 or later.'
xcrun --find swift >/dev/null 2>&1 || fail 'Install current Xcode or Apple Command Line Tools first.'
dir="$HOME/Applications"
app="$dir/Live Transcript.app"
[[ -n "$HOME" && "$HOME" != / && ! -L "$dir" ]] || fail 'Choose a regular home Applications folder.'
mkdir -p "$dir"
check_destination() {
    [[ ! -L "$app" ]] || fail 'Move the link at the installation path first.'
    if [[ -e "$app" ]]; then
        [[ "$(plutil -extract CFBundleIdentifier raw -o - "$app/Contents/Info.plist" 2>/dev/null)" == org.livetranscript.mac ]] ||
            fail 'A different application already uses this name. Nothing was replaced.'
        codesign --verify --strict "$app" || fail 'Move the damaged copy aside before installing.'
        processes="$(ps -axo comm=)" || fail 'Cannot check whether Live Transcript is running.'
        if grep -Fxq "$app/Contents/MacOS/LiveTranscriptMac" <<<"$processes"; then
            fail 'Finish any recording and quit Live Transcript before updating.'
        fi
    fi
}
check_destination
stage="$(mktemp -d "$dir/.live-transcript.XXXXXXXX")"
cleanup() {
    if [[ -d "$stage/previous" ]]; then
        if [[ ! -e "$app" && ! -L "$app" ]]; then
            mv "$stage/previous" "$app" || return
        else
            echo "Previous copy preserved in $stage/previous" >&2
            return
        fi
    fi
    rm -rf "$stage"
}
trap cleanup EXIT
./script/build.sh "$stage"
check_destination
if [[ -e "$app" ]]; then mv "$app" "$stage/previous"; fi
mv "$stage/Live Transcript.app" "$app"
if ! codesign --verify --deep --strict "$app" || { [[ $# == 0 ]] && ! open "$app"; }; then
    mv "$app" "$stage/failed"
    fail 'Verification or launch failed. Reverting the installation.'
fi
if [[ -d "$stage/previous" ]]; then mv "$stage/previous" "$stage/replaced"; fi
printf 'Installed %s\n' "$app"
