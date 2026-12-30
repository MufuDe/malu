import Foundation

// MARK: - 22 端口

/// 22 端口能不能通。这条信息比"哪个 IP 快"更重要：
/// 实测有些网络（移动热点、办公网）把到 GitHub 的 443 掐到几十 KB/s，22 端口却完全正常。
/// 这时候折腾 hosts 毫无意义，换 SSH 立刻好。
public struct SshStatus {
    public let ok: Bool
    public let detail: String
}

public enum SshProbe {
    public static func check(host: String = "github.com",
                             timeout: TimeInterval = 8,
                             port: Int = 22) -> SshStatus {
        var args = ["-T",
                    "-o", "BatchMode=yes",
                    "-o", "StrictHostKeyChecking=accept-new",
                    "-o", "ConnectTimeout=\(Int(timeout))"]
        if port != 22 { args += ["-p", "\(port)"] }
        args.append("git@\(host)")
        let r = Shell.run("/usr/bin/ssh", args, timeout: timeout + 5)

        let out = r.stdout + r.stderr
        if out.contains("successfully authenticated") {
            return SshStatus(ok: true, detail: extractName(out) ?? "已认证")
        }
        if r.timedOut { return SshStatus(ok: false, detail: "连接超时（22 端口不通）") }
        if out.contains("Permission denied") { return SshStatus(ok: false, detail: "认证被拒：本机 SSH key 没加到 GitHub") }
        if out.contains("Connection refused") { return SshStatus(ok: false, detail: "22 端口被拒绝（网络封了 SSH）") }
        let last = out.split(separator: "\n").last.map(String.init) ?? "未知原因"
        return SshStatus(ok: false, detail: last)
    }

    private static func extractName(_ out: String) -> String? {
        guard let range = out.range(of: "Hi ") else { return nil }
        let rest = out[range.upperBound...]
        guard let bang = rest.firstIndex(of: "!") else { return nil }
        return "账号 " + String(rest[..<bang])
    }
}

// MARK: - git remote

public struct RemoteChange {
    public let repo: String
    public let name: String
    public let oldURL: String
    public let newURL: String
}

public enum GitRemotes {
    /// 扫描时要跳过的目录（小写、带前后斜杠，按路径子串匹配）。
    /// 只跳真正的噪音：豆包自己的工作区/沙箱垃圾、系统库、回收站、依赖与构建产物。
    private static let skipParts: [String] = [
        "/.doubao/", "/Library/", "/.Trash/", "/node_modules/", "/DerivedData/",
        "/Pods/", "/.build/", "/.venv/", "/vendor/", "/.git/", "/.gradle/",
    ]

    /// 找仓库。默认深度 8 —— 因为常见的会话布局是
    /// `~/Doubao/chats/<日期>/<会话>/<仓库>`，`.git` 在第 5 层；
    /// 旧的 4 层在真机上会一个都扫不到。
    public static func findRepos(under root: String, maxDepth: Int = 8) -> [String] {
        guard FileManager.default.fileExists(atPath: root) else { return [] }
        let r = Shell.run("/usr/bin/find", [
            root, "-maxdepth", "\(maxDepth)", "-name", ".git", "-prune",
        ], timeout: 120)
        var dirs: [String] = []
        for line in r.stdout.split(separator: "\n") {
            let p = String(line)
            guard p.hasSuffix("/.git") else { continue }
            var dir = String(p.dropLast(5))
            if dir.hasSuffix("/") { dir = String(dir.dropLast()) }
            let probe = dir + "/"
            if skipParts.contains(where: { probe.contains($0) }) { continue }
            dirs.append(dir)
        }
        return dirs
    }

