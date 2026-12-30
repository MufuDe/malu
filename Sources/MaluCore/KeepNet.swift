import Foundation
import CoreGraphics

// MARK: - 熄屏不断网
//
// 屏幕照常熄，系统别睡，于是网络一直在。
//
// 机制上只有一个东西是真的：一个 `caffeinate -i` 子进程握着
// `PreventUserIdleSystemSleep`。它死，assertion 就没了，不需要任何清理逻辑。
// 元数据只是给人看和兜底用的，**状态判定永远以 `pmset -g assertions` 为准**——
// 用户可能在活动监视器里把它杀掉，pid 文件会撒谎，系统不会。

public enum KeepNetMode: String {
    case once       // 本次：屏幕再次亮起即释放
    case always     // 常驻：登录后一直持有
}

public struct KeepNetMeta: Codable {
    public var mode: String          // "once" / "always"
    public var pid: Int32?
    public var startedAt: Date
    public var expiresAt: Date?
    public var owner: String         // "cli" / "app"
    /// disablesleep 是不是这次开的。合盖模式的还原要密码，可能暂时还挂着。
    public var clamshell: Bool
}

public struct KeepNetStatus {
    public let holding: Bool
    public let meta: KeepNetMeta?
    public let clamshell: Bool          // 系统当前真的 disablesleep=1
    public let agentLoaded: Bool        // 常驻的 LaunchAgent 是否装着
    public let batteryPowered: Bool
    public let displaysleepBattery: Int
    public let displaysleepAC: Int
    public let sleepIdle: Int

    public var mode: KeepNetMode? { meta.flatMap { KeepNetMode(rawValue: $0.mode) } }
    /// 合盖模式开着、但这次的 assertion 已经收了 —— 需要一个密码才能收尾。
    public var clamshellPending: Bool { clamshell && !holding }

    public var remaining: TimeInterval? {
        guard holding, let t = meta?.expiresAt else { return nil }
        return max(0, t.timeIntervalSinceNow)
    }
}

public enum KeepNetError: Error, LocalizedError {
    case assertionNotGranted
    case cancelled
    case failed(String)

    public var errorDescription: String? {
        switch self {
        case .assertionNotGranted: return "caffeinate 起来了，但系统没有给出防休眠 assertion（可能被其它策略拦了）"
        case .cancelled: return "已取消（没有输入管理员密码）"
        case .failed(let s): return s
        }
    }
}

public enum KeepNet {
    static let caffeinate = "/usr/bin/caffeinate"
    static let pmset = "/usr/bin/pmset"
    public static let agentLabel = "com.mufude.malu.keepnet"

    public static var configDir: String { NSHomeDirectory() + "/.config/malu" }
    public static var metaPath: String { configDir + "/keepnet.json" }
    public static var agentPath: String { NSHomeDirectory() + "/Library/LaunchAgents/\(agentLabel).plist" }

    /// 兜底时长：不开 `--for` 时按这个算（12 小时——防「一整天没熄屏，assertion 挂一天」）
    public static let defaultHours: Double = 12

    // MARK: 读系统

    /// 唯一可信来源：系统现在是否真有一个 caffeinate 替我们握着 assertion。
    public static func isHolding() -> Bool { !holdingPIDs().isEmpty }

    /// 顺手把 pid 拿回来，`off` 时按 pid 精确收，收不干净再按进程名兜底。
    public static func holdingPIDs() -> [Int32] {
        let r = Shell.run(pmset, ["-g", "assertions"], timeout: 10)
        guard r.ok else { return [] }
        var pids: [Int32] = []
        for line in r.stdout.components(separatedBy: .newlines)
        where line.contains("(caffeinate)") && line.contains("PreventUserIdleSystemSleep") {
            // 形如： pid 8201(caffeinate): [0x...] 00:05:52 PreventUserIdleSystemSleep named: "caffeinate command-line tool"
            if let range = line.range(of: #"pid (\d+)\("#, options: .regularExpression) {
                let digits = line[range].dropFirst(4).dropLast(1)
                if let pid = Int32(digits) { pids.append(pid) }
            }
        }
        return pids
    }

    /// 本工具自己起的「本次」进程：命令行带 `-i -t`，到期会自己退出。
    /// 认这个是为了区分「码路开的」和「别处/用户自己 caffeinate 开的」——
    /// 后者的 expiry 我们管不了，不能谎报还剩多久。
    public static func oncePIDs() -> [Int32] {
        holdingPIDs().filter { processArgs($0).contains("caffeinate") && processArgs($0).contains("-i -t") }
    }

