#!/bin/sh
# 卸载码路：停程序 → 恢复 /etc/hosts → 删 App 与命令行 → 清本地记录
# 会弹两次管理员密码：一次恢复 hosts，一次删程序。
set -e

say()  { printf '\033[36m==> %s\033[0m\n' "$1"; }
warn() { printf '\033[33m%s\033[0m\n' "$1"; }

say "1/4 停掉菜单栏程序与熄屏保网"
/usr/local/bin/malu keepnet off --force 2>/dev/null || true
/usr/bin/killall Malu 2>/dev/null || true
rm -f "$HOME/Library/LaunchAgents/com.mufude.malu.keepnet.plist"
rm -f "$HOME/Library/LaunchAgents/com.local.caffeinate-keepnet.plist"

say "2/4 恢复 /etc/hosts：删掉码路管理的那段，把被停用的旧记录放回来 —— 第 1 次密码"
if [ -x /usr/local/bin/malu ]; then
    /usr/local/bin/malu restore || warn "hosts 没恢复成功（可能取消了密码），继续删程序"
else
    warn "没找到 malu 命令，跳过 hosts 恢复。手动删法：编辑 /etc/hosts，删掉 # >>> malu managed >>> 到 # >>> end malu >>> 之间的内容"
fi

say "3/4 删除 App 与命令行 —— 第 2 次密码"
/usr/bin/osascript <<'APPLESCRIPT'
do shell script "/bin/rm -rf '/Applications/码路.app' '/Applications/Malu.app' /usr/local/bin/malu; /usr/bin/killall -9 mDNSResponder 2>/dev/null; true" with administrator privileges
APPLESCRIPT

say "4/4 清理本地记录（网络画像、自定义候选 IP）"
rm -rf "$HOME/.config/malu"

say "卸载完成"
echo "  · 菜单栏「码路」与 /usr/local/bin/malu 已删除"
echo "  · /etc/hosts 已回到没有码路的状态"
echo "  · hosts 备份仍保留：/etc/hosts.malu.bak.*（想彻底清可自行删）"
echo "  · 源码目录没动，想装回来随时 sh scripts/install.sh"
