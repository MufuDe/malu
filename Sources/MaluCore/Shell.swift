import Foundation

public struct ShellResult {
    public let status: Int32
    public let stdout: String
    public let stderr: String
    public let timedOut: Bool

    public var ok: Bool { status == 0 && !timedOut }
    public var combined: String { (stdout + stderr).trimmingCharacters(in: .whitespacesAndNewlines) }
}

public enum Shell {
    /// 固定英文 locale 跑命令，保证 dscacheutil / ps 的输出可以稳定解析。
    @discardableResult
    public static func run(_ path: String,
                           _ args: [String],
                           timeout: TimeInterval = 30) -> ShellResult {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        var env = ProcessInfo.processInfo.environment
        env["LC_ALL"] = "en_US.UTF-8"
        env["LANG"] = "en_US.UTF-8"
        p.environment = env

        do { try p.run() } catch {
            return ShellResult(status: -1, stdout: "",
                               stderr: "无法启动 \(path): \(error.localizedDescription)",
                               timedOut: false)
        }

        let deadline = Date().addingTimeInterval(timeout)
        while p.isRunning && Date() < deadline { usleep(40_000) }
        var timedOut = false
        if p.isRunning {
            timedOut = true
            p.terminate()
            usleep(300_000)
            if p.isRunning { kill(p.processIdentifier, SIGKILL) }
        }
        let o = String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        let e = String(data: err.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        p.waitUntilExit()
        return ShellResult(status: p.terminationStatus, stdout: o, stderr: e, timedOut: timedOut)
    }
}
