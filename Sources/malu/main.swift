import Foundation
import MaluCore

let version = "1.2.2"

func line(_ s: String = "") { print(s) }
func pad(_ s: String, _ n: Int) -> String {
    let c = s.count
    return c >= n ? s : s + String(repeating: " ", count: n - c)
}

func usage() {
    line("""
    码路 malu \(version) — 一条命令治好 github.com 时快时慢

    用法:
      malu net                 看当前是什么网（热点/Wi-Fi/有线/门户/VPN）以及该走哪条路
      malu start               第一次用就跑它：认出你的网、判断 443 通不通、直接告诉你下一步敲什么
      malu check               体检：网络类型 / 解析 / hosts 是否被系统重读 / 实测速度 / Edge DoH / 22 端口
      malu speed [--timeout N] [--force]
                               串行测所有候选 IP，只测不写（同一条网 45 分钟内已有结论会直接跳过）
      malu fix [--timeout N] [--force]
                               测速 → 写最快的 IP → 重启解析 → 验证（弹一次管理员密码）
                               热点/门户/VPN 下会先拦住你，--force 才硬测
                               同一条网 45 分钟内已判定「443 全断」时直接给结论、顺手清掉失效的旧 IP
      malu apply --ip 1.2.3.4  直接指定 IP 写入
      malu show                打印 malu 管理的 hosts 段与当前解析
      malu restore             删掉 malu 段并恢复被停用的旧记录
      malu ssh                 测 22 端口与 ssh.github.com:443 两条路
      malu ssh --over443       让 git 走 ssh.github.com:443（节点没开 22 时用）
      malu ssh --restore       撤销上面这条配置
      malu git --scan [--path DIR]  列出 remote 还是 https://github.com 的仓库
      malu git --fix  [--path DIR]  把它们改成 git@github.com:（打印改动前后 URL）
      malu watch [--interval N] 前台守护，劣化自动换 IP（需 sudo）
      malu keepnet             熄屏保网：屏幕照常熄，系统别睡（看状态）
      malu keepnet on [--for 8h] [--clamshell]
                               本次：熄屏不断网，屏幕再次亮起后自动撤销
                               --clamshell 连合盖也不睡（要一次管理员密码，退出时还原）
      malu keepnet always      常驻：登录后一直生效（写一个用户级 LaunchAgent）
      malu keepnet off [--force]
                               立刻全收，含合盖策略的还原；--force 连别处起的 caffeinate 一起收
      malu version

    退出码: 0 正常 / 1 有问题 / 2 参数错误
    """)
}

func intArg(_ args: [String], _ name: String, default def: Int) -> Int {
    guard let i = args.firstIndex(of: name), i + 1 < args.count, let v = Int(args[i + 1]) else { return def }
    return v
}

func strArg(_ args: [String], _ name: String) -> String? {
    guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
    return args[i + 1]
}

func clock() -> String {
    let f = DateFormatter(); f.dateFormat = "HH:mm:ss"; return f.string(from: Date())
}

func printProbe(_ r: ProbeResult) {
    if r.ok {
        line("  \(pad(r.ip, 17)) 延迟 \(pad(r.latencyText, 9)) 吞吐 \(pad(r.speedText, 10)) HTTP \(r.httpCode)")
    } else {
        line("  \(pad(r.ip, 17)) 不可用    \(r.note)")
    }
}

// MARK: - 子命令

func cmdNet() -> Int32 {
    let p = NetworkProfile.detect()
    let a = NetworkStrategy.advise(p)
    line("=== 当前网络 ===")
    line("类型       : \(p.kind.rawValue)")
    line("接口       : " + (p.interface.isEmpty ? "（没有默认路由，可能没联网）"
                                          : "\(p.interface) · \(p.hardwarePort.isEmpty ? "未知端口" : p.hardwarePort) · 本机 \(p.localIP)"))
    line("网关       : \(p.gateway.isEmpty ? "（无）" : p.gateway)")
    if !p.ssid.isEmpty { line("SSID       : \(p.ssid)") }
    line("强制门户   : \(p.captivePortal ? "有 —— 先开浏览器把登录页过掉" : "无")")
    line("VPN        : \(p.vpnActive ? "接管了默认路由" : "未接管")")
    line("系统代理   : \(p.proxied ? "开着" : "关着")")
    line("此刻 HTTPS : " + (Diagnostics.quickHTTPS() ? "通" : "不通"))
    line("")
    line("=== 该怎么办 ===")
    line("· \(a.headline)")
    for n in a.notes { line("· \(n)") }
    return 0
}

