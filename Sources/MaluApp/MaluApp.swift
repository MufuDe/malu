import SwiftUI
import AppKit
import Combine
import CoreGraphics
import MaluCore

// MARK: - 状态

final class StatusStore: ObservableObject {
    @Published var statusLine: String = "未检查"
    @Published var detail: String = ""
    @Published var busy: Bool = false
    @Published var healthy: Bool? = nil
    @Published var networkLine: String = ""

    // 熄屏保网
    @Published var keepNetOn: Bool = false
    @Published var keepNetLine: String = "熄屏保网：读取中…"
    @Published var keepNetWarn: Bool = false
    private var screenWasAsleep = false
    /// 本次开关打开后，有没有真的见过「屏幕是熄的」。没有就不收——
    /// 否则在刚被唤醒的那一刻点开关，会被一个在途的唤醒事件立刻收掉，看着像坏了。
    private var sawScreenAsleep = false

    private let queue = DispatchQueue(label: "malu.work", qos: .userInitiated)

    func runCheck() {
        guard !busy else { return }
        busy = true
        statusLine = "检查中…"
        detail = ""
        queue.async {
            let np = NetworkProfile.detect()
            let d = Diagnostics.diagnose()
            var lines: [String] = []
            lines.append("网络: " + np.summary
                         + (np.captivePortal ? " · 有门户" : "")
                         + (np.vpnActive ? " · VPN 接管中" : "")
                         + (np.proxied ? " · 代理开着" : ""))
            lines.append("解析: " + (d.resolvedIPs.isEmpty ? "失败" : d.resolvedIPs.joined(separator: ", ")))
            lines.append("速度: " + (d.httpOK ? d.httpSpeedText : "打不开"))
            lines.append("SSH : " + (d.sshOK ? "通（\(d.sshDetail)）" : "不通"))
            if SshConfig.isEnabled() { lines.append("SSH 443 通道: 已启用") }
            if d.hostsStale { lines.append("⚠︎ hosts 未被系统重读") }
            if let e = d.edgeDoH, e != "off" { lines.append("⚠︎ Edge 安全 DNS 开着") }
            for i in d.issues { lines.append("· " + i) }
            DispatchQueue.main.async {
                self.busy = false
                self.networkLine = np.summary
                self.healthy = d.healthy
                self.statusLine = d.healthy ? "正常" : "\(d.issues.count) 个问题"
                self.detail = lines.joined(separator: "\n")
            }
        }
    }

