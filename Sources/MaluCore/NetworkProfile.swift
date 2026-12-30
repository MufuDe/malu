import Foundation

/// 当前这条网是什么网。GitHub 打不开在不同网络下根因完全不同：
/// 手机热点是运营商侧掐 443（换 IP 白折腾，SSH 才是路）；
/// 公共 Wi-Fi 常是强制门户（先登录，hosts 改了也没用）；
/// 有线/家里 Wi-Fi 才是"挑个近的 IP 就快"的正常场景。
public enum NetworkKind: String {
    case wired = "有线网络"
    case wifi = "Wi-Fi"
    case iPhoneHotspot = "iPhone 个人热点"
    case androidHotspot = "安卓手机热点"
    case windowsHotspot = "Windows 共享热点"
    case otherHotspot = "手机热点"
    case vpn = "VPN 隧道"
    case unknown = "未知网络"

    public var isHotspot: Bool {
        switch self {
        case .iPhoneHotspot, .androidHotspot, .windowsHotspot, .otherHotspot: return true
        default: return false
        }
    }
}

public struct NetworkProfile {
    public var interface: String = ""
    public var hardwarePort: String = ""
    public var kind: NetworkKind = .unknown
    public var gateway: String = ""
    public var localIP: String = ""
    public var ssid: String = ""
    /// 强制门户：公共 Wi-Fi 常见，浏览器会弹登录页，改 hosts 一律无效。
    public var captivePortal: Bool = false
    /// VPN 接管了默认路由：这时 hosts 指的公网 IP 会被塞进隧道，要么无效要么更慢。
    public var vpnActive: Bool = false
    public var proxied: Bool = false

    public var isHotspot: Bool { kind.isHotspot }

    public var summary: String {
        var s = kind.rawValue
        if !interface.isEmpty {
            s += "（\(interface)"
            if !localIP.isEmpty { s += " \(localIP)" }
            s += "）"
        }
        if !gateway.isEmpty { s += " 网关 \(gateway)" }
        if !ssid.isEmpty { s += " · \(ssid)" }
        return s
    }

    // MARK: - 探测

