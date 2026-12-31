# 码路 malu

治好 `github.com` 时快时慢的小工具。macOS 菜单栏 App + 同名命令行。

它做的事，是把「GitHub 又连不上了」从"手改 `/etc/hosts`、凭感觉换 IP"，变成**先看清是哪一层出问题，再决定动不动手**。

## 先看清结论，再动手

```sh
malu check     # 体检：解析 / hosts 是否被系统重读 / 实测速度 / Edge DoH / 22 端口
malu speed     # 串行测 10 个候选 IP，只测不写
malu ssh       # 只测 22 端口
```

`check` 的结论行直接给方向：

| 结论 | 该干什么 |
|---|---|
| HTTPS 可用（xx KB/s） | 不用动，或 `malu fix` 换更快的节点 |
| HTTPS 不可用，SSH 通 | **走 SSH**：`malu git --fix` 把 remote 换成 `git@github.com:`，别折腾 hosts |
| HTTPS 只剩几 KB/s，SSH 通 | 同上，SSH 更稳 |
| HTTPS 和 SSH 都不通 | 网络整体阻断，换网络比改 hosts 有效 |

## 为什么长这样：一次真实实测

同一时段、同一台 Mac、手机热点：

| 项目 | 结果 |
|---|---|
| 外网基线 | baidu `200` / 0.11s，ping 阿里 DNS 9~15ms |
| `ssh -T git@github.com` | **秒通**，`Hi MufuDe!` |
| `api.github.com` | `200` / 0.24s |
| `curl https://github.com` | 4 个 IP「HTTP 200 但响应体 0 字节」，4 个直接超时，唯一能用的 `140.82.121.4` 只有 **7 KB/s** |

**问题不在"IP 选错"，而在这条网络对 `github.com` 的 443 做了掐断，22 端口完全正常。**

一个直接后果：这种时段浏览器打不开 GitHub 网页，但 `git push` 走 SSH 照样能推。所以工具把"SSH 通不通"当成和"哪个 IP 快"同等重要的一等信息——HTTPS 全废时它不会给你写一条半死的 IP，而是直接建议并帮你切到 SSH。

## 安装

```sh
# 一台全新的 Mac：一条命令，不需要任何凭据
# （https 被限速时它自己会换 codeload 下载、再不行走 SSH 443）
curl -fL https://codeload.github.com/MufuDe/malu/tar.gz/refs/heads/main | tar -xz -C /tmp \
  && sh /tmp/malu-main/scripts/bootstrap.sh

# 想要 .git（以后能 git pull 更新）
git clone https://github.com/MufuDe/malu.git ~/Doubao/tools/malu \
  && sh ~/Doubao/tools/malu/scripts/bootstrap.sh

# 代码已经在本机
sh scripts/install.sh
```

装完菜单栏多一个图标（「码路」），命令行 `malu` 在 PATH 里。

**要给另一台电脑装、或让另一个会话接手**：看 [`docs/接手指引.md`](docs/接手指引.md)——那里有可以直接粘过去的一段话和一条命令。

## 递给别人用之前，这四件事得说清楚

这个项目能给人用，但**只适合会开终端的人**，别当"双击安装的成品软件"推荐出去：

1. **只能自己从官方仓库拿**。许可禁止再分发，所以别把 `.app` 打包发出去；给他这一条命令就行：
   ```sh
   curl -fL https://codeload.github.com/MufuDe/malu/tar.gz/refs/heads/main | tar -xz -C /tmp && sh /tmp/malu-main/scripts/bootstrap.sh
   ```
2. **要先有编译工具**：`xcode-select -p` 有输出才装得下，没有就先 `xcode-select --install`（几百 MB）。
3. **必须输一次管理员密码**：它要写 `/etc/hosts`。不给密码就装不上 —— 这是刻意的，程序不常驻 root。
4. **只有 macOS 13+，只接管 `github.com`**。Windows 用不了；raw / CDN 那些域名本来就不是 hosts 能救的。

还有两点要知道：