func cmdStart() -> Int32 {
    line("=== 码路 · 第一次用 ===")
    let np = NetworkProfile.detect()
    var net = np.summary
    if np.captivePortal { net += " · 有强制门户" }
    if np.vpnActive { net += " · VPN 接管中" }
    if np.proxied { net += " · 代理开着" }
    line("你的网络：" + net)
    line("")

    let httpOK = Diagnostics.quickHTTPS()
    let ssh = SshProbe.check()
    line("github.com 的 443 ：" + (httpOK ? "现在通" : "现在不通"))
    line("git 走 SSH       ：" + (ssh.ok ? "通（\(ssh.detail)）" : "不通（\(ssh.detail)）"))
    line("")

    if httpOK {
        line("结论：现在能正常访问，什么都不用改。")
        line("")
        line("想让它以后自动挑最快的节点、慢的时候自动换：")
        line("  malu fix              # 测速 + 写 hosts，弹一次管理员密码")
        line("菜单栏点「码路」随时看状态：正常是对勾角标，有问题变三角。")
        return 0
    }

    if ssh.ok {
        line("结论：网页打不开，但推送不受影响 —— 交给 SSH 就行。")
        line("")
        line("两条命令收工：")
        line("  malu ssh --over443    # 万一节点没开 22，让 git 改走 443 通道")
        line("  malu git --fix        # 把 https://github.com 的 remote 换成 SSH")
        line("")
        line("还想试试换 IP 能不能救网页：malu fix（不行它会自己判定并收手）")
        line("")
        line("为什么两台电脑表现不一样：每台机器所在网络对 443 的封锁程度不同，")
        line("这条网如果把 443 整段掐掉，换哪个 IP 都一样，SSH 才是路。")
        return 0
    }

    let advice = NetworkStrategy.advise(np)
    line("结论：\(advice.headline)")
    for n in advice.notes { line("  · \(n)") }
    line("")
    line("下一步：")
    if advice.skipHostsProbing {
        line("  先把网络本身弄通（过登录页 / 关掉 VPN 或代理 / 换一条网），再跑 malu check 看。")
    } else {
        line("  跑 malu fix 试一次；还不行就 malu check 看具体卡在哪。")
    }
    return 1
}

