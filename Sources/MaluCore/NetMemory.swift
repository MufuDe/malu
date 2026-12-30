import Foundation

/// 一条网 + 一台机器的"体检结论"。
///
/// 为什么需要它：同一台机器在不同网络下，GitHub 的表现可以完全相反 ——
/// 家里 Wi-Fi 挑个近节点就快，手机热点或某些宽带上 443 是被整段掐掉的，
/// 这时候再花两分钟把 10 个候选全测一遍，结论永远是"全都不通"。
/// 把结论按"网络指纹"记下来，同一条网在有效期内直接给方向，省掉那两分钟和一次管理员密码。
public struct NetLesson: Codable {
    /// 网络指纹：类型 + 网关 + /24 网段 + SSID，换网就变。
    public var fingerprint: String = ""
    public var label: String = ""
    public var measuredAt: Date = Date()
    /// ok443 = 至少一个 IP 的 443 能用；block443 = 443 全断但 SSH 可走；blocked = 两样都不通
    public var verdict: String = "ok443"
    public var bestIP: String?
    public var usableIPs: [String] = []
    public var note: String = ""

    public var isUsable: Bool { verdict == "ok443" }

    // Codable 会接管 init(from:)，memberwise init 默认是 internal —— 跨 target 用不了，必须显式给 public。
    public init() {}

    public init(fingerprint: String, label: String, measuredAt: Date = Date(),
                verdict: String, bestIP: String? = nil,
                usableIPs: [String] = [], note: String = "") {
        self.fingerprint = fingerprint
        self.label = label
        self.measuredAt = measuredAt
        self.verdict = verdict
        self.bestIP = bestIP
        self.usableIPs = usableIPs
        self.note = note
    }
}

public enum NetMemory {
    /// 结论的有效期。太短会反复测（浪费），太长会拿旧结论误导 —— 45 分钟折中。
    public static let freshMinutes: Double = 45

    public static var fileURL: URL {
        URL(fileURLWithPath: NSHomeDirectory() + "/.config/malu/network-lessons.json")
    }

    public static func fingerprint(_ p: NetworkProfile) -> String {
        var seg = p.localIP.split(separator: ".").dropLast().joined(separator: ".")
        if seg.isEmpty { seg = "-" }
        return [p.kind.rawValue, p.gateway, seg, p.ssid].joined(separator: "|")
    }

    public static func load() -> [NetLesson] {
        guard let data = try? Data(contentsOf: fileURL) else { return [] }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return (try? dec.decode([NetLesson].self, from: data)) ?? []
    }

    public static func save(_ lessons: [NetLesson]) {
        let dir = fileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        // 只留最近 20 条：换过的咖啡馆 Wi-Fi 没必要永久占着。
        guard let data = try? enc.encode(Array(lessons.suffix(20))) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }

    /// 取当前网络的结论；freshOnly 为 true 时超过有效期就当没有。
    public static func lesson(for p: NetworkProfile, freshOnly: Bool = true) -> NetLesson? {
        let fp = fingerprint(p)
        guard let l = load().last(where: { $0.fingerprint == fp }) else { return nil }
        if freshOnly, Date().timeIntervalSince(l.measuredAt) > freshMinutes * 60 { return nil }
        return l
    }

    public static func record(_ lesson: NetLesson) {
        var all = load().filter { $0.fingerprint != lesson.fingerprint }
        all.append(lesson)
        save(all)
    }

    public static func describe(_ l: NetLesson) -> String {
        let df = DateFormatter()
        df.dateFormat = "MM-dd HH:mm"
        return "\(df.string(from: l.measuredAt)) 在这条网上实测：\(l.note)"
    }

    public static var verdictText: [String: String] {
        ["ok443": "443 有可用节点", "block443": "443 全断（SSH 可走）", "blocked": "443 与 SSH 都不通"]
    }
}
