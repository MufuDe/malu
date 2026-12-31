import AppKit
import Foundation

/// 从 GitHub Releases 检查并安装新版。
///
/// 为什么不用 Sparkle：码路是 Swift Package 项目，没有 Xcode 工程与 Sparkle 集成；
/// 而更新源只有 GitHub Releases 一个，直接用 REST API 反而更短、依赖更少。
///
/// 安装走一次管理员授权（osascript）：/Applications 下的 App 由 install.sh 以 root 写入，
/// 普通用户直接 ditto 覆盖会失败，所以替换 App 与同步 /usr/local/bin/malu 一起提权完成。
final class Updater {

    static let shared = Updater()

    private let repo = "MufuDe/malu"
    private let lastCheckKey = "maluLastUpdateCheck"
    private let dayInterval: TimeInterval = 24 * 60 * 60
    private var isChecking = false
    private var isInstalling = false

    var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }

    struct Release {
        let version: String      // 去掉 v 前缀的纯版本号
        let tag: String
        let pageURL: String
        let assetURL: String?    // .zip 优先，其次 .dmg
        let isPrerelease: Bool
    }

    // MARK: - 入口

    /// 启动后调用：一天最多静默查一次，失败不打扰。
    func autoCheckIfDue() {
        guard autoUpdateEnabled else { return }
        if let last = UserDefaults.standard.object(forKey: lastCheckKey) as? Date,
           Date().timeIntervalSince(last) < autoUpdateInterval.seconds { return }
        check(silent: true)
    }


    /// 菜单里点「检查更新…」
    func checkManual() {
        check(silent: false)
    }

    // MARK: - 自动更新偏好

    /// 自动检查的开关与频率。键名统一 update.*；各应用 UserDefaults 相互独立，同名键不冲突。
    enum AutoInterval: String, CaseIterable {
        case daily, weekly, monthly

        var title: String {
            switch self {
            case .daily: return "每天"
            case .weekly: return "每周"
            case .monthly: return "每月"
            }
        }

        var seconds: TimeInterval {
            switch self {
            case .daily: return 24 * 60 * 60
            case .weekly: return 7 * 24 * 60 * 60
            case .monthly: return 30 * 24 * 60 * 60
            }
        }
    }

    var autoUpdateEnabled: Bool {
        get {
            let d = UserDefaults.standard
            if d.object(forKey: "update.autoEnabled") == nil { return true }
            return d.bool(forKey: "update.autoEnabled")
        }
        set { UserDefaults.standard.set(newValue, forKey: "update.autoEnabled") }
    }

    var autoUpdateInterval: AutoInterval {
        get {
            let raw = UserDefaults.standard.string(forKey: "update.autoInterval") ?? ""
            return AutoInterval(rawValue: raw) ?? .weekly
        }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "update.autoInterval") }
    }

    /// 点「更新设置…」：自动检查开关 + 频率（每天／每周／每月，默认每周）。
    func showSettings() {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "更新设置"
        alert.informativeText = "关掉自动检查后，只在你想更新时点「检查更新…」。"
        alert.addButton(withTitle: "好")
        alert.addButton(withTitle: "取消")

        let check = NSButton(checkboxWithTitle: "自动检查更新", target: nil, action: nil)
        check.state = autoUpdateEnabled ? .on : .off
        let popup = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 110, height: 26), pullsDown: false)
        popup.addItems(withTitles: AutoInterval.allCases.map(\.title))
        popup.selectItem(at: AutoInterval.allCases.firstIndex(of: autoUpdateInterval) ?? 1)
        let label = NSTextField(labelWithString: "检查频率：")
        let row = NSStackView(views: [label, popup])
        row.orientation = .horizontal
        row.spacing = 8
        let box = NSStackView(views: [check, row])
        box.orientation = .vertical
        box.alignment = .leading
        box.spacing = 10
        box.frame = NSRect(x: 0, y: 0, width: 240, height: 58)
        alert.accessoryView = box

        if alert.runModal() == .alertFirstButtonReturn {
            autoUpdateEnabled = check.state == .on
            let idx = max(0, min(popup.indexOfSelectedItem, AutoInterval.allCases.count - 1))
            autoUpdateInterval = AutoInterval.allCases[idx]
            if autoUpdateEnabled { autoCheckIfDue() }
        }
    }

    // MARK: - 检查

    private func check(silent: Bool) {
        guard !isChecking else { return }
        isChecking = true
        guard let url = URL(string: "https://api.github.com/repos/\(repo)/releases?per_page=10") else {
            isChecking = false
            return
        }
        var request = URLRequest(url: url)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.timeoutInterval = 15

        URLSession.shared.dataTask(with: request) { [weak self] data, _, error in
            guard let self else { return }
            DispatchQueue.main.async {
                self.isChecking = false
                UserDefaults.standard.set(Date(), forKey: self.lastCheckKey)

                if let error {
                    if !silent {
                        self.presentError("检查更新失败：\(error.localizedDescription)\n\n可能是这台机器现在上不了 api.github.com。可以先跑 `malu check` 看看。")
                    }
                    return
                }
                guard let data else {
                    if !silent { self.presentError("检查更新失败：没拿到返回内容。") }
                    return
                }
                guard let release = self.bestRelease(from: data) else {
                    if !silent {
                        self.presentError("GitHub 上还没有发布过版本（没有 Release）。\n\n仓库：github.com/\(self.repo)/releases\n先用源码安装：sh scripts/install.sh")
                    }
                    return
                }
                if Self.isNewer(release.version, than: self.currentVersion) {
                    self.presentUpdate(release)
                } else if !silent {
                    self.presentUpToDate(release.version)
                }
            }
        }.resume()
    }

    private func bestRelease(from data: Data) -> Release? {
        guard let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return nil }
        var best: Release?
        for item in list {
            if let draft = item["draft"] as? Bool, draft { continue }
            let pre = item["prerelease"] as? Bool ?? false
            if pre { continue }
            guard let tag = item["tag_name"] as? String else { continue }
            let version = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
            guard version.first?.isNumber == true else { continue }

            var zip: String?
            var dmg: String?
            for asset in item["assets"] as? [[String: Any]] ?? [] {
                guard let name = (asset["name"] as? String)?.lowercased(),
                      let u = asset["browser_download_url"] as? String else { continue }
                if name.hasSuffix(".zip") { zip = zip ?? u }
                if name.hasSuffix(".dmg") { dmg = dmg ?? u }
            }
            let r = Release(version: version,
                            tag: tag,
                            pageURL: item["html_url"] as? String ?? "https://github.com/\(repo)/releases",
                            assetURL: zip ?? dmg,
                            isPrerelease: pre)
            if best == nil || Self.isNewer(version, than: best!.version) { best = r }
        }
        return best
    }

    /// 数字分段比较：1.3.0 > 1.2.10 这种按段比，不比字符串。
    static func isNewer(_ a: String, than b: String) -> Bool {
        let pa = a.split(separator: ".").map { Int($0.prefix(while: { $0.isNumber })) ?? 0 }
        let pb = b.split(separator: ".").map { Int($0.prefix(while: { $0.isNumber })) ?? 0 }
        for i in 0..<max(pa.count, pb.count) {
            let x = i < pa.count ? pa[i] : 0
            let y = i < pb.count ? pb[i] : 0
            if x != y { return x > y }
        }
        return false
    }

    // MARK: - 提示

    private func presentUpdate(_ release: Release) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "码路有新版本 \(release.version)"
        alert.informativeText = "当前 \(currentVersion)，最新 \(release.version)。\n\n安装会弹一次管理员密码，用来替换 /Applications/码路.app 并同步命令行 malu。"
        alert.addButton(withTitle: release.assetURL != nil ? "下载并安装" : "打开下载页")
        alert.addButton(withTitle: "稍后")
        if alert.runModal() == .alertFirstButtonReturn {
            if let asset = release.assetURL, let url = URL(string: asset) {
                install(from: url, version: release.version)
            } else if let page = URL(string: release.pageURL) {
                NSWorkspace.shared.open(page)
            }
        }
    }

    private func presentUpToDate(_ latest: String) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "已是最新版本"
        alert.informativeText = "当前 \(currentVersion)，GitHub 上最新 \(latest)。"
        alert.addButton(withTitle: "好")
        alert.runModal()
    }

    private func presentError(_ message: String) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "检查更新没成功"
        alert.informativeText = message
        alert.addButton(withTitle: "好")
        alert.runModal()
    }

    // MARK: - 下载与安装

    private func install(from url: URL, version: String) {
        guard !isInstalling else { return }
        isInstalling = true
        let panel = ProgressPanel(title: "码路 更新")

        let task = URLSession.shared.downloadTask(with: url) { [weak self] tmp, _, error in
            guard let self else { return }
            DispatchQueue.main.async {
                if let error {
                    panel.close()
                    self.isInstalling = false
                    self.presentError("下载失败：\(error.localizedDescription)\n\n可以直接去 github.com/\(self.repo)/releases 手动下载。")
                    return
                }
                guard let tmp else {
                    panel.close()
                    self.isInstalling = false
                    self.presentError("下载失败：文件为空。")
                    return
                }
                // 把下载的临时文件搬到一个自己可控的位置，扩展名跟着 URL 走
                let ext = url.pathExtension.isEmpty ? "zip" : url.pathExtension
                let staged = FileManager.default.temporaryDirectory
                    .appendingPathComponent("malu-dl-\(UUID().uuidString).\(ext)")
                try? FileManager.default.removeItem(at: staged)
                try? FileManager.default.copyItem(at: tmp, to: staged)

                panel.update("正在安装…")
                DispatchQueue.global(qos: .userInitiated).async {
                    let outcome = Self.replace(from: staged)
                    try? FileManager.default.removeItem(at: staged)
                    DispatchQueue.main.async {
                        panel.close()
                        self.isInstalling = false
                        switch outcome {
                        case .success:
                            let done = NSAlert()
                            done.messageText = "已安装 \(version)"
                            done.informativeText = "码路会重启一次生效。"
                            done.addButton(withTitle: "立即重启")
                            done.addButton(withTitle: "稍后")
                            if done.runModal() == .alertFirstButtonReturn {
                                Self.relaunch()
                            }
                        case .failure(let message):
                            self.presentError("安装失败：\(message)\n\n可以手动下载后拖进「应用程序」。")
                        }
                    }
                }
            }
        }
        let timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { _ in
            panel.setProgress(task.progress.fractionCompleted)
        }
        task.resume()
        panel.onClose = { timer.invalidate() }
    }

    private enum InstallResult { case success; case failure(String) }

    private static func replace(from file: URL) -> InstallResult {
        let fm = FileManager.default
        let work = fm.temporaryDirectory.appendingPathComponent("malu-update-\(UUID().uuidString)")
        try? fm.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: work) }

        var appPath: String?
        var cliPath: String?
        let ext = file.pathExtension.lowercased()

        if ext == "zip" {
            let code = shell("/usr/bin/ditto", ["-x", "-k", file.path, work.path])
            guard code == 0 else { return .failure("解压失败（ditto 返回 \(code)）") }
            appPath = firstApp(in: work)?.path
            let cli = work.appendingPathComponent("malu").path
            if fm.fileExists(atPath: cli), !fm.fileExists(atPath: cli + ".app") {
                cliPath = cli
            }
        } else if ext == "dmg" {
            let mount = work.appendingPathComponent("mnt")
            try? fm.createDirectory(at: mount, withIntermediateDirectories: true)
            let code = shell("/usr/bin/hdiutil", ["attach", "-nobrowse", "-readonly", "-noverify",
                                                  "-mountpoint", mount.path, file.path])
            guard code == 0 else { return .failure("挂载 dmg 失败") }
            defer { _ = shell("/usr/bin/hdiutil", ["detach", mount.path, "-force"]) }
            appPath = firstApp(in: mount)?.path
        } else {
            return .failure("不认识的更新包格式（\(ext)）")
        }

        guard let newApp = appPath else { return .failure("更新包里没找到 .app") }

        var script = "/bin/rm -rf '/Applications/码路.app'; "
            + "/usr/bin/ditto '\(newApp)' '/Applications/码路.app'; "
            + "/usr/bin/xattr -cr '/Applications/码路.app'"
        if let cli = cliPath {
            script += "; /bin/mkdir -p /usr/local/bin; /bin/cp '\(cli)' /usr/local/bin/malu; /bin/chmod 755 /usr/local/bin/malu"
        }
        let (ok, output) = runAsAdmin(script)
        guard ok else {
            let tail = output.trimmingCharacters(in: .whitespacesAndNewlines)
            return .failure(tail.isEmpty ? "替换 /Applications/码路.app 失败（授权被取消？）" : tail)
        }
        return .success
    }

    private static func firstApp(in dir: URL) -> URL? {
        guard let en = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: nil,
                                                     options: [.skipsHiddenFiles]) else { return nil }
        for case let item as URL in en where item.pathExtension == "app" {
            return item
        }
        return nil
    }

    private static func shell(_ path: String, _ args: [String]) -> Int32 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        p.standardOutput = Pipe()
        p.standardError = Pipe()
        do { try p.run() } catch { return -1 }
        p.waitUntilExit()
        return p.terminationStatus
    }

    /// 一次管理员授权跑完整段脚本；返回 (是否成功, 输出)。
    private static func runAsAdmin(_ script: String) -> (Bool, String) {
        let escaped = script
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        let apple = "do shell script \"\(escaped)\" with administrator privileges"
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        p.arguments = ["-e", apple]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        do { try p.run() } catch { return (false, error.localizedDescription) }
        p.waitUntilExit()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        let out = String(data: data, encoding: .utf8) ?? ""
        return (p.terminationStatus == 0, out)
    }

    static func relaunch() {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        p.arguments = ["-n", Bundle.main.bundlePath]
        try? p.run()
        NSApp.terminate(nil)
    }
}