func cmdCheck() -> Int32 {
    let d = Diagnostics.diagnose()
    line("=== 码路体检 · \(d.domain) ===")
    let np = NetworkProfile.detect()
    line("当前网络            : \(np.summary)" + (np.captivePortal ? " · 有强制门户，先登录" : "")
         + (np.vpnActive ? " · VPN 接管中" : "") + (np.proxied ? " · 代理开着" : ""))
    line("malu 托管的 IP      : \(d.hostsManagedIP ?? "（无）")")
    if !d.hostsLegacyLines.isEmpty {
        line("hosts 里的手写记录  : \(d.hostsLegacyLines.count) 行（malu 写入时会停用它们，不删）")
    }
    line("系统实际解析        : \(d.resolvedIPs.isEmpty ? "（失败）" : d.resolvedIPs.joined(separator: ", "))")
    let https = d.httpOK ? "OK" : "失败"
    let total = d.httpTotal > 0 ? String(format: "%.2fs", d.httpTotal) : "-"
    line("HTTPS 实测          : \(https) HTTP \(d.httpCode)，\(d.httpSpeedText)，\(total)")
    let df = DateFormatter(); df.dateFormat = "MM-dd HH:mm:ss"
    line("mDNSResponder 启动  : \(d.mdnsStart.map { df.string(from: $0) } ?? "取不到")")
    if let h = d.hostsMod { line("/etc/hosts 修改时间  : \(df.string(from: h))") }
    line("Edge 安全 DNS       : \(d.edgeDoH ?? "未检测到 Edge 配置")")
    line("git 低速阈值        : \(d.gitLowSpeed ?? "未设置")")
    line("SSH（22 端口）      : \(d.sshOK ? "通 · \(d.sshDetail)" : "不通 · \(d.sshDetail)")")
    line("SSH 443 通道        : \(SshConfig.isEnabled() ? "已启用（适合无 22 的节点）" : "未启用")")
    line("熄屏保网            : \(KeepNet.summaryLine())")
    line("")
    if !d.verdict.isEmpty { line("结论：\(d.verdict)"); line("") }

    if d.healthy {
        line("没有发现问题，不用动。")
        for h in d.hints { line("· \(h)") }
        return 0
    }
    line("发现问题 \(d.issues.count) 条：")
    for (i, s) in d.issues.enumerated() { line("  \(i + 1). \(s)") }
    if !d.hints.isEmpty {
        line("")
        line("建议：")
        for h in d.hints { line("  · \(h)") }
    }
    return 1
}

func cmdSpeed(timeout: TimeInterval, force: Bool = false) -> Int32 {
    let np = NetworkProfile.detect()
    let fp = NetMemory.fingerprint(np)
    if !force, let lesson = NetMemory.lesson(for: np), lesson.verdict != "ok443" {
        line("网络：\(np.summary)")
        line("不用测了：\(NetMemory.describe(lesson)) → \(NetMemory.verdictText[lesson.verdict] ?? lesson.verdict)。")
        line("强制重测：malu speed --force")
        return 1
    }
    let ips = Candidates.all()
    line("串行测速 \(ips.count) 个候选（每个最多 \(Int(timeout))s，热点请别同时下载）…")
    let results = Prober.probeAll(ips, timeout: timeout) { printProbe($0) }
    line("")
    guard let best = results.first(where: { $0.ok }) else {
        let s = SshProbe.check()
        NetMemory.record(NetLesson(
            fingerprint: fp, label: np.summary, measuredAt: Date(),
            verdict: s.ok ? "block443" : "blocked", bestIP: nil, usableIPs: [],
            note: s.ok ? "\(results.count) 个候选的 443 全不通，SSH 通" : "443 与 SSH 都不通"))
        line("没有可用的 HTTPS 节点。")
        line(s.ok ? "但 22 端口通（\(s.detail)）→ 走 SSH：`malu git --fix`"
                  : "22 端口也不通（\(s.detail)）→ 是网络整体阻断，换网络比改 hosts 有效。")
        return 1
    }
    NetMemory.record(NetLesson(
        fingerprint: fp, label: np.summary, measuredAt: Date(),
        verdict: "ok443", bestIP: best.ip,
        usableIPs: results.filter { $0.ok }.map(\.ip),
        note: "\(best.ip) 可用"))
    line("最快：\(best.ip)  延迟 \(best.latencyText)  吞吐 \(best.speedText)")
    let current = HostsFile().currentManagedIP()
    if current == best.ip {
        line("hosts 用的就是它，不用改。")
    } else {
        line("hosts 现在用 \(current ?? "（无 malu 记录）")，可跑 `malu fix`。")
    }
    return 0
}

/// 把 hosts 里 malu 自己写、但此刻已经不通的条目清掉（不复活旧记录）。
/// 死 IP 留在 hosts 里不是"没用"，是**有害**：浏览器每访问一次都要先白等一轮超时。
/// force = true 时不再单独探测，直接清（调用方已经确认整条路径打不开了）。
@discardableResult
func cleanDeadManaged(force: Bool = false, hosts: HostsFile = HostsFile()) -> Bool {
    guard let cur = hosts.currentManagedIP() else { return false }
    let p = Prober.probe(ip: cur, timeout: 5)
    guard force || !p.ok else { return false }
    line("   顺手清掉 hosts 里已经失效的 \(cur)（\(p.ok ? "实测劣化" : "443 不通：\(p.note)")）…")
    do {
        try Applier.clearManaged(hosts: hosts)
        line("   已清 ✓ 系统解析会退回公网 DNS（旧内容在 /etc/hosts.malu.bak.*）")
        return true
    } catch {
        line("   清理没成功：\(error.localizedDescription)")
        return false
    }
}