    func runFix() {
        guard !busy else { return }
        busy = true
        statusLine = "测速中…"
        detail = ""
        queue.async {
            // 先认清是什么网：热点/门户/VPN 下测速换 IP 是白折腾，直接给方向，省两分钟和一次密码
            let np = NetworkProfile.detect()
            let advice = NetworkStrategy.advise(np)
            if advice.skipHostsProbing {
                let httpNow = Diagnostics.quickHTTPS()
                let ssh = advice.preferSSH ? SshProbe.check() : nil
                DispatchQueue.main.async {
                    self.busy = false
                    self.networkLine = np.summary
                    if httpNow {
                        self.healthy = true
                        self.statusLine = "现在通着，不用动 hosts"
                        self.detail = "网络：\(np.summary)\n此刻 HTTPS 实测是通的，先这么用。"
                    } else {
                        self.healthy = false
                        self.statusLine = advice.headline
                        var d = "网络：\(np.summary)\n\n"
                        d += advice.notes.joined(separator: "\n")
                        if let ssh = ssh {
                            d += "\n\nSSH：" + (ssh.ok ? "通（\(ssh.detail)）→ 点下面的「切换 remote 到 SSH」" : "也不通，换网络更有效")
                        }
                        self.detail = d
                    }
                }
                return
            }
            let results = Prober.probeAll(Candidates.all(), timeout: 8)
            guard let best = results.first(where: { $0.ok }) else {
                let s = SshProbe.check()
                DispatchQueue.main.async {
                    self.busy = false
                    self.healthy = false
                    if s.ok {
                        self.statusLine = "HTTPS 不可用，但 SSH 通"
                        self.detail = "22 端口正常（\(s.detail)）。\n换 IP 没用，点「切换 remote 到 SSH」或配 443 通道。"
                    } else {
                        self.statusLine = "全部候选不可用"
                        self.detail = "HTTPS 和 SSH 都不通，是网络侧整体阻断。\n建议重连热点后再试。"
                    }
                }
                return
            }
            let has22 = Ports.open(best.ip, 22)
            DispatchQueue.main.async {
                self.statusLine = "写入 \(best.ip)…"
                var d = "选中 \(best.ip)\n延迟 \(best.latencyText)  吞吐 \(best.speedText)"
                if !has22 && !SshConfig.isEnabled() {
                    d += "\n⚠︎ 该节点没开 22：写完先执行 malu ssh --over443"
                }
                d += "\n请在弹窗里输入管理员密码"
                self.detail = d
            }
            do {
                let out = try Fixer.applyBest(ranked: results) { msg in
                    DispatchQueue.main.async { self.detail = msg }
                }
                guard let finalIP = out.ip else {
                    DispatchQueue.main.async {
                        self.busy = false
                        self.statusLine = "写入失败"
                    }
                    return
                }
                let v = Applier.verify(expected: finalIP)
                let d = Diagnostics.diagnose()
                DispatchQueue.main.async {
                    self.busy = false
                    self.healthy = v.ok && d.httpOK
                    self.statusLine = (v.ok && d.httpOK) ? "已修复：\(finalIP)" : "写入完成但仍有问题"
                    var lines = ["IP: \(finalIP)  速度: \(d.httpOK ? d.httpSpeedText : "打不开")"]
                    if !v.ok {
                        lines.append("解析未更新: " + (v.resolved.isEmpty ? "失败" : v.resolved.joined(separator: ", ")))
                    }
                    for i in d.issues { lines.append("· " + i) }
                    self.detail = lines.joined(separator: "\n")
                }
            } catch {
                DispatchQueue.main.async {
                    self.busy = false
                    self.statusLine = "写入失败"
                    self.detail = error.localizedDescription
                }
            }
        }
    }

    /// 把 ~/Doubao 下还在走 https://github.com 的 remote 换成 SSH。
    func fixRemotes() {
        guard !busy else { return }
        busy = true
        statusLine = "扫描仓库…"
        queue.async {
            let roots = [NSHomeDirectory() + "/Doubao"]
            let changes = GitRemotes.planFixes(roots: roots)
            guard !changes.isEmpty else {
                DispatchQueue.main.async {
                    self.busy = false
                    self.statusLine = "没有 https remote"
                    self.detail = "扫描 \(roots.joined(separator: ", "))\n没有需要切换的 remote。"
                }
                return
            }
            if !SshProbe.check().ok, !SshConfig.isEnabled() {
                DispatchQueue.main.async {
                    self.busy = false
                    self.statusLine = "SSH 不通，先别切"
                    self.detail = "22 端口不通，切过去也推不上。\n先 malu ssh --over443。"
                }
                return
            }
            let fails = GitRemotes.apply(changes)
            let tuned = GitRemotes.tuneGitConfig()
            DispatchQueue.main.async {
                self.busy = false
                self.statusLine = fails.isEmpty ? "已切换 \(changes.count) 个 remote" : "部分失败"
                var lines = changes.map {
                    "\((($0.repo as NSString).lastPathComponent)) [\($0.name)]\n  \($0.oldURL)\n  → \($0.newURL)"
                }
                if !fails.isEmpty { lines.append("失败：\n" + fails.joined(separator: "\n")) }
                if !tuned.isEmpty { lines.append("慢网保险：\(tuned.joined(separator: ", "))") }
                lines.append("回滚：git remote set-url <name> <旧URL>")
                self.detail = lines.joined(separator: "\n")
            }
        }
    }

    func openHosts() {
        NSWorkspace.shared.open(URL(fileURLWithPath: "/etc/hosts"))
    }

    // MARK: 熄屏保网

    /// 状态一律回读系统（pmset -g assertions），不靠内存里那个布尔值。
    func refreshKeepNet() {
        queue.async {
            let s = KeepNet.status()
            let line = KeepNet.shortLine()
            let warn = s.clamshellPending
            DispatchQueue.main.async {
                self.keepNetOn = s.holding
                self.keepNetLine = line
                self.keepNetWarn = warn
            }
        }
    }