    /// 默认要扫的根：~/Doubao 必扫，其余常见开发目录存在才加。
    /// App 与命令行共用这一处，避免两边口径不一致（旧的 App 只看 ~/Doubao）。
    public static func defaultRoots() -> [String] {
        let home = NSHomeDirectory()
        var roots = [home + "/Doubao"]
        let cwd = FileManager.default.currentDirectoryPath
        if !cwd.hasPrefix(home) { roots.append(cwd) }
        for name in ["Documents", "Desktop", "Downloads", "Projects", "Developer", "code", "src"] {
            let p = home + "/" + name
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: p, isDirectory: &isDir), isDir.boolValue,
               !roots.contains(p) {
                roots.append(p)
            }
        }
        return roots
    }

    /// 扫一遍：同时给出「扫到多少仓库」和「其中多少个 remote 还走 HTTPS」。
    public static func scan(roots: [String], maxDepth: Int = 8) -> (total: Int, changes: [RemoteChange]) {
        var total = 0
        var changes: [RemoteChange] = []
        for root in roots {
            for repo in findRepos(under: root, maxDepth: maxDepth) {
                total += 1
                let names = Shell.run("/usr/bin/env", ["git", "-C", repo, "remote"]).stdout
                    .split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
                    .filter { !$0.isEmpty }
                for name in names {
                    let url = Shell.run("/usr/bin/env", ["git", "-C", repo, "remote", "get-url", name])
                        .combined.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard url.hasPrefix("https://github.com/") else { continue }
                    let tail = String(url.dropFirst("https://github.com/".count))
                    if tail.isEmpty { continue }
                    changes.append(RemoteChange(repo: repo, name: name,
                                                oldURL: url, newURL: "git@github.com:" + tail))
                }
            }
        }
        return (total, changes)
    }

    public static func planFixes(roots: [String], maxDepth: Int = 8) -> [RemoteChange] {
        scan(roots: roots, maxDepth: maxDepth).changes
    }

    @discardableResult
    public static func apply(_ changes: [RemoteChange]) -> [String] {
        var failures: [String] = []
        for c in changes {
            let r = Shell.run("/usr/bin/env", ["git", "-C", c.repo, "remote", "set-url", c.name, c.newURL])
            if !r.ok { failures.append("\(c.repo) [\(c.name)]: \(r.combined)") }
        }
        return failures
    }

    /// git 在慢网下的三个保险，避免"卡在 0.5KB/s 十分钟才报错"。
    public static func tuneGitConfig() -> [String] {
        let pairs: [(String, String)] = [
            ("http.lowSpeedLimit", "1000"),
            ("http.lowSpeedTime", "30"),
            ("http.postBuffer", "524288000"),
        ]
        var applied: [String] = []
        for (k, v) in pairs {
            let cur = Shell.run("/usr/bin/env", ["git", "config", "--global", "--get", k]).combined
            if cur.trimmingCharacters(in: .whitespaces) == v { continue }
            if Shell.run("/usr/bin/env", ["git", "config", "--global", k, v]).ok {
                applied.append("\(k)=\(v)")
            }
        }
        return applied
    }
}

// MARK: - 端口与 SSH 配置

public enum Ports {
    /// 端口是否开放（nc 建连探测，不登录、不认证）。
    public static func open(_ ip: String, _ port: Int = 22, timeout: Int = 4) -> Bool {
        Shell.run("/usr/bin/nc", ["-z", "-G", "\(timeout)", ip, "\(port)"],
                  timeout: TimeInterval(timeout + 3)).ok
    }
}

/// 让 `github.com` 的 SSH 走 ssh.github.com:443。
///
/// 为什么需要：GitHub 各边缘节点给不给 22 端口并不一致（实测 140.82.121.3 没有 22、
/// 20.205.243.166 有）。而 hosts 里的 github.com 记录同时决定 HTTPS 和 SSH 的去向，
/// 一旦选中一个没有 22 的节点，就会出现"网页通了、git push 却废了"。
/// GitHub 官方提供了 443 端口的 SSH 入口，走它就不受节点差异影响。
public enum SshConfig {
    public static let begin = "# >>> malu ssh443 >>>"
    public static let end = "# >>> end malu ssh443 >>>"

    public static var path: String { NSHomeDirectory() + "/.ssh/config" }

    public static func isEnabled() -> Bool {
        guard let s = try? String(contentsOfFile: path, encoding: .utf8) else { return false }
        return s.contains(begin)
    }