func cmdFix(timeout: TimeInterval, dryRun: Bool, force: Bool = false) -> Int32 {
    let np = NetworkProfile.detect()
    let advice = NetworkStrategy.advise(np)
    let fp = NetMemory.fingerprint(np)
    line("网络：\(np.summary)")

    // 先翻这台机器在这条网上的历史结论：443 全断的网，测速只是陪跑，白花两分钟和一次密码。
    if !force, let lesson = NetMemory.lesson(for: np), lesson.verdict != "ok443" {
        let verdict = NetMemory.verdictText[lesson.verdict] ?? lesson.verdict
        line("")
        line("不用测了：\(NetMemory.describe(lesson)) → \(verdict)。")
        line(lesson.verdict == "block443"
             ? "hosts 写哪个 IP 都一样不通，能干活的是 SSH。"
             : "443 与 SSH 都不通，是这条网整体够不到 GitHub，换网络再说。")
        if !dryRun { cleanDeadManaged() }
        let s = SshProbe.check()
        if s.ok {
            line("")
            line("22 端口通（\(s.detail)）→ 两步收工：")
            line("  malu ssh --over443   # 节点没开 22 时让 git 走 443 通道")
            line("  malu git --fix       # remote 换成 git@github.com:")
        }
        line("")
        line("想无视这条记录重新测：malu fix --force")
        return 1
    }

    if advice.skipHostsProbing && !force && !dryRun {
        line("先说方向：\(advice.headline)")
        for n in advice.notes { line("  · \(n)") }
        if Diagnostics.quickHTTPS() {
            line("")
            line("不过此刻 HTTPS 实测是通的 —— 不用动 hosts，先用着。")
            return 0
        }
        if advice.preferSSH {
            let s = SshProbe.check()
            line("")
            line(s.ok
                 ? "SSH 是通的（\(s.detail)）：`malu ssh --over443` 然后 `malu git --fix`，收工。"
                 : "SSH 也不通：这条网整体够不到 GitHub，换网络比改 hosts 有效。")
        }
        return 1
    }
    if advice.skipHostsProbing && (force || dryRun) {
        line("（按你的要求跳过网络判断，强行测速）")
    }
    let ips = Candidates.all()
    line("① 串行测速 \(ips.count) 个候选…")
    let results = Prober.probeAll(ips, timeout: timeout) { printProbe($0) }
    guard let best = results.first(where: { $0.ok }) else {
        line("")
        let s = SshProbe.check()
        NetMemory.record(NetLesson(
            fingerprint: fp, label: np.summary, measuredAt: Date(),
            verdict: s.ok ? "block443" : "blocked", bestIP: nil, usableIPs: [],
            note: s.ok ? "\(results.count) 个候选的 443 全不通，SSH 通" : "443 与 SSH 都不通"))
        line("判定：\(results.count) 个候选的 443 全都不通 —— 这条网对 github.com:443 是整段阻断。")
        line("这不是「挑错了 IP」，换 IP 无从下手，hosts 也不该继续占着位置。")
        cleanDeadManaged()
        line("")
        if s.ok {
            line("22 端口通（\(s.detail)）→ 两步收工：")
            line("  malu ssh --over443   # 节点没开 22 时让 git 走 443 通道")
            line("  malu git --fix       # remote 换成 git@github.com:")
        } else {
            line("HTTPS 与 SSH 都不通：是这条网整体够不到 GitHub，换网络比改 hosts 有效。")
        }
        line("结论已按「网络指纹」记住，45 分钟内再跑 fix 会直接跳过测速。")
        return 1
    }
    line("")
    line("② 选中 \(best.ip)（延迟 \(best.latencyText)，吞吐 \(best.speedText)）")

    // 关键一步：hosts 记录同时决定 HTTPS 和 SSH 的去向。
    // 有些边缘节点根本没开 22（实测 140.82.121.3），只按 443 选就会把 git push 弄死。
    let has22 = Ports.open(best.ip, 22)
    if !has22 {
        if SshConfig.isEnabled() {
            line("   · 该节点没有 22 端口，但 SSH 已配成走 443，git 不受影响")
        } else {
            line("   ⚠︎ 该节点没有开放 22 端口：换成它以后 git push（走 github.com:22）会失败。")
            line("     先执行 `malu ssh --over443`，让 SSH 改用 ssh.github.com:443。")
        }
    }
    if dryRun { line("--dry-run：不写入。"); return 0 }

    let same = HostsFile().currentManagedIP() == best.ip
    line(same ? "③ 已是该 IP，只重写并重启解析（弹一次管理员密码）…"
              : "③ 写入 hosts（弹一次管理员密码）…")
    let written: String?
    do {
        let out = try Fixer.applyBest(ranked: results) { line("   " + $0) }
        written = out.ip
    } catch {
        line("   失败：\(error.localizedDescription)")
        return 1
    }

    line("④ 验证系统解析…")
    guard let finalIP = written, let v = Optional(Applier.verify(expected: finalIP)), v.ok else {
        line("   解析没跟上最后一次写入：试 `sudo killall -9 mDNSResponder`，或重启。")
        return 1
    }
    line("   解析已是 \(finalIP) ✓")

    let d = Diagnostics.diagnose()
    line("⑤ HTTPS 实测：\(d.httpOK ? "OK" : "失败") HTTP \(d.httpCode)，\(d.httpSpeedText)")
    if !d.issues.isEmpty {
        line("   仍有 \(d.issues.count) 条：")
        for s in d.issues { line("   · \(s)") }
    }
    line("")
    if d.httpOK {
        NetMemory.record(NetLesson(
            fingerprint: fp, label: np.summary, measuredAt: Date(),
            verdict: "ok443", bestIP: finalIP,
            usableIPs: results.filter { $0.ok }.map(\.ip),
            note: "\(finalIP) 可用"))
        line("完成。")
        return 0
    }

    // 写进去了却依然打不开：这个 IP 此刻不可用，留在 hosts 里就是"每次访问先白等一轮超时"。
    // 宁可退回系统 DNS，也不要把死地址钉住 —— 这是 1.2.1 补的。
    let s = SshProbe.check()
    NetMemory.record(NetLesson(
        fingerprint: fp, label: np.summary, measuredAt: Date(),
        verdict: s.ok ? "block443" : "blocked", bestIP: nil,
        usableIPs: results.filter { $0.ok }.map(\.ip),
        note: s.ok ? "写入后仍打不开，443 实质不可用，SSH 通" : "443 与 SSH 都不通"))
    line("hosts 已更新但访问仍未恢复：问题在网络侧，不在 hosts。")
    line("这条网的 IP 是忽通忽断的，测速那一秒能通不代表能用。")
    cleanDeadManaged(force: true)
    line("")
    if s.ok {
        line("22 端口通（\(s.detail)）→ 别再追 IP 了，两步收工：")
        line("  malu ssh --over443")
        line("  malu git --fix")
    } else {
        line("SSH 也不通：换一条网比继续调 hosts 有效。")
    }
    line("结论已按网络记住，45 分钟内再跑 fix 直接给结论、不再花时间测速。")
    return 1
}