- **不提供预编译包**，是故意的：本项目用 ad-hoc 签名（没有 Apple 开发者证书），打包出去会被 Gatekeeper 拒（`spctl` 直接 `rejected`），反而制造"打不开"的假故障。自己编译的产物在本地不带隔离属性，双击就能开。
- **卸载**：`sh scripts/uninstall.sh`（弹两次密码：一次恢复 hosts，一次删程序）。只想恢复 hosts、保留程序：`malu restore`。

装完让他直接跑 **`malu start`**：它会认出这条网属于哪一类、443 通不通、下一步该敲什么，不用读文档。

## 用法

```sh
malu fix                    # 测速 → 写最快的 IP → 重启解析 → 回读验证（弹一次密码）
malu apply --ip 1.2.3.4     # 指定 IP
malu git --scan             # 列出还在走 https://github.com 的 remote
malu git --fix              # 换成 git@github.com:（打印改动前后 URL，可手工改回）
malu ssh                    # 同时测 github.com:22 与 ssh.github.com:443
malu ssh --over443          # 让 git 走 ssh.github.com:443（节点没开 22 时用）
malu ssh --restore          # 撤销上面这条配置
malu show                   # 看 malu 管理的 hosts 段 + 当前解析
malu restore                # 删掉 malu 段，恢复被停用的旧记录
sudo malu watch --interval 300   # 前台守护，劣化自动换（需 root 才能写 hosts）
```

菜单栏三个按钮：**一键修复**（测速 + 换 IP）、**仅体检**、**切换 remote 到 SSH**。

**检查更新**（1.3.0 起）：面板底部「检查更新…」，启动后也会一天静默查一次。
查到新版会问你要不要「下载并安装」——下载 Malu-<版本>-macos.zip、提权替换
`/Applications/码路.app` 并同步 `/usr/local/bin/malu`，装完主动重启一次。

自定义候选 IP：`~/.config/malu/candidates.txt`，一行一个，`#` 开头是注释。

### 熄屏不断网

屏幕照常熄，系统别睡，网就一直连着。默认是**关**——不点就什么都不做。

```sh
malu keepnet                 # 看状态
malu keepnet on              # 本次：熄屏不断网，屏幕再次亮起后自动撤销（兜底 12h）
malu keepnet on --for 8h     # 指定兜底时长
malu keepnet always          # 常驻：登录后一直生效（用户级 LaunchAgent）
malu keepnet off             # 立刻全收
malu keepnet on --clamshell  # 叠加：连合盖也不睡（要一次密码，退出时还原）
```

菜单栏弹窗里有一个对应的开关「熄屏不断网（本次）」。

几点说清楚：

- **它不改睡眠策略**，只握一个 `caffeinate -i` 的「别空闲睡眠」assertion；进程没了 assert 就没了，不会留下任何系统状态。唯一例外是 `--clamshell`（`pmset -a disablesleep 1`，要密码，关的时候一定还原）。
- **合盖仍会睡**：Apple Silicon 的合盖睡眠由硬件触发，assertion 拦不住，只有 `disablesleep` 能压住，所以它单独做成要密码的可选项。
- **电池掉得快**：不休眠就是不休眠，不带装没事。
- 命令行没有常驻进程盯屏幕，所以 `keepnet on` 是「开到我关、或到期为止」；要精确的「这一次熄屏」，用菜单栏那个开关——它在你屏幕亮起来的那一刻自动收。
- 机制取舍和验收清单见 [`docs/熄屏保网.md`](docs/熄屏保网.md)。

## 四件必须做对的事（都是踩过一次才写进代码的）

1. **绝不给人 `github.com` 写 `::1`。**
   加一条 IPv6 屏蔽会让 mDNSResponder 忽略整条 hosts 记录、退回公网 DNS，表现是"改了完全没反应"。`raw.githubusercontent.com` 相反，那条 `::1` 必须留着——所以本工具只碰 `github.com`，不碰 raw 系列（raw 是被 TLS/SNI 层断的，`curl` 退出码 35，hosts 无解）。

2. **改完 hosts 必须 `killall -9 mDNSResponder`。**
   `killall -HUP` 在两台 Mac 上都验证过**不生效**。工具每次写完都 `-9`，并且**回读 `dscacheutil` 确认解析真的变了**——只写不验，等于没写。

