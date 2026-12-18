#!/bin/bash
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."
root="$(pwd -P)"
out="$(cd "$1" && pwd -P)"
app="$out/Live Transcript.app"
if [[ -e "$app" || -L "$app" ]]; then echo "Use an empty build directory." >&2; exit 1; fi
# Use a matching compiler and SDK when both Xcode and standalone tools are installed.
xcode=/Applications/Xcode.app/Contents/Developer
if [[ -x "$xcode/Toolchains/XcodeDefault.xctoolchain/usr/bin/swift" ]]; then
  export PATH="$xcode/Toolchains/XcodeDefault.xctoolchain/usr/bin:$PATH"
  export SDKROOT="$xcode/Platforms/MacOSX.platform/Developer/SDKs/MacOSX.sdk"
  if [[ -d /Library/Developer/CommandLineTools/usr ]]; then
    export DEVELOPER_DIR=/Library/Developer/CommandLineTools
  fi
else
  export SDKROOT="$(xcrun --sdk macosx --show-sdk-path)"
fi
args=(--build-system native --sdk "$SDKROOT" -c release --scratch-path "$out/swiftpm" -j 2
  -Xswiftc -debug-prefix-map -Xswiftc "$root=/project"
  -Xswiftc -file-prefix-map -Xswiftc "$root=/project"
  -Xswiftc -debug-prefix-map -Xswiftc "$out=/build"
  -Xswiftc -file-prefix-map -Xswiftc "$out=/build")
swift build "${args[@]}"
binary="$(swift build "${args[@]}" --show-bin-path)/LiveTranscriptMac"
exe="$app/Contents/MacOS/LiveTranscriptMac"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp -X "$binary" "$exe"
cp -X Resources/AppIcon.icns "$app/Contents/Resources/AppIcon.icns"
/usr/bin/strip -S -x "$exe"
cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>LiveTranscriptMac</string>
<key>CFBundleIdentifier</key><string>org.livetranscript.mac</string>
<key>CFBundleName</key><string>Live Transcript</string>
<key>CFBundleDisplayName</key><string>Live Transcript</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>0.1.0</string>
<key>CFBundleVersion</key><string>$(date -u +%Y%m%d%H%M)</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>LSMultipleInstancesProhibited</key><true/>
<key>NSPrincipalClass</key><string>NSApplication</string>
<key>NSHighResolutionCapable</key><true/>
<key>NSMicrophoneUsageDescription</key><string>Live Transcript uses your microphone to transcribe speech on this Mac.</string>
<key>NSSpeechRecognitionUsageDescription</key><string>Live Transcript uses on-device Apple Speech to display your conversation.</string>
<key>NSCalendarsFullAccessUsageDescription</key><string>Live Transcript reads upcoming meetings to organize transcripts by meeting. It does not change calendar events.</string>
</dict></plist>
PLIST
/usr/bin/plutil -lint "$app/Contents/Info.plist"
# Hardened Runtime needs Calendar access declared before EventKit can ask the user.
cat > "$out/Calendar.entitlements" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>com.apple.security.personal-information.calendars</key><true/>
</dict></plist>
PLIST
/usr/bin/codesign --force --options runtime --entitlements "$out/Calendar.entitlements" --sign - --timestamp=none "$app"
/usr/bin/codesign --verify --deep --strict "$app"
if LC_ALL=C grep -aEiq '/[Uu]sers/|/private/(tmp/|var/folders/)|-----BEGIN .+PRIVATE KEY-----|sk-(proj-)?[a-zA-Z0-9_-]{20,}' "$exe"; then
  echo "Unexpected local path or credential in binary." >&2
  exit 1
fi