func cmdShow() -> Int32 {
    let hosts = HostsFile()
    line("=== /etc/hosts 中 malu 管理的段 ===")
    if let lines = try? hosts.readLines(),
       let b = lines.firstIndex(of: HostsFile.beginMarker),
       let e = lines.firstIndex(of: HostsFile.endMarker), b <= e {
        for l in lines[b...e] { line(l) }
    } else {
        line("（没有 malu 段）")
    }
    line("")
    let resolved = Diagnostics.resolve("github.com")
    line("当前解析：\(resolved.isEmpty ? "失败" : resolved.joined(separator: ", "))")
    line("最近备份：")
    let r = Shell.run("/bin/ls", ["-t", "-1", "/etc/"])
    for b in r.stdout.split(separator: "\n").filter({ $0.hasPrefix("hosts.malu.bak.") }).prefix(5) {
        line("  /etc/\(b)")
    }
    return 0
}

func cmdRestore() -> Int32 {
    do {
        try Applier.restore()
    } catch {
        line("恢复失败：\(error.localizedDescription)")
        return 1
    }
    let resolved = Diagnostics.resolve("github.com")
    line("已删掉 malu 段并恢复旧记录，解析已重启。当前解析："
         + (resolved.isEmpty ? "失败" : resolved.joined(separator: ", ")))
    return 0
}