    public static func processArgs(_ pid: Int32) -> String {
        Shell.run("/bin/ps", ["-p", "\(pid)", "-o", "args="], timeout: 5).combined
    }

    public static func clamshellOn() -> Bool {
        let r = Shell.run(pmset, ["-g"], timeout: 10)
        return r.stdout.components(separatedBy: .newlines)
            .contains { $0.contains("disablesleep") && $0.contains("1") }
    }

    public static func batteryPowered() -> Bool {
        Shell.run(pmset, ["-g", "batt"], timeout: 10).stdout.contains("Battery Power")
    }

    public static func agentLoaded() -> Bool {
        FileManager.default.fileExists(atPath: agentPath)
            && Shell.run("/bin/launchctl", ["print", "gui/\(getuid())/\(agentLabel)"], timeout: 10).ok
    }

    /// 电源策略里的两个数：一是"关了保网之后多久会睡"，二是"屏幕多久熄"。
    public static func powerSettings() -> (batterySleep: Int, acSleep: Int,
                                           batteryDisplay: Int, acDisplay: Int) {
        let r = Shell.run(pmset, ["-g", "custom"], timeout: 10)
        var bat = (sleep: 1, display: 2), ac = (sleep: 1, display: 10)
        var section = ""
        for line in r.stdout.components(separatedBy: .newlines) {
            if line.hasPrefix("Battery Power") { section = "bat"; continue }
            if line.hasPrefix("AC Power") { section = "ac"; continue }
            let parts = line.split(separator: " ", omittingEmptySubsequences: true)
            guard parts.count >= 2, let v = Int(parts[1]) else { continue }
            if parts[0] == "sleep" {
                if section == "bat" { bat.sleep = v } else if section == "ac" { ac.sleep = v }
            }
            if parts[0] == "displaysleep" {
                if section == "bat" { bat.display = v } else if section == "ac" { ac.display = v }
            }
        }
        // `pmset -g custom` 在某些版本上不分段输出，退回用全局值
        if section.isEmpty {
            let g = Shell.run(pmset, ["-g"], timeout: 10)
            for line in g.stdout.components(separatedBy: .newlines) {
                let parts = line.split(separator: " ", omittingEmptySubsequences: true)
                guard parts.count >= 2, let v = Int(parts[1]) else { continue }
                if parts[0] == "sleep" { bat.sleep = v; ac.sleep = v }
                if parts[0] == "displaysleep" { bat.display = v; ac.display = v }
            }
        }
        return (bat.sleep, ac.sleep, bat.display, ac.display)
    }

    // MARK: 读元数据

