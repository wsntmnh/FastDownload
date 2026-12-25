#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
echo "=== libtorrent archive check ==="
file build/libtorrent/lib/libtorrent-rasterbar.a || true
printf '#include <libtorrent/session_params.hpp>\nint main(){ libtorrent::session_params p; return 0; }\n' > /tmp/m.cpp
xcrun clang++ -std=c++17 -target arm64-apple-ios17.0 -isysroot "$(xcrun --sdk iphoneos --show-sdk-path)" -Ibuild/libtorrent/include /tmp/m.cpp build/libtorrent/lib/libtorrent-rasterbar.a -o /tmp/m 2>&1 | head -20 || true
ls -lh /tmp/m || true
echo "=== Build unit tests (compile check) ==="
mkdir -p build
if ! xcodebuild build-for-testing -project FastDownload.xcodeproj \
  -scheme FastDownload \
  -configuration Debug \
  -sdk iphoneos \
  -derivedDataPath build/dd-test \
  CODE_SIGNING_ALLOWED=NO ENABLE_DEBUG_DYLIB=NO \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGN_IDENTITY="" \
  > build/test-build.log 2>&1; then
  echo "❌ 测试编译失败，错误如下："
  grep -B3 -A8 -E "error:" build/test-build.log | head -150
  exit 1
fi
tail -5 build/test-build.log
echo "=== Build (unsigned app bundle, Release) ==="
xcodebuild -project FastDownload.xcodeproj \
  -scheme FastDownload \
  -configuration Release \
  -sdk iphoneos \
  -derivedDataPath build/dd \
  CODE_SIGNING_ALLOWED=NO ENABLE_DEBUG_DYLIB=NO \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGN_IDENTITY="" \
  build
APP_PATH="build/dd/Build/Products/Release-iphoneos/FastDownload.app"
if [ ! -d "$APP_PATH" ]; then
  echo "❌ 找不到 $APP_PATH"
  exit 1
fi
mkdir -p build/Payload
rm -rf build/Payload/FastDownload.app
cp -R "$APP_PATH" build/Payload/
PLIST=build/Payload/FastDownload.app/Info.plist
/usr/bin/plutil -remove UIFileSharingEnabled "$PLIST" 2>/dev/null || true
/usr/bin/plutil -insert UIFileSharingEnabled -bool true "$PLIST"
/usr/bin/plutil -remove LSSupportsOpeningDocumentsInPlace "$PLIST" 2>/dev/null || true
/usr/bin/plutil -insert LSSupportsOpeningDocumentsInPlace -bool true "$PLIST"
/usr/bin/plutil -remove CFBundleLocalizations "$PLIST" 2>/dev/null || true
/usr/bin/plutil -insert CFBundleLocalizations -xml '<array><string>zh-Hans</string><string>en</string></array>' "$PLIST"
cd build
rm -f FastDownload-unsigned.ipa
zip -qr FastDownload-unsigned.ipa Payload
ls -lh FastDownload-unsigned.ipa
echo "✅ build/FastDownload-unsigned.ipa"