func cmdSsh(over443: Bool, restore: Bool) -> Int32 {
    if restore {
        do {
            let removed = try SshConfig.disable()
            line(removed ? "已删除 malu 的 SSH 443 配置段。" : "没有找到 malu 的配置段。")
        } catch {
            line("删除失败：\(error.localizedDescription)")
            return 1
        }
        return 0
    }

    if over443 {
        do {
            try SshConfig.enable()
            line("已写入 ~/.ssh/config：github.com → ssh.github.com:443")
        } catch {
            line("写入失败：\(error.localizedDescription)")
            return 1
        }
        let s = SshProbe.check(timeout: 12)
        line(s.ok ? "验证：走 443 的 SSH 已通（\(s.detail)）" : "验证失败：\(s.detail)")
        return s.ok ? 0 : 1
    }

    // 默认：把两条路都测一遍
    let direct = SshProbe.check(timeout: 8)
    let via443 = SshProbe.check(host: "ssh.github.com", timeout: 8, port: 443)
    line("22 端口（github.com:22）      : \(direct.ok ? "通 · \(direct.detail)" : "不通 · \(direct.detail)")")
    line("443 端口（ssh.github.com:443）: \(via443.ok ? "通 · \(via443.detail)" : "不通 · \(via443.detail)")")
    line("当前 ~/.ssh/config 的 443 段  : \(SshConfig.isEnabled() ? "已启用" : "未启用")")

    if !direct.ok, via443.ok, !SshConfig.isEnabled() {
        line("")
        line("建议：malu ssh --over443    # 让 git 走 443，不受节点是否开放 22 影响")
    }
    return direct.ok ? 0 : (via443.ok ? 0 : 1)
}

func defaultRoots() -> [String] { GitRemotes.defaultRoots() }

func cmdGit(fix: Bool, path: String?) -> Int32 {
    let roots = path.map { [$0] } ?? GitRemotes.defaultRoots()
    let survey = GitRemotes.scan(roots: roots)
    let changes = survey.changes
    line("扫描范围：\(roots.joined(separator: "、"))")
    line("共扫到 \(survey.total) 个仓库。")
    if changes.isEmpty {
        line("没有一个 remote 还走 https://github.com —— 都已经在走 SSH，不用切。")
        return 0
    }
    line("发现 \(changes.count) 个 remote 走 HTTPS：")
    for c in changes {
        line("  \(c.repo)")
        line("    \(c.name): \(c.oldURL)")
    }
    guard fix else {
        line("")
        line("加 --fix 执行改写。原 URL 已在上面打印，需要时可 `git remote set-url <name> <旧URL>` 改回。")
        return 0
    }
    line("")
    // 切之前先确认 SSH 能通；22 不通就试 443 通道，两条都不通才警告。
    var sshOK = SshProbe.check().ok
    if !sshOK, !SshConfig.isEnabled() {
        line("22 端口不通，尝试走 ssh.github.com:443…")
        if (try? SshConfig.enable()) != nil, SshProbe.check(host: "ssh.github.com", port: 443).ok {
            sshOK = true
            line("已启用 443 通道（malu ssh --restore 撤销）。")
        }
    }
    if !sshOK {
        line("⚠︎ SSH 两条路都不通，切过去也推不上。先解决网络，或换一条网再试。")
    }
    line("改写为 SSH…")
    let fails = GitRemotes.apply(changes)
    for c in changes where !fails.contains(where: { $0.hasPrefix(c.repo) }) {
        line("  ✓ \(c.repo) [\(c.name)] → \(c.newURL)")
    }
    for f in fails { line("  ✗ \(f)") }
    let tuned = GitRemotes.tuneGitConfig()
    if !tuned.isEmpty { line("同时设置慢网保险：\(tuned.joined(separator: ", "))") }
    return fails.isEmpty ? 0 : 1
}