    /// 用户点开关——这是用户动作，所以关的时候允许弹一次密码去还原合盖策略。
    func setKeepNet(_ on: Bool) {
        guard !busy else { return }
        busy = true
        queue.async {
            var problem: String? = nil
            do {
                if on {
                    _ = try KeepNet.start(mode: .once, owner: "app")
                } else {
                    let (s, foreign) = KeepNet.stop(root: true)
                    if s.holding || s.clamshellPending { problem = "没有收干净" }
                    else if !foreign.isEmpty { problem = "另有别处起的 caffeinate 仍在保网，码路不替你杀" }
                }
            } catch KeepNetError.cancelled {
                problem = "已取消：没有输入管理员密码，合盖策略没有改动"
            } catch {
                problem = error.localizedDescription
            }
            DispatchQueue.main.async {
                self.busy = false
                if on { self.sawScreenAsleep = false }
                self.refreshKeepNet()
                if let p = problem {
                    self.keepNetLine = p
                    self.keepNetWarn = true
                }
            }
        }
    }

    /// 屏幕亮起 = 「这一次熄屏」结束。只收本次模式；常驻是别处的选择，不替人改。
    /// 这里绝弹密码：非用户动作，合盖模式收不掉就在状态里报「待还原」。
    func pollScreen() {
        let asleep = CGDisplayIsAsleep(CGMainDisplayID()) != 0
        let justWoke = screenWasAsleep && !asleep
        screenWasAsleep = asleep
        if asleep { sawScreenAsleep = true }
        guard justWoke, sawScreenAsleep else { return }
        guard KeepNet.status().holding,
              KeepNet.meta()?.mode == KeepNetMode.once.rawValue else { return }
        _ = KeepNet.stop(root: false)
        sawScreenAsleep = false
        refreshKeepNet()
    }
}

// MARK: - 菜单栏图标

/// 正常时在网络图形右下角压一个对勾小角标；有问题用三角，未知用斜线。
/// 菜单栏只吃模板图，所以自己绘一张，别指望 SwiftUI 的 overlay 会被保留。
func menuBarImage(_ healthy: Bool?) -> NSImage {
    let base: String
    let badge: String?
    switch healthy {
    case .some(true):
        base = "network"; badge = "checkmark"
    case .some(false):
        base = "exclamationmark.triangle"; badge = nil
    case .none:
        base = "network.slash"; badge = nil
    }

    let size = NSSize(width: badge == nil ? 18 : 24, height: 18)
    let image = NSImage(size: size, flipped: false) { _ in
        let cfg = NSImage.SymbolConfiguration(pointSize: 14, weight: .regular)
        if let symbol = NSImage(systemSymbolName: base, accessibilityDescription: nil)?
            .withSymbolConfiguration(cfg) {
            let h = symbol.size.height
            symbol.draw(in: NSRect(x: 0, y: (size.height - h) / 2, width: symbol.size.width, height: h))
        }
        if let badge = badge,
           let mark = NSImage(systemSymbolName: badge, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 7, weight: .heavy)) {
            let side: CGFloat = 9
            mark.draw(in: NSRect(x: size.width - side, y: 0.5, width: side, height: side))
        }
        return true
    }
    image.isTemplate = true
    return image
}

// MARK: - 弹窗内容

