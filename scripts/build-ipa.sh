#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build
xcodebuild -workspace FastDownload.xcworkspace -scheme FastDownload -configuration Release -sdk iphoneos -derivedDataPath build/dd CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="" build 2>&1 | grep -E "error:|BUILD" | head -50; test ${PIPESTATUS[0]} -eq 0
APP_PATH="build/dd/Build/Products/Release-iphoneos/FastDownload.app"
mkdir -p build/Payload
rm -rf build/Payload/FastDownload.app
cp -R "$APP_PATH" build/Payload/
cd build && zip -qr FastDownload-unsigned.ipa Payload && cd ..
echo "IPA: build/FastDownload-unsigned.ipa"
