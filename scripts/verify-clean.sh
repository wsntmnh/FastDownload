#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
echo "=== 1. 禁用写法检查 ==="
if grep -rn --include='*.swift' -E 'TODO|FIXME|try!|as!|fatalError' FastDownload; then
  echo "❌ 源码里有禁用写法"; exit 1
fi
echo "✅ 干净"
echo "=== 2. 关键文件检查 ==="
for p in FastDownload/FastDownloadApp.swift FastDownload/ContentView.swift FastDownload/DownloadEngine.swift FastDownload/Models.swift FastDownload/LaunchScreen.storyboard FastDownload/Assets.xcassets/AppIcon.appiconset/AppIcon-1024.png; do
  [ -e "$p" ] || { echo "❌ 缺少文件：$p"; exit 1; }
done
echo "✅ 关键文件都在"
echo "=== 3. 版本一致性检查 ==="
PBX_VERSION=$(grep -m1 'MARKETING_VERSION = ' FastDownload.xcodeproj/project.pbxproj | sed 's/.*MARKETING_VERSION = //; s/;.*//')
PBX_BUILD=$(grep -m1 'CURRENT_PROJECT_VERSION = ' FastDownload.xcodeproj/project.pbxproj | sed 's/.*CURRENT_PROJECT_VERSION = //; s/;.*//')
grep -q "版本：$PBX_VERSION build $PBX_BUILD" 说明.txt || { echo "❌ 说明.txt 版本不一致"; exit 1; }
echo "✅ 版本一致 $PBX_VERSION build $PBX_BUILD"