    public static func enable() throws {
        var text = (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
        if text.contains(begin) { return }
        if !text.isEmpty, !text.hasSuffix("\n") { text += "\n" }
        if !text.isEmpty { text += "\n" }
        text += """
        \(begin)
        # 由 malu 写入：22 端口不通或节点未开放 SSH 时，让 git 走 443。
        # 删除本段即可回滚（或 malu ssh --restore）。
        Host github.com
            HostName ssh.github.com
            Port 443
            User git
            ServerAliveInterval 30
        \(end)

        """
        let dir = (path as NSString).deletingLastPathComponent
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try text.write(toFile: path, atomically: true, encoding: .utf8)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)
    }

    @discardableResult
    public static func disable() throws -> Bool {
        guard var text = try? String(contentsOfFile: path, encoding: .utf8) else { return false }
        guard let b = text.range(of: begin), let e = text.range(of: end) else { return false }
        var tail = text[e.upperBound...]
        if tail.hasPrefix("\n") { tail = tail.dropFirst() }
        text = String(text[..<b.lowerBound]) + tail
        try text.write(toFile: path, atomically: true, encoding: .utf8)
        return true
    }
}

// MARK: - 体检

public struct Diagnosis {
    public var domain: String = "github.com"
    public var hostsManagedIP: String?
    public var hostsLegacyLines: [String] = []
    public var resolvedIPs: [String] = []
    public var mdnsStart: Date?
    public var hostsMod: Date?
    /// mDNSResponder 进程比 hosts 文件还老 → 改完 hosts 从来没被重读，系统仍在用启动时的解析缓存。
    public var hostsStale: Bool = false
    public var httpOK: Bool = false
    public var httpCode: Int = 0
    public var httpTotal: Double = 0
    public var httpBytes: Int = 0
    public var edgeDoH: String?
    public var gitLowSpeed: String?
    public var sshOK: Bool = false
    public var sshDetail: String = ""
    public var verdict: String = ""
    public var issues: [String] = []
    public var hints: [String] = []

    public var httpSpeed: Double { httpTotal > 0 ? Double(httpBytes) / httpTotal : 0 }

    public var httpSpeedText: String {
        guard httpTotal > 0 else { return "-" }
        if httpSpeed >= 1_048_576 { return String(format: "%.1f MB/s", httpSpeed / 1_048_576) }
        return String(format: "%.0f KB/s", httpSpeed / 1024)
    }

    public var healthy: Bool { issues.isEmpty }
}

public enum Diagnostics {
    public static let hostsPath = "/etc/hosts"

    public static func resolve(_ domain: String) -> [String] {
        let r = Shell.run("/usr/bin/dscacheutil", ["-q", "host", "-a", "name", domain], timeout: 10)
        var ips: [String] = []
        for line in r.stdout.split(separator: "\n") {
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("ip_address:") {
                let ip = t.replacingOccurrences(of: "ip_address:", with: "")
                    .trimmingCharacters(in: .whitespaces)
                if !ip.isEmpty { ips.append(ip) }
            }
        }
        return ips
    }

    public static func mDNSStart() -> Date? {
        let pidOut = Shell.run("/usr/bin/pgrep", ["-x", "mDNSResponder"]).combined
        guard let pid = pidOut.split(separator: "\n").first.map(String.init), !pid.isEmpty else { return nil }
        return parsePSDate(Shell.run("/bin/ps", ["-p", pid, "-o", "lstart="]).combined)
    }