func cmdWatch(interval: TimeInterval) -> Int32 {
    if geteuid() != 0 {
        line("watch 需要 root 才能在劣化时自动改 hosts：sudo malu watch --interval 300")
        return 2
    }
    line("守护启动，每 \(Int(interval))s 复测，Ctrl-C 退出。")
    var last = HostsFile().currentManagedIP()
    while true {
        let cur = last ?? ""
        let r = Prober.probe(ip: cur.isEmpty ? Candidates.builtin[0] : cur, timeout: 8)
        if !cur.isEmpty, r.ok, r.speed > 60 * 1024 {
            line("[\(clock())] \(cur) 正常 \(r.speedText)")
        } else {
            line("[\(clock())] \(cur.isEmpty ? "无 IP" : "\(cur) 劣化")，重新测速…")
            let results = Prober.probeAll(Candidates.all(), timeout: 8)
            if let best = results.first(where: { $0.ok }) {
                if best.ip != cur {
                    line("  换到 \(best.ip)（\(best.speedText)）")
                    do {
                        try Applier.apply(ip: best.ip)
                        last = best.ip
                        let v = Applier.verify(expected: best.ip)
                        line(v.ok ? "  解析已验证 ✓" : "  解析未更新，需要 killall -9 mDNSResponder")
                    } catch {
                        line("  写入失败：\(error.localizedDescription)")
                    }
                } else {
                    line("  仍是最优，保持不动")
                }
            } else {
                line("  所有候选都不可用，等下一轮")
            }
        }
        Thread.sleep(forTimeInterval: interval)
    }
}

// MARK: - 熄屏保网

/// `--for 8h` / `--for 30m` / `--for 90`（不带单位按小时）
func hoursArg(_ args: [String]) -> Double {
    guard let s = strArg(args, "--for") else { return KeepNet.defaultHours }
    let lower = s.lowercased()
    if lower.hasSuffix("h"), let v = Double(lower.dropLast()) { return v }
    if lower.hasSuffix("m"), let v = Double(lower.dropLast()) { return v / 60 }
    if let v = Double(lower) { return v }
    return KeepNet.defaultHours
}

func printKeepNet(_ s: KeepNetStatus) {
    line("熄屏保网 : \(KeepNet.summaryLine())")
    if s.holding, let m = s.meta {
        line("入口     : \(m.owner) · pid \(m.pid.map(String.init) ?? "-") · 兜底 \(m.expiresAt.map { "至 \(KeepNet.clock($0))" } ?? "不设（常驻）")")
    }
    if s.holding {
        line("据此判断 : pmset -g assertions 里确有 caffeinate 握着 PreventUserIdleSystemSleep")
    }
    if let hint = KeepNet.batteryHint() { line("提醒     : \(hint)") }
    if s.clamshell && !s.clamshellPending {
        line("合盖模式 : 开着（disablesleep=1），malu keepnet off 会一并还原")
    }
}

