import Foundation

/// /etc/hosts 的读写：只碰自己管辖的那一段。
public struct HostsFile {
    public static let beginMarker = "# >>> malu managed >>>"
    public static let endMarker = "# >>> end malu >>>"
    /// 默认只接管 github.com。
    /// 不接管 raw.githubusercontent.com 之类：那类域名在不少网络里是 TLS/SNI 层被断（curl 退出码 35），
    /// 写 hosts 也没用，强行写进去只会让人误以为"已经修好"。
    public static let defaultDomains = ["github.com"]
    public static let disabledPrefix = "# [malu 已停用] "

    public let path: String
    public init(path: String = "/etc/hosts") { self.path = path }

    public func readLines() throws -> [String] {
        let s = try String(contentsOfFile: path, encoding: .utf8)
        var lines = s.components(separatedBy: "\n")
        if lines.last == "" { lines.removeLast() }
        return lines
    }

    /// 当前 malu 段里写的 IP，没有就是 nil。
    public func currentManagedIP() -> String? {
        guard let lines = try? readLines() else { return nil }
        guard let b = lines.firstIndex(of: Self.beginMarker),
              let e = lines.firstIndex(of: Self.endMarker), b < e else { return nil }
        for line in lines[(b + 1)..<e] {
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.isEmpty || t.hasPrefix("#") { continue }
            let tk = tokens(of: t)
            if tk.count >= 2, isIPv4(tk[0]) { return tk[0] }
        }
        return nil
    }

    /// 是否已经有一行（非 malu 段）把 github.com 指到某个 IP。
    public func existingGithubLines(domains: [String] = HostsFile.defaultDomains) -> [String] {
        guard let lines = try? readLines() else { return [] }
        let wanted = Set(domains.map { $0.lowercased() })
        return lines.filter { line in
            let t = line.trimmingCharacters(in: .whitespaces)
            guard !t.isEmpty, !t.hasPrefix("#") else { return false }
            let tk = tokens(of: t)
            guard tk.count >= 2 else { return false }
            return tk.dropFirst().contains { wanted.contains($0.lowercased()) }
        }
    }

    /// 生成新的 hosts 全文。
    ///
    /// 两个刻意的设计：
    /// 1. 旧的 `1.2.3.4 github.com` 行会被**注释掉**而不是留着。两个 github.com 条目里
    ///    macOS 认第一条，留着等于我们这条白写 —— 这是"改了没反应"最常见的真凶。
    /// 2. 绝不给 github.com 写 `::1`。加一条 IPv6 屏蔽会让 mDNSResponder 忽略整条 hosts 记录、
    ///    退回公网 DNS，表现就是 hosts 明明写对了却不生效（raw 系列相反，那条必须留）。
    public func rendered(ip: String, domains: [String] = HostsFile.defaultDomains) throws -> String {
        var lines = try readLines()

        if let b = lines.firstIndex(of: Self.beginMarker),
           let e = lines.firstIndex(of: Self.endMarker), b <= e {
            lines.removeSubrange(b...e)
        }

        let wanted = Set(domains.map { $0.lowercased() })
        var out: [String] = []
        for line in lines {
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.isEmpty || t.hasPrefix("#") {
                out.append(line)
                continue
            }
            let tk = tokens(of: t)
            if tk.count >= 2 {
                let names = tk.dropFirst().map { $0.lowercased() }
                if names.contains(where: { wanted.contains($0) }) {
                    out.append(Self.disabledPrefix + line)
                    continue
                }
            }
            out.append(line)
        }

        while out.last?.trimmingCharacters(in: .whitespaces).isEmpty == true { out.removeLast() }
        out.append("")
        out.append(contentsOf: [
            Self.beginMarker,
            "# 由 malu 维护。整段删掉即可回滚；旧内容在 /etc/hosts.malu.bak.* 里。",
            "# 改完 hosts 必须重启 mDNSResponder（killall -9），仅 -HUP 不行。",
            "\(ip)\t\(domains.joined(separator: " "))",
            Self.endMarker,
        ])
        return out.joined(separator: "\n") + "\n"
    }

    /// 只删掉 malu 段，**不**恢复被停用的旧行。
    ///
    /// 用于「这个 IP 已经失效了，留着它只会让访问白等超时」的场景：
    /// 恢复旧行（restored）会把当年那条手写记录放回来，等于又把死 IP 钉上；
    /// 而完全不动又会让 mDNSResponder 继续解析到死地址。所以走"清空但不复活"。
    public func cleared() throws -> String {
        var lines = try readLines()
        if let b = lines.firstIndex(of: Self.beginMarker),
           let e = lines.firstIndex(of: Self.endMarker), b <= e {
            lines.removeSubrange(b...e)
        }
        while lines.last?.trimmingCharacters(in: .whitespaces).isEmpty == true { lines.removeLast() }
        return lines.joined(separator: "\n") + "\n"
    }

    /// 去掉 malu 段，并把被停用的旧行恢复。
    public func restored() throws -> String {
        var lines = try readLines()
        if let b = lines.firstIndex(of: Self.beginMarker),
           let e = lines.firstIndex(of: Self.endMarker), b <= e {
            lines.removeSubrange(b...e)
        }
        var out: [String] = []
        for line in lines {
            if line.hasPrefix(Self.disabledPrefix) {
                out.append(String(line.dropFirst(Self.disabledPrefix.count)))
            } else {
                out.append(line)
            }
        }
        while out.last?.trimmingCharacters(in: .whitespaces).isEmpty == true { out.removeLast() }
        return out.joined(separator: "\n") + "\n"
    }

    private func tokens(of line: String) -> [String] {
        line.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
    }

    private func isIPv4(_ s: String) -> Bool {
        let parts = s.split(separator: ".")
        guard parts.count == 4 else { return false }
        return parts.allSatisfy { Int($0).map { (0...255).contains($0) } ?? false }
    }
}