    public static func parsePSDate(_ s: String) -> Date? {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return nil }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone.current
        f.dateFormat = "EEE MMM d HH:mm:ss yyyy"
        if let d = f.date(from: t) { return d }
        f.dateFormat = "EEE MMM  d HH:mm:ss yyyy"
        return f.date(from: t)
    }

    public static func edgeDoHMode() -> String? {
        let path = NSHomeDirectory() + "/Library/Application Support/Microsoft Edge/Local State"
        guard let data = FileManager.default.contents(atPath: path),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let doh = obj["dns_over_https"] as? [String: Any],
              let mode = doh["mode"] as? String else { return nil }
        return mode
    }

    public static func gitLowSpeed() -> String? {
        let v = Shell.run("/usr/bin/env", ["git", "config", "--global", "--get", "http.lowSpeedLimit"]).combined
        return v.isEmpty ? nil : v
    }

    /// 轻量探测：只问一句「HTTPS 现在通不通」，供菜单栏定时刷新用（不测 SSH、不读 Edge 配置）。
    public static func quickHTTPS(domain: String = "github.com", timeout: Int = 6) -> Bool {
        let r = Shell.run("/usr/bin/curl", [
            "-sS", "-o", "/dev/null",
            "--max-time", "\(timeout)", "--connect-timeout", "4",
            "-w", "code=%{http_code} size=%{size_download}",
            "https://\(domain)/",
        ], timeout: Double(timeout + 4))
        guard let line = r.stdout.split(separator: "\n").first(where: { $0.hasPrefix("code=") }) else { return false }
        var code = 0
        var size = 0
        for kv in line.split(separator: " ") {
            let p = kv.split(separator: "=", maxSplits: 1).map(String.init)
            guard p.count == 2 else { continue }
            if p[0] == "code" { code = Int(p[1]) ?? 0 }
            if p[0] == "size" { size = Int(Double(p[1]) ?? 0) }
        }
        return (200..<400).contains(code) && size > 0
    }

    public static func diagnose(domain: String = "github.com") -> Diagnosis {
        var d = Diagnosis()
        d.domain = domain

        let hosts = HostsFile()
        d.hostsManagedIP = hosts.currentManagedIP()
        d.hostsLegacyLines = hosts.existingGithubLines()
        d.resolvedIPs = resolve(domain)
        d.mdnsStart = mDNSStart()
        d.hostsMod = (try? FileManager.default.attributesOfItem(atPath: hostsPath))?[.modificationDate] as? Date
        // ps 的启动时间只精确到秒，留 3 秒容差，否则"同一秒改的"会被误判成没重读。
        if let m = d.mdnsStart, let h = d.hostsMod, h.timeIntervalSince(m) > 3 {
            d.hostsStale = true
        }

        let r = Shell.run("/usr/bin/curl", [
            "-sS", "-o", "/dev/null", "--max-time", "15", "--connect-timeout", "6",
            "-w", "code=%{http_code} total=%{time_total} size=%{size_download}",
            "https://\(domain)/",
        ], timeout: 25)
        if let line = r.stdout.split(separator: "\n").first(where: { $0.hasPrefix("code=") }) {
            for kv in line.split(separator: " ") {
                let p = kv.split(separator: "=", maxSplits: 1).map(String.init)
                guard p.count == 2 else { continue }
                switch p[0] {
                case "code": d.httpCode = Int(p[1]) ?? 0
                case "total": d.httpTotal = Double(p[1]) ?? 0
                case "size": d.httpBytes = Int(Double(p[1]) ?? 0)
                default: break
                }
            }
        }
        d.httpOK = (200..<400).contains(d.httpCode) && d.httpBytes > 0

        d.edgeDoH = edgeDoHMode()
        d.gitLowSpeed = gitLowSpeed()
        let ssh = SshProbe.check(timeout: 6)
        d.sshOK = ssh.ok
        d.sshDetail = ssh.detail

        if !d.httpOK {
            let code = d.httpCode == 0 ? "无响应" : "HTTP \(d.httpCode)"
            d.issues.append("HTTPS 打不开 \(domain)（\(code)）")
            d.hints.append(d.sshOK
                ? "22 端口是通的，别再纠结 IP：跑 `malu git --fix` 把 remote 换成 SSH。"
                : "SSH 也不通，说明当前网络整体封住了 GitHub；换网络比改 hosts 有效。")
        }
        if d.hostsStale, d.hostsManagedIP != nil {
            d.issues.append("hosts 比 mDNSResponder 进程新：改过但系统没重读，解析仍走缓存")
            d.hints.append("执行 `sudo killall -9 mDNSResponder`（-HUP 无效，必须 -9）。")
        }
        if let managed = d.hostsManagedIP, !d.resolvedIPs.isEmpty, !d.resolvedIPs.contains(managed) {
            d.issues.append("hosts 写的是 \(managed)，系统实际解析成 \(d.resolvedIPs.joined(separator: ", "))")
            d.hints.append("同样要 killall -9 mDNSResponder；浏览器内不一致就去 edge://net-internals/#dns 点 Clear host cache。")
        }
        // 托管 IP 自己还活着吗？这是"越用越慢、明明写了却打不开"的头号原因：
        // 地址早死了，mDNSResponder 照样把它发给浏览器，每次访问都先白等一轮超时。
        if !d.httpOK, let managed = d.hostsManagedIP {
            let p = Prober.probe(ip: managed, timeout: 5)
            if !p.ok {
                d.issues.append("hosts 里 malu 写的 \(managed) 已失效（443 不通：\(p.note)），留着只会让访问白等超时")
                d.hints.append("跑 `malu fix` 换一个；只想先不卡就用 `malu restore` 清掉托管段，让系统自己解析。")
            } else {
                // 更阴的一种：单独测那一刻能通，走系统路径却打不开 —— IP 在忽通忽断的劣化状态。
                // 用户感受就是"时快时慢、刚修好又坏了"，其实这个地址早该换了。
                d.issues.append("hosts 指向的 \(managed) 正在忽通忽断（单独测 \(p.speedText) 能通，实际访问却失败）")
                d.hints.append("这种 IP 已经劣化，`malu fix` 会换；不想再折腾就 `malu restore` 清掉托管段，直连系统 DNS。")
            }
        }
        // 只在真访问不通时才把"托管记录缺失"当问题：手写 hosts 且用得好，不该报警。
        if d.hostsManagedIP == nil, !d.httpOK {
            d.issues.append("hosts 里没有 malu 管理的 github.com 记录")
            d.hints.append("跑 `malu fix` 会自动测速并写入。")
        }
        if let mode = d.edgeDoH, mode != "off" {
            d.issues.append("Edge 的「安全 DNS」开着（mode=\(mode)），它会绕过 hosts 直接查公网 DNS")
            d.hints.append("edge://settings/privacy 关掉「使用安全的 DNS」。")
        }
        if d.httpOK, d.httpSpeed > 0, d.httpSpeed < 60 * 1024 {
            d.issues.append("能连但很慢（\(d.httpSpeedText)），热点抖动或该 IP 劣化")
            d.hints.append("跑 `malu speed` 看有没有更快的；`malu fix` 会直接换。")
        }
        if d.gitLowSpeed == nil {
            d.hints.append("建议设 http.lowSpeedLimit=1000/Time=30，让 git 别在 0.5KB/s 上耗 10 分钟才报错。")
        }

        // 一句话结论：先看 SSH 通不通，因为在这类网络里它决定"还能不能干活"。
        if !d.httpOK, d.sshOK {
            d.verdict = "HTTPS 到 GitHub 基本不可用，但 SSH 通畅 → 走 SSH，别再折腾 hosts"
        } else if !d.httpOK, !d.sshOK {
            d.verdict = "HTTPS 与 SSH 都不通 → 是网络整体阻断，不是 hosts"
        } else if d.sshOK, d.httpSpeed > 0, d.httpSpeed < 60 * 1024 {
            d.verdict = "HTTPS 只剩 \(d.httpSpeedText)，SSH 可用 → 日常推送走 SSH 更稳"
        } else if d.httpOK {
            d.verdict = "HTTPS 可用（\(d.httpSpeedText)）"
        }
        return d
    }
}