    public static func detect() -> NetworkProfile {
        var p = NetworkProfile()

        // 1. 默认路由：接口 + 网关
        let route = Shell.run("/sbin/route", ["-n", "get", "default"], timeout: 5).stdout
        for raw in route.split(separator: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("gateway:") {
                p.gateway = String(line.dropFirst("gateway:".count)).trimmingCharacters(in: .whitespaces)
            } else if line.hasPrefix("interface:") {
                p.interface = String(line.dropFirst("interface:".count)).trimmingCharacters(in: .whitespaces)
            }
        }

        // 2. 接口 → 硬件端口名（Wi-Fi / Ethernet / Thunderbolt Bridge）
        let ports = Shell.run("/usr/sbin/networksetup", ["-listallhardwareports"], timeout: 6).stdout
        var currentPort = ""
        for raw in ports.split(separator: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("Hardware Port:") {
                currentPort = String(line.dropFirst("Hardware Port:".count)).trimmingCharacters(in: .whitespaces)
            } else if line.hasPrefix("Device:"), !p.interface.isEmpty {
                let dev = String(line.dropFirst("Device:".count)).trimmingCharacters(in: .whitespaces)
                if dev == p.interface { p.hardwarePort = currentPort }
            }
        }

        // 3. 本机地址
        if !p.interface.isEmpty {
            p.localIP = Shell.run("/usr/sbin/ipconfig", ["getifaddr", p.interface], timeout: 4)
                .stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        // 4. 定性：先看隧道，再看网关网段（热点有固定段的），最后才按端口类型
        if p.interface.hasPrefix("utun") || p.interface.hasPrefix("ipsec") || p.interface.hasPrefix("ppp") {
            p.vpnActive = true
            p.kind = .vpn
        } else if p.gateway.hasPrefix("172.20.10.") {
            // iPhone 个人热点固定用 172.20.10.0/28
            p.kind = .iPhoneHotspot
        } else if p.gateway.hasPrefix("192.168.43.") {
            p.kind = .androidHotspot
        } else if p.gateway.hasPrefix("192.168.137.") {
            p.kind = .windowsHotspot
        } else if p.hardwarePort.contains("Wi-Fi") {
            p.kind = .wifi
        } else if p.hardwarePort.contains("Ethernet") || p.hardwarePort.contains("Thunderbolt")
                    || p.hardwarePort.contains("USB LAN") || p.hardwarePort.contains("LAN") {
            p.kind = .wired
        } else if !p.interface.isEmpty {
            p.kind = .unknown
        }

        // 5. Wi-Fi 再问一句 SSID：名字里带 iPhone / AndroidAP 的也是热点，且网关段不一定标准
        if p.kind == .wifi {
            let r = Shell.run("/usr/sbin/networksetup", ["-getairportnetwork", p.interface], timeout: 5)
            // macOS 15 未授权定位时会返回 "You are not authorized..."，拿不到就算了
            if let range = r.stdout.range(of: "Current Wi-Fi Network:") {
                let name = String(r.stdout[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !name.isEmpty { p.ssid = name }
            }
            let lower = p.ssid.lowercased()
            if lower.contains("iphone") || lower.contains("ipad") {
                p.kind = .iPhoneHotspot
            } else if lower.contains("androidap") || lower.contains("android") || p.ssid.contains("热点") {
                p.kind = .androidHotspot
            } else if !p.ssid.isEmpty && p.ssid != "Wi-Fi" {
                // 名字很短的、或带 "的 iPhone" 之类已在上面的规则里覆盖
            }
        }

        // 6. 强制门户：请求 Apple 的探测地址，正常会回 "Success"，被劫持就会变内容或跳转
        let captive = Shell.run("/usr/bin/curl", [
            "-sS", "--max-time", "5", "-o", "-", "-w", "\n@@code=%{http_code}",
            "http://captive.apple.com/hotspot-detect.html",
        ], timeout: 9)
        let text = captive.stdout
        var code = 0
        if let r = text.range(of: "@@code=") {
            code = Int(text[r.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
        }
        if code == 200 {
            p.captivePortal = !text.contains("Success")
        } else if (300..<400).contains(code) {
            p.captivePortal = true
        }

        // 7. 系统代理：开了代理时 hosts 指的公网 IP 会绕过代理，反而更慢
        let proxy = Shell.run("/usr/sbin/scutil", ["--proxy"], timeout: 5).stdout
        p.proxied = ["HTTPEnable", "HTTPSEnable", "SOCKSEnable"]
            .contains { key in proxy.contains("\(key) : 1") }

        return p
    }
}

// MARK: - 按网络给建议

public struct NetworkAdvice {
    public var headline: String = ""
    /// true 表示"别测速别写 hosts，方向错了"
    public var skipHostsProbing: Bool = false
    public var preferSSH: Bool = false
    public var notes: [String] = []
}

public enum NetworkStrategy {
    public static func advise(_ p: NetworkProfile) -> NetworkAdvice {
        var a = NetworkAdvice()

        if p.captivePortal {
            a.headline = "公共网络要先把登录页过掉"
            a.skipHostsProbing = true
            a.notes = [
                "这条网被强制门户拦着：浏览器随便开一个 http 网页，弹出登录页、同意条款后才算联网。",
                "门户没过之前，改 hosts、换 IP、配 SSH 都不会生效 —— 不是 GitHub 的问题。",
            ]
            return a
        }

        if p.vpnActive || p.proxied {
            a.headline = p.vpnActive ? "VPN 接管了默认路由" : "系统代理开着"
            a.skipHostsProbing = true
            a.notes = [
                p.vpnActive
                    ? "VPN 全流量模式下，hosts 指的公网 IP 会被塞进隧道，通常更慢或直接失效。"
                    : "代理开着时，hosts 指定的 IP 反而绕过了代理，容易出现「浏览器正常、命令行不通」。",
                "要么先关掉 VPN / 代理再让码路处理，要么干脆什么都不动、直接走 SSH。",
            ]
            return a
        }

        if p.isHotspot {
            a.headline = "手机热点：换 IP 基本白折腾，SSH 才是路"
            a.skipHostsProbing = true
            a.preferSSH = true
            a.notes = [
                "热点走运营商 NAT，对 github.com 的 443 常年限速或掐断，这是链路上的事，挑 IP 挑不出来。",
                "22 端口通常还通，或者用 ssh.github.com:443 —— `malu ssh --over443` + `malu git --fix` 两步就够。",
                "如果 hosts 里已经有 malu 写死的 IP 而现在打不开，先 `malu restore` 把托管段删掉，让系统自己解析。",
                "想强行测速换 IP 也可以：`malu fix --force`。",
            ]
            return a
        }

        if p.kind == .wired {
            a.headline = "有线网络：hosts 换 IP 是有效的"
            a.notes = ["有线一般不抖，挑到近的节点能稳很久。直接 `malu fix`。"]
            return a
        }

        if p.kind == .wifi {
            a.headline = "Wi-Fi：通常换 IP 有效"
            a.notes = ["家里/公司 Wi-Fi 正常时挑最近的节点即可；如果是咖啡厅/酒店这类公共 Wi-Fi，先确认没被门户拦。"]
            return a
        }

        a.headline = "没认出网络类型"
        a.notes = ["按默认方式测速换 IP。"]
        return a
    }
}
