#!/bin/sh
# 打一个可发布的更新包：dist/Malu-<版本>-macos.zip（根下是「码路.app」和「malu」）+ sha256
# 用法：sh scripts/release.sh [版本号]
#
# 包结构跟应用内更新器（Sources/MaluApp/Updater.swift）的假设一一对应：
#   zip 根目录 → 码路.app（递归找第一个 .app）+ malu（CLI，解压后拷到 /usr/local/bin）
set -e
cd "$(dirname "$0")/.."
ROOT=$(pwd)

VERSION=${1:-$(sed -n 's/.*let version = "\(.*\)".*/\1/p' Sources/malu/main.swift | head -1)}
[ -n "$VERSION" ] || { echo "拿不到版本号" >&2; exit 1; }
TAG="v$VERSION"

echo "==> 编译 $VERSION"
swift build -c release
sh scripts/package-app.sh "$VERSION" >/dev/null

DIST="$ROOT/dist"
mkdir -p "$DIST"
WORK=$(mktemp -d)
STAGE="$WORK/Malu"
mkdir -p "$STAGE"
ditto "$ROOT/build/码路.app" "$STAGE/码路.app"
cp "$ROOT/.build/release/malu" "$STAGE/malu"

OUT="$DIST/Malu-$VERSION-macos.zip"
rm -f "$OUT" "$OUT.sha256"
( cd "$STAGE" && zip -qry "$OUT" . )
SUM=$(shasum -a 256 "$OUT" | awk '{print $1}')
printf '%s  %s\n' "$SUM" "Malu-$VERSION-macos.zip" > "$OUT.sha256"
rm -rf "$WORK"

echo
echo "==> 产物"
ls -lh "$OUT" "$OUT.sha256" | awk '{print "    " $5 "  " $9}'
echo "    sha256 $SUM"
echo
echo "==> 发布（二选一）"
echo "A) 装了 gh 的机器，一行发完："
echo "   gh release create $TAG '$OUT' '$OUT.sha256' -R MufuDe/malu -t '码路 $VERSION' -n '见 README 的更新记录'"
echo "B) 没有 gh，网页上传："
echo "   https://github.com/MufuDe/malu/releases/new?tag=$TAG"
echo "   （上传上面两个文件，标题随意，发布后应用内「检查更新」即可看到）"
echo
echo "提醒：没有 Release 时，应用内检查更新会提示「还没有发布过版本」，这是预期行为。"
