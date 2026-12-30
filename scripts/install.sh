#!/bin/sh
# 编译 → 打包 → 安装到本机（App 进 /Applications，CLI 进 /usr/local/bin）
# 安装需要管理员权限，会弹一次系统密码框。
set -e
cd "$(dirname "$0")/.."
ROOT=$(pwd)

echo "==> swift build -c release"
swift build -c release

BIN="$ROOT/.build/release"
APP="$ROOT/build/码路.app"

echo "==> 组装 $APP"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN/MaluApp" "$APP/Contents/MacOS/Malu"
cp "$BIN/malu" "$APP/Contents/Resources/malu"
cp "$ROOT/assets/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"

cat > "$APP/Contents/Info.plist" <<'PLIST'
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
    <key>CFBundleShortVersionString</key><string>1.2.1</string>
    <key>CFBundleVersion</key><string>3</string>
    <key>LSMinimumSystemVersion</key><string>13.0</string>
    <key>LSUIElement</key><true/>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSHumanReadableCopyright</key><string>© 2026 MufuDe · 个人非商业使用 · 官方来源 github.com/MufuDe/malu</string>
    <key>MaluOfficialSource</key><string>https://github.com/MufuDe/malu</string>
</dict>
</plist>
PLIST

echo "==> codesign (ad-hoc)"
codesign --force --deep --sign - "$APP" 2>&1 | sed 's/^/    /'

echo "==> 安装到 /Applications 与 /usr/local/bin（需要管理员密码）"
/usr/bin/osascript <<APPLESCRIPT
do shell script "/usr/bin/killall Malu 2>/dev/null; /bin/rm -rf '/Applications/Malu.app' '/Applications/码路.app' && /bin/cp -R '$APP' /Applications/ && /bin/mkdir -p /usr/local/bin && /bin/cp '$BIN/malu' /usr/local/bin/malu && /bin/chmod 755 /usr/local/bin/malu && /usr/bin/open '/Applications/码路.app'" with administrator privileges
APPLESCRIPT

echo "==> 校验"
/usr/bin/codesign --verify --verbose=1 /Applications/码路.app 2>&1 | sed 's/^/    /'
/usr/local/bin/malu version

echo "安装完成。"
echo "  菜单栏：/Applications/码路.app"
echo "  命令行：/usr/local/bin/malu   （malu start / check / fix）"
echo
echo "==> 第一次用，先跑这个（约 10 秒，看清你这条网该怎么处理）"
/usr/local/bin/malu start || true
echo
echo "卸载：sh scripts/uninstall.sh"
