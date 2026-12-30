import Foundation

public struct ProbeResult: Identifiable {
    public var id: String { ip }
    public let ip: String
    public let ok: Bool
    public let httpCode: Int
    public let connect: Double
    public let tls: Double
    public let ttfb: Double
    public let total: Double
    public let bytes: Int
    public let note: String

    /// 单连接吞吐（字节/秒）。手机热点是"每连接"限速，这个比总耗时更接近真实下载感受。
    public var speed: Double { total > 0 ? Double(bytes) / total : 0 }

    public var speedText: String {
        if speed >= 1_048_576 { return String(format: "%.1f MB/s", speed / 1_048_576) }
        return String(format: "%.0f KB/s", speed / 1024)
    }

    public var latencyText: String { String(format: "%.0f ms", connect * 1000) }
}

public enum Prober {
    /// 用 `--resolve` 把域名钉到指定 IP 上测，绕开系统解析：
    /// 测的是"这个 IP 本身行不行"，而不是"当前 hosts 行不行"。
    public static func probe(ip: String,
                             domain: String = "github.com",
                             timeout: TimeInterval = 10) -> ProbeResult {
        let fmt = "malu_metrics code=%{http_code} connect=%{time_connect} tls=%{time_appconnect} "
            + "ttfb=%{time_starttransfer} total=%{time_total} size=%{size_download}"
        let r = Shell.run("/usr/bin/curl", [
            "-sS", "-o", "/dev/null",
            "--resolve", "\(domain):443:\(ip)",
            "--max-time", String(format: "%.0f", timeout),
            "--connect-timeout", "5",
            "-w", fmt,
            "https://\(domain)/",
        ], timeout: timeout + 5)

        var code = 0, bytes = 0
        var connect = 0.0, tls = 0.0, ttfb = 0.0, total = 0.0
        var note = ""

        if let line = r.stdout.split(separator: "\n").first(where: { $0.hasPrefix("malu_metrics") }) {
            for field in line.split(separator: " ").dropFirst() {
                let kv = field.split(separator: "=", maxSplits: 1).map(String.init)
                guard kv.count == 2 else { continue }
                let v = kv[1]
                switch kv[0] {
                case "code": code = Int(v) ?? 0
                case "connect": connect = Double(v) ?? 0
                case "tls": tls = Double(v) ?? 0
                case "ttfb": ttfb = Double(v) ?? 0
                case "total": total = Double(v) ?? 0
                case "size": bytes = Int(Double(v) ?? 0)
                default: break
                }
            }
        }

        if r.timedOut {
            note = bytes > 0 ? "超时，只收到 \(bytes) 字节" : "超时"
        } else if code == 0 {
            // 只看 stderr：stdout 里是 -w 的 metrics 行，混进来会把提示弄脏
            let err = r.stderr
            if err.contains("(35)") || err.contains("SSL") || err.contains("TLS") {
                note = "TLS 握手被中断"
            } else if err.contains("Timeout was reached") {
                note = "连接超时"
            } else if err.contains("timed out") {
                note = "连接超时"
            } else if err.contains("refused") {
                note = "连接被拒绝"
            } else if err.contains("Could not resolve") {
                note = "域名解析失败"
            } else if err.isEmpty {
                note = "无响应"
            } else {
                note = err.split(separator: "\n").last.map(String.init) ?? "失败"
            }
        } else if bytes == 0 {
            note = "HTTP \(code) 但响应为空（被截断）"
        }

        let ok = (200..<400).contains(code) && bytes > 0
        return ProbeResult(ip: ip, ok: ok, httpCode: code, connect: connect,
                           tls: tls, ttfb: ttfb, total: total, bytes: bytes, note: note)
    }

    /// 串行测完所有候选，按「能用 → 吞吐 → 延迟」排序。
    /// 必须串行：热点带宽被并发摊薄，并发测出来的排名是假的。
    public static func probeAll(_ ips: [String],
                                domain: String = "github.com",
                                timeout: TimeInterval = 10,
                                progress: ((ProbeResult) -> Void)? = nil) -> [ProbeResult] {
        var results: [ProbeResult] = []
        for ip in ips {
            let r = probe(ip: ip, domain: domain, timeout: timeout)
            results.append(r)
            progress?(r)
        }
        return results.sorted { a, b in
            if a.ok != b.ok { return a.ok }
            if abs(a.speed - b.speed) > 32 * 1024 { return a.speed > b.speed }
            return a.connect < b.connect
        }
    }
}

public enum Candidates {
    /// 内置候选池：都是历史上实测过的 github.com 地址，顺序不代表优先级（每次都会重测）。
    public static let builtin: [String] = [
        "20.205.243.166",   // 亚太
        "20.27.177.113",    // 日本东京
        "20.200.245.247",   // 韩国首尔
        "20.6.7.17",
        "57.155.223.240",
        "20.172.24.160",
        "140.82.114.3",     // 美国弗吉尼亚
        "140.82.121.3",     // 德国
        "140.82.121.4",
        "140.82.113.3",
    ]

    public static var userFile: String {
        NSHomeDirectory() + "/.config/malu/candidates.txt"
    }

    /// 内置 + 用户自定义（一行一个 IP，# 开头是注释）。
    public static func all() -> [String] {
        var list = builtin
        if let text = try? String(contentsOfFile: userFile, encoding: .utf8) {
            for line in text.split(separator: "\n") {
                let t = line.trimmingCharacters(in: .whitespaces)
                if t.isEmpty || t.hasPrefix("#") { continue }
                let ip = t.split(separator: " ").first.map(String.init) ?? t
                if ip.split(separator: ".").count == 4 { list.append(ip) }
            }
        }
        var seen = Set<String>()
        return list.filter { seen.insert($0).inserted }
    }
}