struct ContentView: View {
    @ObservedObject var store: StatusStore

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: store.healthy == true ? "checkmark.circle.fill"
                      : (store.healthy == false ? "exclamationmark.triangle.fill" : "circle.dashed"))
                    .foregroundColor(store.healthy == true ? .green : (store.healthy == false ? .orange : .secondary))
                Text(store.statusLine).font(.headline)
                if store.busy { ProgressView().controlSize(.small) }
            }

            Text("码路 · GitHub 通路检查与修复")
                .font(.system(size: 10))
                .foregroundColor(.secondary)
            if !store.networkLine.isEmpty {
                Text("网络：" + store.networkLine)
                    .font(.system(size: 10))
                    .foregroundColor(.secondary)
            }

            if !store.detail.isEmpty {
                Text(store.detail)
                    .font(.system(size: 11, design: .monospaced))
                    .fixedSize(horizontal: false, vertical: true)
                    .foregroundColor(.secondary)
            }

            Divider()

            HStack(spacing: 6) {
                Toggle(isOn: Binding(get: { store.keepNetOn },
                                    set: { store.setKeepNet($0) })) {
                    Text("熄屏不断网（本次）").font(.system(size: 12))
                }
                .toggleStyle(.switch)
                .controlSize(.mini)
                .disabled(store.busy)
                Spacer()
            }
            Text(store.keepNetLine)
                .font(.system(size: 10))
                .foregroundColor(store.keepNetWarn ? .orange : .secondary)

            Divider()

            Button(store.busy ? "请稍候…" : "一键修复（测速 + 换 IP）") { store.runFix() }
                .disabled(store.busy)
            Button("仅体检") { store.runCheck() }
                .disabled(store.busy)
            Button("切换 remote 到 SSH") { store.fixRemotes() }
                .disabled(store.busy)

            Divider()

            Button("在 Finder 中显示 /etc/hosts") { store.openHosts() }
            Button("退出") { NSApp.terminate(nil) }

            Text("© 2026 MufuDe · 官方来源 github.com/MufuDe/malu")
                .font(.system(size: 9))
                .foregroundColor(.secondary)
        }
        .padding(12)
        .frame(width: 340)
    }
}

// MARK: - 入口

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var item: NSStatusItem!
    private let popover = NSPopover()
    private let store = StatusStore()
    private var cancellable: AnyCancellable?
    private var pollTimer: Timer?
    private var screenTimer: Timer?

    func applicationDidFinishLaunching(_ notification: Notification) {
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            button.image = menuBarImage(store.healthy)
            button.imagePosition = .imageOnly
            button.toolTip = "码路 · GitHub 通路"
            button.action = #selector(togglePopover)
            button.target = self
        }

        popover.behavior = .transient
        popover.animates = false
        popover.contentViewController = NSHostingController(rootView: ContentView(store: store))

        // 用 Combine 盯 healthy：状态一变就重画角标，不依赖 SwiftUI 标签的重绘时机
        cancellable = store.$healthy
            .receive(on: DispatchQueue.main)
            .sink { [weak self] healthy in
                self?.item.button?.image = menuBarImage(healthy)
            }

        store.runCheck()
        store.refreshKeepNet()
        startPolling()
        startScreenPolling()
    }

    /// 一秒一眼屏幕睡没睡。开销可以忽略，但「亮屏即收」的精度全靠它。
    private func startScreenPolling() {
        screenTimer?.invalidate()
        let t = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            self?.store.pollScreen()
        }
        t.tolerance = 0.3
        RunLoop.main.add(t, forMode: .common)
        screenTimer = t
    }

    /// 退出时只收「本次」：常驻是用户在命令行里显式选的，不该被关一次 App 就抹掉。
    /// 这里不弹密码（非用户动作），合盖模式收不干净会在下次打开时明确报「待还原」。
    func applicationWillTerminate(_ notification: Notification) {
        if KeepNet.meta()?.mode == KeepNetMode.once.rawValue {
            _ = KeepNet.stop(root: false)
        }
    }

    /// 每 60 秒静默问一句「HTTPS 通不通」；只有结论和当前图标不一致时才做完整复核。
    /// 否则热点一恢复，图标还停在启动时那个三角，用户以为工具坏了。
    private func startPolling() {
        pollTimer?.invalidate()
        let t = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            self?.pollOnce()
        }
        t.tolerance = 15
        RunLoop.main.add(t, forMode: .common)
        pollTimer = t
    }

    private func pollOnce() {
        guard !store.busy else { return }
        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let self else { return }
            let ok = Diagnostics.quickHTTPS()
            DispatchQueue.main.async {
                if self.store.healthy != ok { self.store.runCheck() }
            }
        }
    }

    @objc private func togglePopover() {
        guard let button = item.button else { return }
        if popover.isShown {
            popover.performClose(nil)
        } else {
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            popover.contentViewController?.view.window?.makeKey()
        }
    }
}

@main
enum AppMain {
    static let delegate = AppDelegate()

    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.delegate = delegate
        app.run()
    }
}
