import Foundation
import IOKit
import Network

struct DiagnosticRow: Sendable {
    enum Level: String { case ok = "正常", info = "信息", warning = "提醒", error = "异常" }
    let level: Level
    let title: String
    let detail: String
    let localOnly: String
    let summary: String

    init(_ level: Level, _ title: String, _ detail: String, local: String = "", summary: String = "") {
        self.level = level
        self.title = title
        self.detail = detail
        localOnly = local
        self.summary = summary
    }

    // Only fixed messages and counts enter the clipboard. Never copy command output.
    var report: String { "[\(level.rawValue)] \(title)  \(detail)" }
}

struct DiagnosticSection: Identifiable, Sendable {
    enum Category: String, Sendable {
        case system = "USB 与网络", android = "Android", iPhone = "iPhone", harmony = "Harmony"
    }

    let id: Category
    let rows: [DiagnosticRow]

    var issues: [DiagnosticRow] { rows.filter { $0.level == .error || $0.level == .warning } }
    var priority: Int { issues.contains { $0.level == .error } ? 2 : (issues.isEmpty ? 0 : 1) }
    var summary: String {
        let parts = rows.map(\.summary).filter { !$0.isEmpty }
        return parts.isEmpty ? "尚未查找设备" : parts.joined(separator: "  ·  ")
    }
    var report: String { (["【\(id.rawValue)】"] + rows.map(\.report)).joined(separator: "\n") }
}

public struct ConnectionDiagnostics: Sendable {
    private let adb: URL?
    private let hdc: URL?
    private let helper: URL?
    private let wireless: WirelessADBServer?
    private let directADB: Bool
    private let discovery: [DevicePlatform: DiagnosticRow]
    var snapshot: [DiagnosticRow] { DevicePlatform.allCases.compactMap { discovery[$0] } }

    public init<D: LinkDevice>(adb: URL?, hdc: URL?, helper: URL?, wireless: WirelessADBServer?,
                               scanned: [D]?, visible: [D], incomplete: Set<DevicePlatform>, directADB: Bool = false) {
        self.adb = adb
        self.hdc = hdc
        self.helper = helper
        self.wireless = wireless
        self.directADB = directADB
        guard let scanned else {
            discovery = [:]
            return
        }
        discovery = Dictionary(uniqueKeysWithValues: DevicePlatform.allCases.map { platform in
            let rows = scanned.filter { $0.platform == platform }
            let usb = rows.filter { !$0.isWireless }.count
            let shown = visible.filter { $0.platform == platform }.count
            let counts = "USB \(usb) · Wi-Fi \(rows.count - usb) · 列表 \(shown)"
            var text = counts
            var hints = [String]()
            if incomplete.contains(platform) { hints.append("上次查找不完整，请检查组件及授权。") }
            if rows.contains(where: { $0.state == "unauthorized" }) {
                hints.append("请解锁手机并允许调试或信任此 Mac。")
            }
            if rows.contains(where: { $0.state != "device" && $0.state != "unauthorized" }) {
                hints.append("存在离线或未就绪连接，请检查手机调试状态。")
            }
            if shown < rows.count {
                text += "。列表可能合并重复连接或隐藏已断开的设备。"
            }
            return (platform, DiagnosticRow(hints.isEmpty ? (shown > 0 ? .ok : .info) : .warning,
                                 "最近查找", ([text] + hints).joined(separator: " "), summary: counts))
        })
    }

    func run() async -> [DiagnosticSection] {
        async let network = Self.network()
        async let android = androidChecks()
        async let harmony = harmonyChecks()
        let usb = Self.usb()
        let apple = Self.tool(helper, "iPhone 组件")
        let socket = (try? FileManager.default.attributesOfItem(atPath: "/var/run/usbmuxd")[.type] as? FileAttributeType) == .typeSocket
        let mux = DiagnosticRow(socket ? .ok : .warning, "usbmuxd",
                                socket ? "系统套接字存在。若未识别，请在 Finder 确认信任和 Wi-Fi 同步。" : "未找到系统套接字，请检查 Finder 能否识别手机。")
        let (route, broadcasts) = await network
        let (adbRows, hdcRows) = await (android, harmony)
        func platformRows(_ platform: DevicePlatform, _ checks: [DiagnosticRow]) -> [DiagnosticRow] {
            let recent = discovery[platform] ?? .init(.info, "最近查找", "请先点击「查找设备」获取设备和授权状态。")
            return [recent] + checks + (broadcasts[platform] ?? [])
        }
        return [
            DiagnosticSection(id: .system, rows: [usb, route]),
            DiagnosticSection(id: .android, rows: platformRows(.android, adbRows)),
            DiagnosticSection(id: .iPhone, rows: platformRows(.iPhone, [apple, mux])),
            DiagnosticSection(id: .harmony, rows: platformRows(.harmonyOS, hdcRows))
        ].sorted { $0.priority > $1.priority }
    }

