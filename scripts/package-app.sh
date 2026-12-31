#!/bin/sh
# 组装 build/码路.app（写 Info.plist 版本 + ad-hoc 签名），只打包不安装。
# install.sh 与本目录的 release.sh 都调它，保证"装到本机的包"和"发出去的包"是同一份。
# 用法：sh scripts/package-app.sh [版本号]
set -e
cd "$(dirname "$0")/.."
ROOT=$(pwd)

VERSION=${1:-$(sed -n 's/.*let version = "\(.*\)".*/\1/p' Sources/malu/main.swift | head -1)}
[ -n "$VERSION" ] || { echo "拿不到版本号，传一个：sh scripts/package-app.sh 1.3.0" >&2; exit 1; }
# CFBundleVersion 用版本号里的数字拼，保证每次发版都递增
BUILD_NUMBER=$(echo "$VERSION" | tr -cd '0-9')
[ -n "$BUILD_NUMBER" ] || BUILD_NUMBER=1

BIN="$ROOT/.build/release"
APP="$ROOT/build/码路.app"

[ -x "$BIN/MaluApp" ] && [ -x "$BIN/malu" ] || { echo "先编译：swift build -c release" >&2; exit 1; }

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN/MaluApp" "$APP/Contents/MacOS/Malu"
cp "$BIN/malu" "$APP/Contents/Resources/malu"
cp "$ROOT/assets/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>码路</string>
    <key>CFBundleDisplayName</key><string>码路</string>
    <key>CFBundleExecutable</key><string>Malu</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundleIdentifier</key><string>com.mufude.malu</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>$VERSION</string>
    <key>CFBundleVersion</key><string>$BUILD_NUMBER</string>
    <key>LSMinimumSystemVersion</key><string>13.0</string>
    <key>LSUIElement</key><true/>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSHumanReadableCopyright</key><string>© 2026 MufuDe · 个人非商业使用 · 官方来源 github.com/MufuDe/malu</string>
    <key>MaluOfficialSource</key><string>https://github.com/MufuDe/malu</string>
    <key>MaluUpdateRepo</key><string>MufuDe/malu</string>
</dict>
</plist>
PLIST

codesign --force --deep --sign - "$APP" 2>&1 | sed 's/^/    /'

echo "$APP"