3. **必须停用历史遗留的重复行。**
   `/etc/hosts` 里若已有一条 `1.2.3.4 github.com`，再追加新的没用：系统认第一条。工具把旧行改成 `# [malu 已停用] ...`（内容保留，`malu restore` 会还原），而不是傻乎乎地追加。

4. **测速必须串行、必须看 `size_download`。**
   并发测出来的排名是假的（热点带宽被摊薄）；只看"通/不通"会把"慢到只下了 3KB"当成可用；`--max-time 3` 会把"慢"误判成"截断"（默认 10s）。

5. **选 IP 时必须一起看 22 端口。**
   hosts 里那条 `github.com` 记录**同时决定 HTTPS 和 SSH 的去向**。而 GitHub 各边缘节点给不给 22 并不一致：实测 `140.82.121.3` 没有 22、`20.205.243.166` 有。只按 443 吞吐选 IP，就会出现"网页通了、`git push` 反而废了"。
   所以 `malu fix` 会在写入前探一下该节点的 22，没有就提示；彻底的办法是 **`malu ssh --over443`**——GitHub 官方的 443 端口 SSH 入口，走它就不受节点差异影响（`malu ssh --restore` 回滚）。

浏览器还有自己的一套：Edge 的「安全 DNS」(DoH) 会绕过 hosts 直接查公网；改完 hosts 还要去 `edge://net-internals/#dns` 点 Clear host cache。`malu check` 会读 Edge 的 `Local State` 告诉你 DoH 是不是开着。

5. **写完必须再看一眼真通不通**：热点下常见"测速那一秒是好的，写进 hosts 就废了"（2026-12-30 实测：`20.200.245.247` 测 357 KB/s，写入 5 秒后 443 无响应）。所以 `malu fix` 写完会自己再打一次 HTTPS，不通就复测剩下的候选、换一个再写（最多两次，会再弹一次密码）。

## 它在不同网络下不是同一套动作

同样"GitHub 打不开"，根因可能完全不同，所以 `malu fix` 动手前先认清是什么网（`malu net` 单独看）：

| 当前网络 | 怎么认出来 | 码路怎么处理 |
|---|---|---|
| 有线 / Thunderbolt | 默认路由的端口是 Ethernet | 正常测速换 IP，写 hosts |
| 家里/公司 Wi-Fi | 端口是 Wi-Fi，网关是普通网段 | 同上 |
| iPhone 个人热点 | 网关落在 `172.20.10.x`，或 SSID 带 iPhone | **不测速、不写 hosts**，直接给 SSH 两步走 |
| 安卓 / Windows 热点 | 网关 `192.168.43.x` / `192.168.137.x`，SSID 带 AndroidAP | 同上 |
| 公共 Wi-Fi（酒店、咖啡厅） | `captive.apple.com` 探测被改写或跳转 | 先过登录页，什么都不改，改了也没用 |
| VPN 全流量 / 系统代理 | 默认路由是 `utun*`，或 `scutil --proxy` 里有开启项 | 提示先关掉，hosts 指公网 IP 会被塞进隧道 |

热点下想硬测也可以：`malu fix --force`。判断错了也别担心，它只在真的拦住你的时候才拦——先跑一次 `malu quickHTTPS`，现在是通的就一句"不用动"直接退出。

### 1.2.1：把"结论"记住，别每次从零开始

同一台机器换三条网、或者三台机器同一条网，问题表现可以完全相反。根因不是工具"各台各坏"，而是 **hosts 方案只在"至少一个 IP 的 443 能通"时成立**。1.2.0 之前它分不清这两种局面，于是出现过两种典型误伤：

- 某些宽带/热点对 `github.com:443` 是**整段阻断**，10 个候选全不通 —— 用户只看到"失败"，以为工具坏了；
- 上次写进 hosts 的 IP 早死了却一直留着 —— 浏览器每次访问都要先白等一轮超时，**比不写还慢**。

1.2.1 补了三件事：

