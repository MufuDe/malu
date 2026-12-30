#!/bin/sh
# 在一台新 Mac 上一条命令装好码路：克隆/更新 → 编译安装 → 自检。
# 用法：sh bootstrap.sh
# 可覆盖：MALU_REPO（默认 SSH）、MALU_DIR（默认 ~/Doubao/tools/malu）、MALU_SKIP_INSTALL=1（只克隆不装）
set -e

REPO=${MALU_REPO:-git@github.com:MufuDe/malu.git}
DEST=${MALU_DIR:-$HOME/Doubao/tools/malu}

say() { printf '\033[1m==> %s\033[0m\n' "$1"; }
warn() { printf '\033[33m%s\033[0m\n' "$1"; }

# 1. GitHub 的 22 端口在手机热点、部分办公网是不通的。先定通道，再克隆，
#    否则 clone 会卡在"连不上"而不是给你一句人话。
say "检测 GitHub 通道"
if /usr/bin/nc -z -G 4 github.com 22 >/dev/null 2>&1; then
    say "22 端口通，直接走 SSH"
    GIT_SSH_COMMAND="ssh -o ConnectTimeout=15 -o StrictHostKeyChecking=accept-new"
else
    warn "22 端口不通（热点/办公网常见），改走 ssh.github.com:443"
    GIT_SSH_COMMAND="ssh -p 443 -o HostName=ssh.github.com -o ConnectTimeout=15 -o StrictHostKeyChecking=accept-new"
fi

# 2. 有没有 GitHub 凭据？没有就先说清楚，别让人对着报错猜。
# 注意：ssh -T git@github.com 认证成功时退出码也是 1（GitHub 不给 shell），只能看输出
if ! $GIT_SSH_COMMAND -T git@github.com 2>&1 | /usr/bin/grep -q "successfully authenticated"; then
    warn "这台机器还没有可用的 GitHub SSH key，克隆不了私有仓。二选一："
    warn "  A. 有 gh 的话：跑一次 gh auth login，再重跑本脚本"
    warn "  B. 没有的话：用它 iCloud 里的离线包（码路-malu-source-*.tar.gz），解压后 sh scripts/install.sh"
    exit 1
fi
say "凭据可用"

# 3. 克隆或更新
mkdir -p "$(dirname "$DEST")"
if [ -d "$DEST/.git" ]; then
    say "更新已有仓库 $DEST"
    git -C "$DEST" pull --ff-only
else
    say "克隆到 $DEST"
    git clone "$REPO" "$DEST"
fi

if [ "${MALU_SKIP_INSTALL:-0}" = "1" ]; then
    say "只克隆，不安装（MALU_SKIP_INSTALL=1）"
    exit 0
fi

# 4. 编译 + 安装（会弹一次管理员密码）
say "编译并安装"
sh "$DEST/scripts/install.sh"

# 5. 自检：网络类型、HTTPS、SSH
say "自检"
/usr/local/bin/malu net || true
echo
/usr/local/bin/malu check || true
echo
say "装好了。菜单栏会多一个地球图标，正常时右下角带对勾。"