    static func tool(_ url: URL?, _ title: String) -> DiagnosticRow {
        let found = url.map { FileManager.default.isExecutableFile(atPath: $0.path) } ?? false
        return .init(found ? .ok : .error, title, found ? "已找到可执行文件。" : "组件缺失或不可执行，请检查安装。",
                     local: url?.path ?? "")
    }

    static func listenerPID(_ output: String) -> Int32? {
        output.split(separator: "\n").first(where: { $0.first == "p" }).flatMap { Int32($0.dropFirst()) }
    }

    private static func listenerInfo(_ port: UInt16) async -> (name: String, pid: Int32)? {
        guard let output = try? await Subprocess.run(URL(fileURLWithPath: "/usr/sbin/lsof"),
                ["-nP", "-a", "-iTCP:\(port)", "-sTCP:LISTEN", "-Fpc"], timeout: 2),
              let pid = listenerPID(output), pid > 0 else { return nil }
        let name = output.split(separator: "\n").first(where: { $0.first == "c" }).map { String($0.dropFirst()) } ?? ""
        return (name, pid)
    }

    static func listenerName(_ port: UInt16) async -> String? {
        await listenerInfo(port)?.name
    }

    private static func listener(_ port: UInt16) async -> (name: String, detail: String)? {
        guard let (name, pid) = await listenerInfo(port) else { return nil }
        let path = try? await Subprocess.run(URL(fileURLWithPath: "/bin/ps"),
                                             ["-p", String(pid), "-o", "comm="], timeout: 1)
        return (name, "\(name) · PID \(pid)  " + (path ?? "").trimmingCharacters(in: .whitespacesAndNewlines))
    }

    static func isADBListener(_ name: String) -> Bool {
        // Some tools unpack adb with a numeric temporary-file suffix.
        let name = name.lowercased()
        return name.hasPrefix("adb") && name.utf8.count <= 23 && name.utf8.dropFirst(3).allSatisfy { (48...57).contains($0) }
    }

    static func comparison(client: Int, server: Int, port: UInt16, local: String, directADB: Bool = false) -> DiagnosticRow {
        let match = client == server
        let versions = "客户端协议 \(client) · 服务端协议 \(server)"
        if directADB {
            let supported = SharedADBHost.supports(server)
            let detail = supported ? "，可直接共用现有服务，不会重启。" : "，暂不支持此服务协议，已保留现有连接。"
            return .init(supported ? .ok : .error, "共享 ADB · \(port)", versions + detail, local: local)
        }
        return .init(match ? .ok : .error, "共享 ADB · \(port)",
                     versions + (match ? "，可共享。" : "，版本不兼容。请使用兼容的 ADB，保留现有测试连接。"), local: local)
    }

    private func androidChecks() async -> [DiagnosticRow] {
        var rows = [Self.tool(adb, "ADB 客户端")]
        let running = await wireless?.runningID != nil
        rows.append(.init(.info, "独立无线 ADB", running ? "本应用的进程和套接字存在。" : "当前未运行，使用无线连接时按需启动。"))
        guard let port = try? SharedADBCheck.localPort(ProcessInfo.processInfo.environment) else {
            return rows + [.init(.warning, "共享 ADB", "自定义地址、套接字或端口不受支持，已跳过访问。")]
        }
        let title = "共享 ADB · \(port)"
        guard let owner = await Self.listener(port) else {
            return rows + [.init(.info, title, "未发现可见监听进程，可能未启动或权限受限。已跳过协议探测。")]
        }
        if !Self.isADBListener(owner.name) {
            return rows + [.init(.warning, title, "监听进程名称与 adb 不同，请核对来源。已跳过协议探测。", local: owner.detail)]
        }
        let local = owner.detail
        do {
            guard let server = try SharedADBCheck.readVersion(port: port) else {
                return rows + [.init(.info, title, "本机端口未接受连接，诊断不会启动服务。", local: local)]
            }
            guard let adb, let client = try? await SharedADBCheck.protocolVersion(adb) else {
                return rows + [.init(.error, title, "服务端协议 \(server)，无法读取客户端版本。", local: local)]
            }
            rows.append(Self.comparison(client: client, server: server, port: port, local: local, directADB: directADB))
        } catch {
            rows.append(.init(.warning, title, "未收到有效的 ADB 版本响应，请检查服务状态和端口用途。", local: local))
        }
        return rows
    }