// MARK: - 写 hosts

public enum ApplyError: LocalizedError {
    case cancelled
    case failed(String)
    public var errorDescription: String? {
        switch self {
        case .cancelled:
            return "已取消（没输管理员密码），hosts 未改动。"
        case .failed(let msg):
            return "写入失败：\(msg)"
        }
    }
}

/// 写 hosts 必须 root。这里不让自己常驻 root，而是把整段动作写成一个脚本，
/// 用一次 osascript 管理员弹窗跑完 —— 全程只输一次密码。
public enum Applier {
    public static func write(_ content: String, label: String) throws {
        let stamp = UUID().uuidString.prefix(8)
        let tmp = NSTemporaryDirectory() + "malu-hosts-\(stamp)"
        let scriptPath = NSTemporaryDirectory() + "malu-apply-\(stamp).sh"
        try content.write(toFile: tmp, atomically: true, encoding: .utf8)

        let script = """
        #!/bin/sh
        set -e
        TS=$(date +%Y%m%d-%H%M%S)
        cp -p /etc/hosts /etc/hosts.malu.bak.$TS
        install -m 644 -o root -g wheel "\(tmp)" /etc/hosts
        killall -9 mDNSResponder 2>/dev/null || true
        dscacheutil -flushcache 2>/dev/null || true
        ls -t /etc/hosts.malu.bak.* 2>/dev/null | tail -n +21 | xargs rm -f 2>/dev/null || true
        echo "MALU_OK \(label)"
        """
        try script.write(toFile: scriptPath, atomically: true, encoding: .utf8)
        defer {
            try? FileManager.default.removeItem(atPath: tmp)
            try? FileManager.default.removeItem(atPath: scriptPath)
        }

        let r = Shell.run("/usr/bin/osascript", [
            "-e", "do shell script \"/bin/sh \(scriptPath)\" with administrator privileges",
        ], timeout: 180)

        let out = r.combined
        if out.contains("MALU_OK") { return }
        if out.contains("User canceled") || out.contains("-128") { throw ApplyError.cancelled }
        throw ApplyError.failed(out.isEmpty ? "osascript 无输出" : out)
    }

