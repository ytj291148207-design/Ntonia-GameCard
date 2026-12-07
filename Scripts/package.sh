#!/bin/bash
set -euo pipefail
APP=.build/Build/Products/Release-iphoneos/NtoniaFiles.app
[ -x "$APP/NtoniaFiles" ]
mkdir -p dist/Payload
cp -R "$APP" dist/Payload/
/usr/libexec/PlistBuddy -c 'Print :MinimumOSVersion' "$APP/Info.plist"
/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$APP/Info.plist"
lipo -info "$APP/NtoniaFiles"
(
  cd dist
  COPYFILE_DISABLE=1 /usr/bin/zip -qry NtoniaFiles_1.0.0_iOS15plus_unsigned.ipa Payload
  rm -rf Payload
  shasum -a 256 NtoniaFiles_1.0.0_iOS15plus_unsigned.ipa > SHA256.txt
)
{
  echo 'Ntonia Files 1.0.0 (1)'
  echo 'Unsigned IPA: requires your own signing certificate and provisioning profile.'
  echo 'Deployment target: iOS 15.0; universal iPhone/iPad UI; arm64.'
  echo 'Newer OS compatibility requires testing; deployment target alone is not proof.'
  xcodebuild -version
  echo "SDK: $(xcrun --sdk iphoneos --show-sdk-version)"
  echo "Commit: $(git rev-parse HEAD 2>/dev/null || echo local)"
  /usr/libexec/PlistBuddy -c 'Print :MinimumOSVersion' "$APP/Info.plist"
  otool -L "$APP/NtoniaFiles"
} > dist/BuildInfo.txt
unzip -t dist/NtoniaFiles_1.0.0_iOS15plus_unsigned.ipa