/// 下载时的小浮窗：转圈 + 进度条 + 一行状态。
final class ProgressPanel {

    private let window: NSWindow
    private let label: NSTextField
    private let bar: NSProgressIndicator
    var onClose: (() -> Void)?

    init(title: String) {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 96),
                         styleMask: [.titled], backing: .buffered, defer: false)
        w.title = title
        w.isReleasedWhenClosed = false
        w.level = .floating
        w.center()

        let spinner = NSProgressIndicator(frame: NSRect(x: 24, y: 44, width: 18, height: 18))
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.startAnimation(nil)
        w.contentView?.addSubview(spinner)

        bar = NSProgressIndicator(frame: NSRect(x: 50, y: 20, width: 226, height: 8))
        bar.style = .bar
        bar.isIndeterminate = true
        bar.controlSize = .small
        bar.startAnimation(nil)
        w.contentView?.addSubview(bar)

        label = NSTextField(labelWithString: "正在下载…")
        label.frame = NSRect(x: 50, y: 42, width: 226, height: 20)
        label.font = .systemFont(ofSize: 13)
        label.lineBreakMode = .byTruncatingMiddle
        w.contentView?.addSubview(label)

        window = w
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
    }

    func update(_ text: String) { label.stringValue = text }

    func setProgress(_ fraction: Double) {
        guard fraction > 0 else { return }
        bar.isIndeterminate = false
        bar.doubleValue = fraction * 100
        label.stringValue = String(format: "正在下载… %d%%", Int(fraction * 100))
    }

    func close() {
        onClose?()
        window.close()
    }
}