    public static func apply(ip: String,
                             domains: [String] = HostsFile.defaultDomains,
                             hosts: HostsFile = HostsFile()) throws {
        try write(try hosts.rendered(ip: ip, domains: domains), label: "apply \(ip)")
    }

    public static func restore(hosts: HostsFile = HostsFile()) throws {
        try write(try hosts.restored(), label: "restore")
    }

    /// 清掉 malu 段但不复活旧记录：当前 IP 已失效时用，避免"钉在死地址上白等超时"。
    public static func clearManaged(hosts: HostsFile = HostsFile()) throws {
        try write(try hosts.cleared(), label: "clear")
    }

    /// 写完立刻验证：系统解析有没有跟上。（不需要 root）
    public static func verify(expected ip: String,
                              domain: String = "github.com",
                              attempts: Int = 10) -> (ok: Bool, resolved: [String]) {
        var resolved: [String] = []
        for i in 0..<attempts {
            resolved = Diagnostics.resolve(domain)
            if resolved.contains(ip) { return (true, resolved) }
            if i < attempts - 1 { usleep(300_000) }
        }
        return (false, resolved)
    }
}

// MARK: - 写入后易主：热点下"测速那一秒是好的"很常见，写进去就废

public enum Fixer {
    /// 依次写入排过序的候选，写完就实测一次 HTTPS；刚写进去就失效的，自动换下一个再试。
    /// 返回最终写入的 IP，以及写完复测是否真的通。
    public static func applyBest(ranked: [ProbeResult],
                                 maxAttempts: Int = 2,
                                 log: @escaping (String) -> Void) throws -> (ip: String?, httpOK: Bool) {
        var tried = Set<String>()
        var lastWritten: String?
        for attempt in 0..<maxAttempts {
            let pick: ProbeResult?
            if attempt == 0 {
                pick = ranked.first { $0.ok && !tried.contains($0.ip) }
            } else {
                let rest = ranked.map(\.ip).filter { !tried.contains($0) }
                guard !rest.isEmpty else { return (lastWritten, false) }
                log("刚才那个节点刚写进去就失效了（热点常见）。\n复测剩下 \(rest.count) 个候选，挑一个此刻真通的…（再弹一次密码）")
                pick = Prober.probeAll(rest, timeout: 6).first { $0.ok }
            }
            guard let chosen = pick else { return (lastWritten, false) }
            tried.insert(chosen.ip)
            try Applier.apply(ip: chosen.ip)
            lastWritten = chosen.ip
            guard Applier.verify(expected: chosen.ip).ok else {
                log("\(chosen.ip) 写进去了，但系统解析没跟上")
                continue
            }
            if Diagnostics.quickHTTPS() { return (chosen.ip, true) }
            log("\(chosen.ip) 解析已生效，刚才那一测没过（热点抖动，最后以完整复核为准）")
        }
        return (lastWritten, false)
    }
}