    private func harmonyChecks() async -> [DiagnosticRow] {
        let tool = Self.tool(hdc, "HDC 客户端")
        guard let port = UInt16(ProcessInfo.processInfo.environment["OHOS_HDC_SERVER_PORT"] ?? "8710"), port > 0 else {
            return [tool, .init(.warning, "HDC", "请检查 OHOS_HDC_SERVER_PORT 配置。")]
        }
        let title = "HDC · \(port)"
        guard let owner = await Self.listener(port) else {
            return [tool, .init(.info, title, "未发现可见监听进程，服务可能未启动或权限受限。")]
        }
        let expected = owner.name.lowercased() == "hdc"
        return [tool, .init(expected ? .info : .warning, title,
                            expected ? "检测到 HDC 监听，未主动连接服务。" : "监听进程名称与 hdc 不同，请核对端口用途。", local: owner.detail)]
    }

    // Read registry properties only. Never open or claim a USB interface.
    private static func usb() -> DiagnosticRow {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOUSBHostDevice"), &iterator) == KERN_SUCCESS else {
            return .init(.warning, "USB", "无法读取系统 USB 列表，请在「系统信息」中核对。", summary: "USB 未知")
        }
        defer { IOObjectRelease(iterator) }
        var total = 0, phones = 0
        while case let device = IOIteratorNext(iterator), device != 0 {
            defer { IOObjectRelease(device) }
            total += 1
            let name = IORegistryEntryCreateCFProperty(device, "USB Product Name" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? String ?? ""
            var likely = ["iphone", "android", "harmony", "pixel", "redmi", "galaxy"].contains { name.lowercased().contains($0) }
            var children: io_iterator_t = 0
            if IORegistryEntryGetChildIterator(device, kIOServicePlane, &children) == KERN_SUCCESS {
                defer { IOObjectRelease(children) }
                while case let child = IOIteratorNext(children), child != 0 {
                    defer { IOObjectRelease(child) }
                    func number(_ key: String) -> Int? {
                        IORegistryEntryCreateCFProperty(child, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? Int
                    }
                    if [DebugDiscovery.Host.adb, .hdc].contains(where: {
                        DebugDiscovery.matches($0, type: number("bInterfaceClass"), subclass: number("bInterfaceSubClass"),
                                               protocolID: number("bInterfaceProtocol"))
                    }) {
                        likely = true
                    }
                }
            }
            if likely { phones += 1 }
        }
        let hint = phones == 0 ? "未识别到常见手机特征。若已接线，请检查数据线、扩展坞及 Mac 配件许可。" : "疑似手机 \(phones) 台。若查找为空，请检查调试授权和接口占用。"
        return .init(.info, "USB · 系统枚举 \(total) 个设备（含集线器）", hint, summary: phones == 0 ? "USB 未识别到手机" : "USB 疑似手机 \(phones) 台")
    }

    private static func network() async -> (DiagnosticRow, [DevicePlatform: [DiagnosticRow]]) {
        let path = NWPathMonitor()
        let services = ["_adb-tls-connect._tcp", "_adb-tls-pairing._tcp", "_apple-mobdev2._tcp"]
        let browsers = services.map { NWBrowser(for: .bonjour(type: $0, domain: nil), using: .tcp) }
        let queue = DispatchQueue(label: "xpin.diagnostics.network")
        path.start(queue: queue)
        for browser in browsers { browser.start(queue: queue) }
        defer { path.cancel(); browsers.forEach { $0.cancel() } }
        try? await Task.sleep(for: .seconds(2))
        let current = path.currentPath
        var routes = [String]()
        if current.usesInterfaceType(.wifi) { routes.append("Wi-Fi") }
        if current.usesInterfaceType(.wiredEthernet) { routes.append("有线网络") }
        if current.usesInterfaceType(.other) { routes.append("其他接口（可能包含 VPN）") }
        let online = current.status == .satisfied
        let route = DiagnosticRow(online ? .info : .warning, "网络路径",
                                  online ? (routes.isEmpty ? "系统有可用网络路径。" : routes.joined(separator: "、")) : "未确认可用网络，请检查网络连接。",
                                  summary: online ? (routes.first == "Wi-Fi" ? "Wi-Fi" : "网络可用") : "网络未就绪")
        var broadcasts = [DevicePlatform: [DiagnosticRow]]()
        let labels: [(DevicePlatform, String)] = [(.android, "无线调试"), (.android, "无线配对"), (.iPhone, "Wi-Fi 同步")]
        for ((platform, name), browser) in zip(labels, browsers) {
            let count = browser.browseResults.count
            let title = "Bonjour · " + name
            if case .ready = browser.state {
                broadcasts[platform, default: []].append(.init(count > 0 ? .ok : .info, title, count > 0 ? "发现 \(count) 条广播。" : "2 秒内未见广播，可能未开启对应功能。"))
            } else {
                broadcasts[platform, default: []].append(.init(.warning, title, "浏览未就绪，请检查本地网络权限、VPN 和路由器隔离设置。"))
            }
        }
        return (route, broadcasts)
    }
}
