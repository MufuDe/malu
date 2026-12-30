#!/bin/sh
# 在一台新 Mac 上一条命令装好码路：取代码 → 编译安装 → 自检。
# 用法：sh bootstrap.sh
# 可覆盖：MALU_DIR（默认 ~/Doubao/tools/malu）、MALU_SKIP_INSTALL=1（只取代码不装）
#
# 取代码三条路，按顺序自动降级（热点/办公网下 github.com 的 443 常被限速，很实用）：
#   1. https 克隆（公开仓库，不需要任何凭据，保留 .git 方便以后更新）
#   2. codeload 下载 tar.gz（换域名，绕开 github.com 的 443 限速）
#   3. SSH（22 不通就自动改走 ssh.github.com:443）
set -e

REPO_HTTPS=${MALU_REPO_HTTPS:-https://github.com/MufuDe/malu.git}
CODELOAD=${MALU_CODELOAD:-https://codeload.github.com/MufuDe/malu/tar.gz/refs/heads/main}
REPO_SSH=${MALU_REPO_SSH:-git@github.com:MufuDe/malu.git}

# 如果本脚本所在目录本身就是一个完整源码副本（比如刚用 codeload 解压出来的），
# 直接就地编译安装，不用再去取一次代码。
SELF=$(cd "$(dirname "$0")/.." && pwd)
if [ -f "$SELF/Package.swift" ]; then
    DEST=${MALU_DIR:-$SELF}
else
    DEST=${MALU_DIR:-$HOME/Doubao/tools/malu}
fi

say() { printf '\033[1m==> %s\033[0m\n' "$1"; }
warn() { printf '\033[33m%s\033[0m\n' "$1"; }
die() { printf '\033[31m%s\033[0m\n' "$1"; exit 1; }

mkdir -p "$(dirname "$DEST")"

if [ -f "$DEST/scripts/install.sh" ] && [ "$DEST" = "$SELF" ]; then
    say "就地安装：$DEST"
elif [ -d "$DEST/.git" ]; then
    say "更新已有仓库 $DEST"
    git -C "$DEST" -c http.lowSpeedLimit=1000 -c http.lowSpeedTime=25 pull --ff-only
else
    say "取代码（1/3 https 克隆）"
    if GIT_TERMINAL_PROMPT=0 git -c http.lowSpeedLimit=1000 -c http.lowSpeedTime=25 \
        clone --depth 1 "$REPO_HTTPS" "$DEST" 2>/dev/null; then
        say "克隆完成"
    else
        warn "https 克隆失败（多半是这条网对 github.com 443 限速），换 codeload 下载"
        rm -rf "$DEST"
        TMP=$(mktemp -d)
        say "取代码（2/3 codeload tar.gz）"
        if curl -fL --max-time 180 "$CODELOAD" | tar -xz -C "$TMP"; then
            SRC=$(ls -d "$TMP"/malu-* 2>/dev/null | head -1)
            [ -n "$SRC" ] || die "下载的包解压后没找到 malu-* 目录"
            mv "$SRC" "$DEST"
            rm -rf "$TMP"
            warn "这条路径没有 .git，之后更新再跑一次本脚本即可（会重新下载）"
        else
            rm -rf "$TMP"
            say "取代码（3/3 SSH，22 不通自动走 443）"
            if /usr/bin/nc -z -G 4 github.com 22 >/dev/null 2>&1; then
                GIT_SSH_COMMAND="ssh -o ConnectTimeout=15 -o StrictHostKeyChecking=accept-new" \
                    git clone --depth 1 "$REPO_SSH" "$DEST" \
                    || die "SSH 克隆也失败：要么这条网整体够不到 GitHub，要么这台机器没有 GitHub 的 SSH key（先 gh auth login）"
            else
                GIT_SSH_COMMAND="ssh -p 443 -o HostName=ssh.github.com -o ConnectTimeout=15 -o StrictHostKeyChecking=accept-new" \
                    git clone --depth 1 "$REPO_SSH" "$DEST" \
                    || die "SSH 443 也失败：换网络，或用 iCloud 里的离线包 码路-malu-source-1.1.0.tar.gz"
            fi
        fi
    fi
fi

[ -f "$DEST/scripts/install.sh" ] || die "$DEST 里没有 scripts/install.sh，取代码这步没成功"

if [ "${MALU_SKIP_INSTALL:-0}" = "1" ]; then
    say "只取代码，不安装（MALU_SKIP_INSTALL=1）"
    exit 0
fi

say "编译并安装（会弹一次管理员密码）"
sh "$DEST/scripts/install.sh"

say "装好了。菜单栏多一个图标：正常是对勾角标，有问题变三角。"
echo "  （install.sh 已经在结尾跑过 malu start，照着它的结论做就行）"
echo "  想复看结论：malu start    体检：malu check    卸载：sh $DEST/scripts/uninstall.sh"
