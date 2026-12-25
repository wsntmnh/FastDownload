#!/bin/bash
# 从官方源码编译 libtorrent 静态库（iOS arm64），供极速下载磁力引擎使用。
# 固定 tag v2.0.11 并校验 commit；Boost 只用头文件（brew 安装）。
set -euo pipefail
cd "$(dirname "$0")/.."

LT_TAG="v2.0.11"
LT_COMMIT="9d7443f467147d1784fb7516d2a882db1abb5a8b"
OUT="build/libtorrent"
if [ -f "$OUT/lib/libtorrent-rasterbar.a" ] && [ -f "$OUT/.commit" ] \
   && grep -qx "$LT_COMMIT" "$OUT/.commit"; then
  echo "✅ libtorrent 已缓存（$LT_TAG）"
  exit 0
fi

BOOST_PREFIX="$(brew --prefix boost)"
echo "boost: $BOOST_PREFIX"

SRC="build/libtorrent-src"
rm -rf "$SRC"
git clone --depth 1 --recurse-submodules --shallow-submodules --branch "$LT_TAG" https://github.com/arvidn/libtorrent.git "$SRC"
ACTUAL="$(git -C "$SRC" rev-parse HEAD)"
if [ "$ACTUAL" != "$LT_COMMIT" ]; then
  echo "❌ libtorrent commit 不符：$ACTUAL != $LT_COMMIT"
  exit 1
fi
echo "✅ libtorrent $LT_TAG @ $ACTUAL"
# 静态库 + hidden visibility 会让符号对链接器不可见，改 default
sed -i '' 's/CXX_VISIBILITY_PRESET "hidden"/CXX_VISIBILITY_PRESET "default"/' "$SRC/CMakeLists.txt"
grep VISIBILITY "$SRC/CMakeLists.txt"

SDK="$(xcrun --sdk iphoneos --show-sdk-path)"
cmake -S "$SRC" -B build/libtorrent-build -G Ninja \
  -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_SYSTEM_NAME=iOS \
  -DCMAKE_OSX_SYSROOT="$SDK" \
  -DCMAKE_OSX_ARCHITECTURES=arm64 \
  -DCMAKE_OSX_DEPLOYMENT_TARGET=17.0 \
  -DCMAKE_INSTALL_PREFIX="$PWD/$OUT" \
  -DCMAKE_PREFIX_PATH="$BOOST_PREFIX" \
  -DCMAKE_FIND_ROOT_PATH="$BOOST_PREFIX" \
  -DCMAKE_FIND_ROOT_PATH_MODE_PACKAGE=BOTH \
  -DBoost_INCLUDE_DIR="$BOOST_PREFIX/include" \
  -DBOOST_ROOT="$BOOST_PREFIX" \
  -DBUILD_SHARED_LIBS=OFF \
  -Dencryption=ON \
  -Ddht=ON \
  -Ddeprecated-functions=OFF \
  -Dbuild_tests=OFF \
  -Dbuild_examples=OFF \
  -Dbuild_tools=OFF \
  -Dpython-bindings=OFF \
  -DCMAKE_CXX_FLAGS="-Wno-deprecated-declarations -fvisibility=default"
cmake --build build/libtorrent-build -j "$(sysctl -n hw.ncpu)"
cmake --install build/libtorrent-build

# 桥接层编译时需要 boost 头文件，一并放进 include
mkdir -p "$OUT/include"
cp -R "$BOOST_PREFIX/include/boost" "$OUT/include/"
# CMake 生成的 archive 索引 ld 读不了，用 libtool 重建
libtool -static -o "$OUT/lib/libtorrent-rasterbar-merged.a" "$OUT/lib/libtorrent-rasterbar.a"
mv "$OUT/lib/libtorrent-rasterbar-merged.a" "$OUT/lib/libtorrent-rasterbar.a"
echo "$LT_COMMIT" > "$OUT/.commit"
ls -lh "$OUT/lib/libtorrent-rasterbar.a"
nm -g "$OUT/lib/libtorrent-rasterbar.a" 2>/dev/null | grep -c "session_params" || true
echo "✅ libtorrent 静态库就绪"
