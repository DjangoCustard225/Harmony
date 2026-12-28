#!/usr/bin/env bash
# Tests Harmony, then archives, signs and uploads it to TestFlight. CircleCI, GitHub Actions and Codemagic can all run this.
# Needs KEY_ID, ISSUER_ID and APP_STORE_CONNECT_PRIVATE_KEY from an App Store Connect API key.
set -euo pipefail
cd "$(dirname "$0")/.."
TEAM_ID=V8A4AS5K3W

for name in KEY_ID ISSUER_ID APP_STORE_CONNECT_PRIVATE_KEY; do
  if [ -z "${!name:-}" ]; then
    echo "error: $name isn't set. Add ASC_KEY_ID, ASC_ISSUER_ID and ASC_PRIVATE_KEY where this build runs."
    exit 1
  fi
done

sw_vers
xcodebuild -version
swift --version

swift test --package-path Core
swift format lint --strict --recursive Harmony HarmonyWidgets Core/Sources Core/Tests Scripts Package.swift Core/Package.swift

# Minutes since the start of 2026, so every upload is higher than the last wherever it was built.
BUILD=$((($(date +%s) - 1767225600) / 60))
for plist in Harmony/Info.plist HarmonyWidgets/Info.plist; do
  /usr/libexec/PlistBuddy -c "Set :CFBundleVersion $BUILD" "$plist"
done
echo "Uploading $(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Harmony/Info.plist) (build $BUILD)"
swift Scripts/GenerateXcodeProject.swift

# Xcode creates and manages the distribution certificate and App Store profile
# through the App Store Connect API key, then uploads the build itself.
KEY_DIR="$(mktemp -d)"
KEY_FILE="$KEY_DIR/AuthKey_${KEY_ID}.p8"
trap 'rm -rf "$KEY_DIR"' EXIT
bash Scripts/WriteAppStoreKey.sh "$KEY_FILE"
AUTH=(
  -allowProvisioningUpdates
  -authenticationKeyPath "$KEY_FILE"
  -authenticationKeyID "$KEY_ID"
  -authenticationKeyIssuerID "$ISSUER_ID"
)
mkdir -p build/logs
cat > build/ExportOptions.plist <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>method</key><string>app-store-connect</string>
<key>destination</key><string>upload</string>
<key>teamID</key><string>$TEAM_ID</string>
<key>signingStyle</key><string>automatic</string>
<key>uploadSymbols</key><true/>
<key>manageAppVersionAndBuildNumber</key><false/>
</dict></plist>
PLIST
archive() {
  xcodebuild archive -project Harmony.xcodeproj -scheme Harmony -configuration Release \
    -destination 'generic/platform=iOS' -archivePath build/Harmony.xcarchive \
    DEVELOPMENT_TEAM="$TEAM_ID" "$@"
}
if ! archive "${AUTH[@]}" 2>&1 | tee build/logs/archive.log; then
  # A team with no registered devices cannot create a development profile for the archive.
  # Build it unsigned instead; the export step signs it for the App Store.
  echo "warning: Signed archive failed; retrying unsigned and signing during export."
  rm -rf build/Harmony.xcarchive
  archive CODE_SIGNING_ALLOWED=NO 2>&1 | tee build/logs/archive-unsigned.log
  # An unsigned build carries no entitlements and the export keeps only those it finds,
  # so sign it ad hoc with them first, the widgets before the app that holds them.
  codesign --force --sign - --entitlements HarmonyWidgets/HarmonyWidgets.entitlements \
    build/Harmony.xcarchive/Products/Applications/Harmony.app/PlugIns/HarmonyWidgets.appex
  codesign --force --sign - --entitlements Harmony.entitlements \
    build/Harmony.xcarchive/Products/Applications/Harmony.app
fi
# Export a copy first: an upload without its entitlements would look fine but not work.
sed 's|<string>upload</string>|<string>export</string>|' build/ExportOptions.plist > build/CheckOptions.plist
xcodebuild -exportArchive -archivePath build/Harmony.xcarchive \
  -exportPath build/check -exportOptionsPlist build/CheckOptions.plist "${AUTH[@]}" \
  2>&1 | tee build/logs/check.log
unzip -q build/check/*.ipa -d build/check/unpacked
codesign -d --entitlements - --xml build/check/unpacked/Payload/Harmony.app > build/logs/entitlements.plist
grep -q "com.apple.developer.carplay-audio" build/logs/entitlements.plist || {
  echo "error: The signed app is missing the CarPlay entitlement."
  exit 1
}
grep -q "com.apple.developer.siri" build/logs/entitlements.plist || {
  echo "error: The signed app is missing the Siri entitlement, without which it stops when it asks to use Siri. Turn on Siri for app.harmony.music in the Apple Developer portal."
  exit 1
}
codesign -d --entitlements - --xml build/check/unpacked/Payload/Harmony.app/PlugIns/HarmonyWidgets.appex \
  > build/logs/widget-entitlements.plist
for file in entitlements widget-entitlements; do
  grep -q "group.app.harmony.music" "build/logs/$file.plist" || {
    echo "error: The App Group is missing from $file, so the widgets would stay empty. Add group.app.harmony.music to both App IDs in the Apple Developer portal."
    exit 1
  }
done
xcodebuild -exportArchive -archivePath build/Harmony.xcarchive \
  -exportPath build/export -exportOptionsPlist build/ExportOptions.plist "${AUTH[@]}" \
  2>&1 | tee build/logs/export.log