func cmdKeepNet(_ rest: [String]) -> Int32 {
    let sub = rest.first ?? "status"
    switch sub {
    case "status", "show":
        printKeepNet(KeepNet.status())
        return 0

    case "on":
        let mode: KeepNetMode = rest.contains("--always") || rest.contains("always") ? .always : .once
        let clamshell = rest.contains("--clamshell")
        let hours = hoursArg(rest)
        do {
            let s = try KeepNet.start(mode: mode, hours: hours, clamshell: clamshell, owner: "cli")
            printKeepNet(s)
            guard s.holding else { return 1 }
            if mode == .once {
                line("")
                line("提示：命令行没有常驻进程替你盯屏幕，所以这条按「开到我关、或 \(KeepNet.durationText(hours * 3600)) 后到期」算；")
                line("      要精确的「这一次熄屏」用菜单栏那个开关。")
            }
            return 0
        } catch KeepNetError.cancelled {
            line("已取消：没有输入管理员密码，合盖策略没有改动。")
            return 2
        } catch {
            line("失败：\(error.localizedDescription)")
            return 1
        }

    case "always":
        do {
            let s = try KeepNet.start(mode: .always, clamshell: false, owner: "cli")
            printKeepNet(s); return s.holding ? 0 : 1
        } catch {
            line("失败：\(error.localizedDescription)"); return 1
        }

    case "off":
        let (s, foreign) = KeepNet.stop(root: true, force: rest.contains("--force"))
        printKeepNet(s)
        if !foreign.isEmpty {
            line("另有 \(foreign.count) 个不是码路启动的 caffeinate 仍在保网（pid \(foreign.map(String.init).joined(separator: ", "))）")
            line("那是你在别处开的，码路不替你杀；要一并收掉：malu keepnet off --force")
        }
        if s.holding {
            if !foreign.isEmpty && s.meta == nil {
                line("码路自己的那份已收干净；系统仍不会休眠，是因为上面那个别处起的 caffeinate。")
                return 0
            }
            line("没有收干净：仍有 caffeinate 在跑")
            return 1
        }
        if s.clamshellPending {
            line("合盖策略仍是 disablesleep=1，还没有还原（缺一次密码）")
            return 1
        }
        line("已恢复系统默认：屏幕熄灭后照常休眠，网络会断。")
        return 0

    default:
        line("用法: malu keepnet [status|on [--for 8h] [--clamshell]|always|off]")
        return 2
    }
}

// MARK: - 入口

let args = Array(CommandLine.arguments.dropFirst())
let cmd = args.first ?? "help"
var code: Int32 = 0

switch cmd {
case "start":  code = cmdStart()
case "check":  code = cmdCheck()
case "speed":  code = cmdSpeed(timeout: TimeInterval(intArg(args, "--timeout", default: 10)),
                               force: args.contains("--force"))
case "net":    code = cmdNet()
case "fix":    code = cmdFix(timeout: TimeInterval(intArg(args, "--timeout", default: 10)),
                             dryRun: args.contains("--dry-run"),
                             force: args.contains("--force"))
case "apply":
    guard let ip = strArg(args, "--ip") else {
        line("缺少 --ip，例如: malu apply --ip 20.205.243.166"); exit(2)
    }
    do {
        try Applier.apply(ip: ip)
        let v = Applier.verify(expected: ip)
        if v.ok {
            line("已写入 \(ip)，解析验证通过 ✓"); code = 0
        } else {
            let got = v.resolved.isEmpty ? "失败" : v.resolved.joined(separator: ", ")
            line("已写入 \(ip)，但解析仍是 \(got)，需要 killall -9 mDNSResponder"); code = 1
        }
    } catch {
        line(error.localizedDescription); code = 1
    }
case "show":    code = cmdShow()
case "restore": code = cmdRestore()
case "ssh":     code = cmdSsh(over443: args.contains("--over443"), restore: args.contains("--restore"))
case "git":     code = cmdGit(fix: args.contains("--fix"), path: strArg(args, "--path"))
case "watch":   code = cmdWatch(interval: TimeInterval(intArg(args, "--interval", default: 300)))
case "keepnet": code = cmdKeepNet(Array(args.dropFirst()))
case "version", "--version", "-v": line("码路 malu \(version)")
default: usage()
}
exit(code)
