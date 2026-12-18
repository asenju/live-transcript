#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

usage() {
    cat <<'HELP'
./script/release.sh --check    Check tools, local signing identity and profile name offline.
./script/release.sh --release  Sign, submit to Apple and verify the final ZIP.

Set the full certificate name and an existing notarytool Keychain profile name.
  export DEVELOPER_ID_APPLICATION='Developer ID Application: Your Name (TEAMID1234)'
  export NOTARY_PROFILE='live-transcript'

Only --release uses the profile credentials. It builds for this Mac's architecture
and writes a verified ZIP to dist/release/. It never installs or launches the app.
HELP
}

fail() {
    printf '%s\n' "$1" >&2
    exit 1
}

[[ $# == 1 ]] || { usage >&2; exit 2; }
case "$1" in
    --help|-h) usage; exit 0 ;;
    --check|--release) ;;
    *) usage >&2; exit 2 ;;
esac

[[ ${DEVELOPER_ID_APPLICATION:-} == 'Developer ID Application: '?* ]] ||
    fail 'Set DEVELOPER_ID_APPLICATION to the full Developer ID Application certificate name.'
[[ ${NOTARY_PROFILE:-} == *[![:space:]]* ]] || fail 'Set NOTARY_PROFILE to a notarytool Keychain profile name.'
for tool in swift codesign security xcrun plutil ditto spctl; do
    command -v "$tool" >/dev/null || fail "Missing $tool"
done
xcrun --find notarytool >/dev/null
xcrun --find stapler >/dev/null

# Sign by fingerprint so a partial name or duplicate certificate cannot select a different identity.
fingerprint="$(security find-identity -v -p codesigning |
    awk -F '"' '$2 == ENVIRON["DEVELOPER_ID_APPLICATION"] {split($1,a," "); print a[2]}')"
[[ "$fingerprint" =~ ^[[:xdigit:]]{40}$ ]] ||
    fail 'Expected one valid local signing identity matching DEVELOPER_ID_APPLICATION.'
if [[ "$1" == "--check" ]]; then
    echo 'Tools and signing identity found. Profile credentials remain untested.'
    exit 0
fi

mkdir -p dist/release
stage="$(mktemp -d "$PWD/dist/.release.XXXXXXXX")"
trap 'rm -rf "$stage"' EXIT
./script/build.sh "$stage"
app="$stage/Live Transcript.app"
version="$(plutil -extract CFBundleShortVersionString raw -o - "$app/Contents/Info.plist")"
zip="$PWD/dist/release/Live-Transcript-$version-$(uname -m).zip"
[[ ! -e "$zip" ]] || fail "Move the previous ZIP before releasing again. Found $zip"

codesign --force --options runtime --entitlements "$stage/Calendar.entitlements" --timestamp --sign "$fingerprint" "$app"
codesign --verify --strict --verbose=2 "$app"
signature="$(codesign -dvvv "$app" 2>&1)"
grep -Fxq "Authority=$DEVELOPER_ID_APPLICATION" <<< "$signature" || fail 'Unexpected signing authority.'
grep -Eq '^CodeDirectory .*flags=.*runtime' <<< "$signature" || fail 'Hardened runtime is missing.'
grep -Eq '^Timestamp=.+' <<< "$signature" || fail 'Secure timestamp is missing.'

ditto -c -k --sequesterRsrc --keepParent "$app" "$stage/submission.zip"
xcrun notarytool submit "$stage/submission.zip" --keychain-profile "$NOTARY_PROFILE" \
    --wait --output-format json | tee "$stage/result.json"
status="$(plutil -extract status raw -expect string -o - "$stage/result.json")"
[[ "$status" == Accepted ]] || fail "Apple returned $status. No release ZIP was created."

# Check the actual download after recompressing the stapled bundle.
xcrun stapler staple "$app"
ditto -c -k --sequesterRsrc --keepParent "$app" "$stage/final.zip"
ditto -x -k "$stage/final.zip" "$stage/unpacked"
download="$stage/unpacked/Live Transcript.app"
codesign --verify --strict --verbose=2 "$download"
xcrun stapler validate "$download"
spctl --assess --type execute --verbose=2 "$download"
mv "$stage/final.zip" "$zip"
printf 'Verified %s\n' "$zip"