1. **明确判定"443 全断"**：所有候选都失败时不再只说"没有可用节点"，而是直接给结论「这条网对 github.com:443 整段阻断，换 IP 无从下手」，出路指向 `malu ssh --over443` + `malu git --fix`。
2. **顺手清掉失效的托管 IP**：判定失败时，若 hosts 的 malu 段指向一个 443 不通的地址，自动清掉（且不复活旧的手写记录），让系统退回公网 DNS，至少不再白等超时。`malu check` 也会把这条列为问题。
3. **按网络指纹记结论**：用「网络类型 + 网关 + /24 + SSID」做指纹，把结果（可用 / 443 全断 / 全不通）记进 `~/.config/malu/network-lessons.json`，有效期 45 分钟。同一条网再点修复直接给结论，省两分钟测速和一次密码；换网（换 Wi-Fi、插网线、开热点）指纹变了自动重测。要无视记录：`--force`。

### 1.3.0：应用内检查更新与一键安装

以前升级只能靠 git pull + 重新 install.sh，换个版本要开终端。1.3.0 把这条链路收进菜单栏：

- **检查更新**：`GET api.github.com/repos/MufuDe/malu/releases`，只认正式版（跳过 draft 与 prerelease），版本号按段比较（`1.3.0 > 1.2.10`）而不是字符串比较；启动后一天最多静默查一次，失败不打扰。
- **下载并安装**：取 Release 里的 `.zip`（没有才退到 `.dmg`），带进度窗口下载 → 解压 → 一次管理员授权完成「替换 `/Applications/码路.app` + 拷贝 `malu` 到 `/usr/local/bin` + 去掉 quarantine」→ 提示重启，`open -n` 起新进程。
- **发版流程固化成脚本**：`sh scripts/release.sh` 打出 `dist/Malu-<版本>-macos.zip`（根下就是「码路.app」和「malu」）与 `.sha256`，并打印 `gh release create` 一行命令或网页上传地址。打包逻辑抽到 `scripts/package-app.sh`，与 `install.sh` 共用同一份，保证"装到本机的包"和"发出去的包"完全一致。

没有 Release 时点检查会明确说「还没有发布过版本」，不会假装成功——这在本仓第一次发版前是正常现象。

### 1.2.2：切 SSH 之前先找得到仓库

用户反馈"点了切换 SSH 没反应"。根因不是 SSH 不通，而是**根本没扫到仓库**：

- 仓库扫描深度上限是 4 层，而真实布局是 `~/Doubao/chats/<日期>/<会话>/<仓库>`，`.git` 在**第 5 层** —— 一个都扫不到，于是永远显示"没有 https remote"。
- 命令行还会钻进 `~/.doubao`（豆包自己的沙盒垃圾）和 `~/Library`，扫出无关仓库。
- App 只扫 `~/Doubao`，命令行扫 `~/Doubao` + 当前目录，两边口径不一致。

1.2.2 改法：

1. **深度 4 → 8**，`~/Doubao/chats/日期/会话/仓库` 这种布局一次扫到，更深的 `repos/xxx/app` 也行。
2. **明确跳过噪音**：`~/.doubao/`、`~/Library/`、`~/.Trash/`、`node_modules`、`DerivedData`、`Pods`、`.build`、`.venv`、`vendor`、`.gradle`。
3. **App 与命令行共用 `GitRemotes.defaultRoots()`**：`~/Doubao` 必扫，`~/Documents`、`~/Desktop`、`~/Downloads`、`~/Projects`、`~/Developer`、`~/code`、`~/src` 存在才加。
4. **"没有 https remote"改成有信息量的结论**：报出扫了几个位置、共几个仓库、是否全都已是 SSH；一个仓都没扫到时直接给出 `malu git --scan --path <目录>` 的出路。
5. **22 端口不通时不再硬拦**：自动尝试 `ssh.github.com:443`（写入 `~/.ssh/config` 的 malu 段），443 通了就继续切；两条都不通才提示"先换网"。

判断依据很简单：`malu git --scan` 第一行会打印「共扫到 N 个仓库」，N=0 说明位置没覆盖到，加 `--path` 指到实际目录。

## 在另一台机器上怎么接手

