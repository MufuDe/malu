import SwiftUI
import AppKit
import MaluCore

final class StatusStore: ObservableObject {
    @Published var statusLine: String = "未检查"
    @Published var detail: String = ""
    @Published var busy: Bool = false
    @Published var healthy: Bool? = nil

    private let queue = DispatchQueue(label: "malu.work", qos: .userInitiated)

    func runCheck() {
        guard !busy else { return }
        busy = true
        statusLine = "检查中…"
        detail = ""
        queue.async {
            let d = Diagnostics.diagnose()
            var lines: [String] = []
            lines.append("解析: " + (d.resolvedIPs.isEmpty ? "失败" : d.resolvedIPs.joined(separator: ", ")))
            lines.append("速度: " + (d.httpOK ? d.httpSpeedText : "打不开"))
            lines.append("SSH : " + (d.sshOK ? "通（\(d.sshDetail)）" : "不通"))
            if d.hostsStale { lines.append("⚠︎ hosts 未被系统重读") }
            if let e = d.edgeDoH, e != "off" { lines.append("⚠︎ Edge 安全 DNS 开着") }
            for i in d.issues { lines.append("· " + i) }
            DispatchQueue.main.async {
                self.busy = false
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
            let results = Prober.probeAll(Candidates.all(), timeout: 8)
            guard let best = results.first(where: { $0.ok }) else {
                let s = SshProbe.check()
                DispatchQueue.main.async {
                    self.busy = false
                    self.healthy = false
                    if s.ok {
                        self.statusLine = "HTTPS 不可用，但 SSH 通"
                        self.detail = "22 端口正常（\(s.detail)）。\n换 IP 没用，点「切换 remote 到 SSH」。"
                    } else {
                        self.statusLine = "全部候选不可用"
                        self.detail = "HTTPS 和 SSH 都不通，是网络侧整体阻断。\n建议重连热点后再试。"
                    }
                }
                return
            }
            DispatchQueue.main.async {
                self.statusLine = "写入 \(best.ip)…"
                self.detail = "选中 \(best.ip)\n延迟 \(best.latencyText)  吞吐 \(best.speedText)\n请在弹窗里输入管理员密码"
            }
            do {
                try Applier.apply(ip: best.ip)
            } catch {
                DispatchQueue.main.async {
                    self.busy = false
                    self.statusLine = "写入失败"
                    self.detail = error.localizedDescription
                }
                return
            }
            let v = Applier.verify(expected: best.ip)
            let d = Diagnostics.diagnose()
            DispatchQueue.main.async {
                self.busy = false
                self.healthy = v.ok && d.httpOK
                self.statusLine = (v.ok && d.httpOK) ? "已修复：\(best.ip)" : "写入完成但仍有问题"
                var lines = ["IP: \(best.ip)  速度: \(d.httpOK ? d.httpSpeedText : "打不开")"]
                if !v.ok {
                    lines.append("解析未更新: " + (v.resolved.isEmpty ? "失败" : v.resolved.joined(separator: ", ")))
                }
                for i in d.issues { lines.append("· " + i) }
                self.detail = lines.joined(separator: "\n")
            }
        }
    }

    /// 把 ~/Doubao 下还在走 https://github.com 的 remote 换成 SSH。
    /// 只在 22 端口通的时候才动手；改动前后 URL 全打印，便于回滚。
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
            if !SshProbe.check().ok {
                DispatchQueue.main.async {
                    self.busy = false
                    self.statusLine = "SSH 不通，先别切"
                    self.detail = "22 端口不通，切过去也推不上。"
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
}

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

            if !store.detail.isEmpty {
                Text(store.detail)
                    .font(.system(size: 11, design: .monospaced))
                    .fixedSize(horizontal: false, vertical: true)
                    .foregroundColor(.secondary)
            }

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
        }
        .padding(12)
        .frame(width: 340)
        .onAppear { store.runCheck() }
    }
}

@main
struct MaluApp: App {
    @StateObject private var store = StatusStore()

    var body: some Scene {
        MenuBarExtra {
            ContentView(store: store)
        } label: {
            Image(systemName: iconName)
        }
        .menuBarExtraStyle(.window)
    }

    private var iconName: String {
        switch store.healthy {
        case .some(true): return "network"
        case .some(false): return "exclamationmark.triangle"
        case .none: return "network.slash"
        }
    }
}