    public static func meta() -> KeepNetMeta? {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: metaPath)) else { return nil }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return try? dec.decode(KeepNetMeta.self, from: data)
    }

    static func writeMeta(_ m: KeepNetMeta) {
        try? FileManager.default.createDirectory(atPath: configDir, withIntermediateDirectories: true)
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let d = try? enc.encode(m) { try? d.write(to: URL(fileURLWithPath: metaPath)) }
    }

    static func removeMeta() { try? FileManager.default.removeItem(atPath: metaPath) }

    public static func status() -> KeepNetStatus {
        let p = powerSettings()
        let onBattery = batteryPowered()
        let s = KeepNetStatus(holding: isHolding(),
                              meta: meta(),
                              clamshell: clamshellOn(),
                              agentLoaded: agentLoaded(),
                              batteryPowered: onBattery,
                              displaysleepBattery: p.batteryDisplay,
                              displaysleepAC: p.acDisplay,
                              sleepIdle: onBattery ? p.batterySleep : p.acSleep)
        // 本次模式到点自行退出、或被人在活动监视器里杀掉之后，元数据就是垃圾了。
        // 顺手清掉：下次开是干净的，不会拿着旧 pid 去 kill 别人的进程。
        if !s.holding, !s.clamshell, s.meta?.mode == KeepNetMode.once.rawValue {
            removeMeta()
        }
        return s
    }

    // MARK: 开

    @discardableResult
    public static func start(mode: KeepNetMode,
                             hours: Double = KeepNet.defaultHours,
                             clamshell: Bool = false,
                             owner: String = "cli") throws -> KeepNetStatus {

        // 幂等，但只对"自己起的那一个"幂等：已经有一个 `caffeinate -i -t` 就不再起第二个，
        // 免得一堆进程互相叠加、off 时漏杀。别处启动的 caffeinate 不冒充我们的。
        switch mode {
        case .always:
            if !agentLoaded() { try installAgent() }
        case .once:
            if oncePIDs().isEmpty { try spawn(seconds: Int(hours * 3600)) }
        }

        // 起了不等于系统给了 assertion —— 验一遍再往下走
        guard waitHolding() else {
            if mode == .always { stopAgent() }
            throw KeepNetError.assertionNotGranted
        }

        if clamshell && !clamshellOn() {
            try setClamshell(true)
        }

        let mine = oncePIDs()
        let meta = KeepNetMeta(mode: mode.rawValue,
                               pid: mine.last ?? holdingPIDs().last,
                               startedAt: Date(),
                               expiresAt: mode == .once ? Date().addingTimeInterval(hours * 3600) : nil,
                               owner: owner,
                               clamshell: clamshell || clamshellOn())
        writeMeta(meta)
        return status()
    }

    static func spawn(seconds: Int) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: caffeinate)
        // -i：只阻止"空闲系统睡眠"。不要 -d（那会连屏幕都不让熄），不要 -s（仅电源下有效）
        p.arguments = seconds > 0 ? ["-i", "-t", "\(seconds)"] : ["-i"]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try p.run()
    }

    static func waitHolding(timeout: TimeInterval = 3) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if isHolding() { return true }
            usleep(150_000)
        }
        return false
    }

    // MARK: 常驻模式

    static func agentPlist() -> String {
        """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>Label</key>
            <string>\(agentLabel)</string>
            <key>ProgramArguments</key>
            <array>
                <string>\(caffeinate)</string>
                <string>-i</string>
            </array>
            <key>RunAtLoad</key>
            <true/>
            <key>KeepAlive</key>
            <true/>
            <key>ProcessType</key>
            <string>Background</string>
        </dict>
        </plist>
        """
    }

    static func installAgent() throws {
        try FileManager.default.createDirectory(
            atPath: NSHomeDirectory() + "/Library/LaunchAgents", withIntermediateDirectories: true)
        try agentPlist().write(toFile: agentPath, atomically: true, encoding: .utf8)
        // 先 bootout 再 bootstrap：只写文件不装载，状态是"装着但没跑"，最难排查
        Shell.run("/bin/launchctl", ["bootout", "gui/\(getuid())/\(agentLabel)"], timeout: 10)
        let r = Shell.run("/bin/launchctl", ["bootstrap", "gui/\(getuid())", agentPath], timeout: 15)
        if !r.ok {
            throw KeepNetError.failed("常驻服务装载失败：\(r.combined)")
        }
    }

    static func stopAgent() {
        Shell.run("/bin/launchctl", ["bootout", "gui/\(getuid())/\(agentLabel)"], timeout: 10)
        try? FileManager.default.removeItem(atPath: agentPath)
    }

    // MARK: 关
    //
    // root: false 用在"屏幕亮起自动收"和 App 退出这两条非用户路径上——不能弹密码。
    // 合盖模式收不掉时保留元数据，状态里明确报"待还原"，绝不悄悄留成永久配置。
    //
    // 注意信号：caffeinate **不吃 SIGTERM / SIGINT**（2026-12-30 实测，两种都发过、
    // 进程照样在跑），只有 SIGKILL 能收。这里踩过一次，别改回去。
    //
    // 也不默认杀"别处起的" caffeinate：可能是用户自己在跑 `caffeinate -i make`。
    // 留着、如实报出来，要不要一并收掉由 `--force` 说了算。

    @discardableResult
    public static func stop(root: Bool = true, force: Bool = false) -> (status: KeepNetStatus, foreign: [Int32]) {
        let m = meta()
        if let pid = m?.pid { kill(pid, SIGKILL) }
        // 我们自己起的「本次」进程：命令行带 -i -t，不碰别的
        Shell.run("/usr/bin/pkill", ["-9", "-f", "\(caffeinate) -i -t"], timeout: 10)
        stopAgent()
        if force, isHolding() {
            Shell.run("/usr/bin/pkill", ["-9", "-x", "caffeinate"], timeout: 10)
        }
        // bootout 已经收掉常驻那个，此刻还握着 assertion 的都是别处起的
        let foreign = isHolding() ? holdingPIDs() : []

        let clamshell = clamshellOn()
        var pending = false
        if clamshell {
            if root {
                do { try setClamshell(false) }
                catch { pending = true }
            } else {
                pending = true
            }
        }
        if pending, let m {
            // 只留下"还欠一次密码"的痕迹，其余字段清干净
            writeMeta(KeepNetMeta(mode: m.mode, pid: nil, startedAt: m.startedAt,
                                  expiresAt: m.expiresAt, owner: m.owner, clamshell: true))
        } else {
            removeMeta()
        }
        return (status(), foreign)
    }

    static func setClamshell(_ on: Bool) throws {
        let stamp = UUID().uuidString.prefix(8)
        let path = NSTemporaryDirectory() + "malu-keepnet-\(stamp).sh"
        let script = """
        #!/bin/sh
        set -e
        \(pmset) -a disablesleep \(on ? 1 : 0)
        echo "MALU_KEEP_OK"
        """
        try script.write(toFile: path, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(atPath: path) }

        let r = Shell.run("/usr/bin/osascript", [
            "-e", "do shell script \"/bin/sh \(path)\" with administrator privileges",
        ], timeout: 180)
        let out = r.combined
        if out.contains("MALU_KEEP_OK") { return }
        if out.contains("User canceled") || out.contains("-128") { throw KeepNetError.cancelled }
        throw KeepNetError.failed("改合盖策略失败：\(out.isEmpty ? "osascript 无输出" : out)")
    }

    // MARK: 给人看的一行

    public static func clock(_ d: Date) -> String {
        let f = DateFormatter(); f.dateFormat = "HH:mm"; return f.string(from: d)
    }

    public static func durationText(_ t: TimeInterval) -> String {
        let s = Int(t)
        let h = s / 3600, m = (s % 3600) / 60
        if h > 0 { return "\(h)h\(String(format: "%02d", m))m" }
        return "\(max(1, m))m"
    }

    /// 体检和命令行共用的完整一句话。
    public static func summaryLine() -> String {
        let s = status()
        if s.holding {
            var bits = ["保持中"]
            if let m = s.meta {
                bits.append(m.mode == "always" ? "常驻" : "本次")
                bits.append("起于 \(clock(m.startedAt))")
                if let r = s.remaining { bits.append("剩 \(durationText(r))") }
                if m.mode == "once" { bits.append("屏幕亮起后自动撤") }
            } else {
                // 系统里确实有不睡的 caffeinate，但不是码路起的：不冒充、不给假的到期时间
                bits.append("外部 caffeinate（不是码路启动的）")
            }
            var tail = "系统不休眠，屏幕 \(s.displaysleepAC) 分钟熄（电池 \(s.displaysleepBattery) 分钟）"
            if s.clamshell { tail = "合盖也不睡，" + tail }
            return "\(bits.joined(separator: " · ")) · \(tail)"
        }
        if s.clamshellPending {
            return "关（合盖模式仍开着，需要一次密码才能还原：malu keepnet off）"
        }
        if s.agentLoaded {
            return "关 · 常驻服务装着头但没在跑（malu keepnet off 清掉它）"
        }
        let sleepy = s.sleepIdle > 0 ? "屏幕熄灭后 \(s.sleepIdle) 分钟休眠（网络将断开）" : "不会自动休眠"
        return "关 · 系统会在\(sleepy)"
    }

    /// 菜单栏弹窗里的副标题，尽量一句说完。
    public static func shortLine() -> String {
        let s = status()
        if s.holding {
            if let r = s.remaining {
                return "保持中 · " + (CGDisplayIsAsleep(CGMainDisplayID()) != 0 ? "屏幕已熄，网络在线" : "屏幕亮起后自动撤")
                    + " · 剩 \(durationText(r))"
            }
            return "保持中 · " + (s.mode == .always ? "常驻" : "屏幕亮起后自动撤")
        }
        if s.clamshellPending { return "合盖模式仍开着，需一次密码还原" }
        return "关 · 屏幕熄灭后 \(s.sleepIdle) 分钟休眠，网络会断"
    }

    /// 电池下的续航提醒，只在真的开着时才说。
    public static func batteryHint() -> String? {
        let s = status()
        guard s.holding, s.batteryPowered else { return nil }
        return "电池供电中，熄屏保网开着，续航会明显变短"
    }
}