1. `malu check` 看清结论，按上面的表选动作。
2. **那台机器上有 Edge**：确认 `malu check` 里 `Edge 安全 DNS` 是 `off`，不是就去 `edge://settings/privacy` 关掉。
3. **Linux 云主机绝不能写 GitHub hosts**：实测那类机器走内网网关（`github.com` → `192.168.255.x`），硬指公网 IP 全部劣化。本工具只在 macOS 上跑。
4. **`gh` 命令必须带 `-R MufuDe/MyComputer`**，否则会 404 到上游 `iebb/arbor`。

### 新机器一次配好的顺序（照着敲，别跳）

```bash
# 1. 装（会把 CLI 放进 /usr/local/bin，装完自动跑一次 start）
sh scripts/install.sh

# 2. 看清这条网该怎么走：Wi-Fi / 热点 / 有线 / 门户 / VPN 结论都在这
malu start

# 3. 让 git 走 SSH（这是长期最稳的一条；hosts 只在 443 能通时才有意义）
malu ssh              # 先看 22 和 ssh.github.com:443 通不通
malu ssh --over443    # 22 不通、或节点没开 22 时才需要

# 4. 把本机还在走 https 的 remote 全换成 SSH
malu git --scan       # 第一行会打印「共扫到 N 个仓库」，N=0 说明位置没覆盖到
malu git --fix        # 要扫别的盘：malu git --fix --path /Volumes/xxx/repos

# 5. 验证
git -C <仓库> remote -v      # 应该是 git@github.com:...
ssh -T git@github.com       # 应该回 "Hi MufuDe!"
```

三件事必须同时成立，SSH 才算真的能用：**公钥已加到 GitHub 账号**、**`~/.ssh/known_hosts` 里有 `github.com`（走 443 时还要有 `[ssh.github.com]:443`）**、**remote 用的是 `git@github.com:` 而不是 https**。缺哪一步，`malu ssh` 的输出会直接指出来。

换网（家里 Wi-Fi ↔ 手机热点 ↔ 插网线）不需要重做第 3、4 步，SSH 与 remote 跟网络无关；只需要 `malu start` 看这条网要不要动 hosts。热点下工具默认不写 hosts（IP 段是 `172.20.10.x`，写了只会更慢），这个拦截是对的。

5. 回滚永远是两条：`malu restore`，以及 `ls -t /etc/hosts.malu.bak.*`（每次写入前的完整备份，保留最近 20 份）。

## 它不做什么

- 不碰 `raw.githubusercontent.com` / `cdn.jsdelivr.net` / `raw.gitmirror.com`（TLS 层被断，hosts 无解）
- 不在服务器/云主机上写 hosts
- 不替你改 DNS、不装代理、不建 VPN
- 不改系统睡眠策略：熄屏保网只握一个可随手收回的 assertion，唯一动 `pmset` 的是你明确点的 `--clamshell`
- 不常驻后台偷偷改：`watch` 要你自己 `sudo` 起来，App 只在点按钮时动手

## 结构

```
Sources/MaluCore/   Shell / HostsFile / Probe+Candidates / Net(Ssh+Git+Diagnostics+Applier)
Sources/malu/       CLI 入口
Sources/MaluApp/    菜单栏 App（NSStatusItem + NSPopover，正常时角标打勾）
scripts/install.sh  编译 + 打包 + 安装
```

## 打赏

它帮你省下的那几次重试，大概比一杯咖啡值钱；金额随意，不打赏也照常使用，功能没有任何差别。

<table>
<tr><td align="center"><img src="assets/tip-alipay.jpg" width="200"><br>支付宝</td>
<td align="center"><img src="assets/tip-wechat.jpg" width="200"><br>微信</td></tr>
</table>

## 许可证与分发

源码公开，但**不是开源许可**：个人、非商业、在本机使用免费；**禁止商业使用、禁止任何形式的再分发与改名发布**。全文见 [LICENSE](LICENSE)。

- 官方唯一来源：`https://github.com/MufuDe/malu`
- 本项目**不发布预编译包**。想用就自己克隆编译（`scripts/bootstrap.sh` 一条命令）。这不是为了藏什么——真要让人读懂，这几百行源码本来就是公开的；而是让"改个名字、换个图标就拿去发"的成本，不低于自己写一个。
- 遇到别处下载的"码路 / malu"，那不是这个项目，出问题别找这里。
