import Foundation
import Network
import Darwin

private enum LinkParser: ADBParsing, HDCParsing {}

public protocol LinkDevice {
    var platform: DevicePlatform { get }
    var id: String { get }
    var state: String { get }
    var name: String { get }
    var isWireless: Bool { get }
    var hardwareSerial: String? { get }
}

public enum DevicePlatform: String, CaseIterable, Identifiable, Codable, Sendable {
    case android = "Android"
    case iPhone = "iPhone"
    case harmonyOS = "Harmony"
    public var id: Self { self }
}

/// Only verified Wi-Fi transports are remembered. Never store a pairing code.
public struct WirelessPeer: Identifiable, Equatable, Codable, Sendable {
    public let platform: DevicePlatform
    public let serial: String
    public let name: String
    public let address: String
    public var paused = false

    public var id: String { platform.rawValue + "/" + serial }
    public init?(_ device: some LinkDevice) {
        guard device.state == "device", device.isWireless else { return nil }
        platform = device.platform
        name = device.name
        address = device.id
        if platform == .iPhone {
            guard address.hasPrefix("wifi:"), address.count > 5 else { return nil }
            serial = String(address.dropFirst(5))
        } else {
            guard let hardware = device.hardwareSerial, !hardware.isEmpty else { return nil }
            serial = hardware
        }
    }

    // Only accept the recorded LAN endpoint or a service advertising the same serial.
    public func endpoint(services: String) -> String? {
        if platform == .android, let discovered = Self.advertisedAddress(serial: serial, services: services, stored: address) {
            return discovered
        }
        return Self.isLAN(address) ? address : nil
    }

    public static func advertisedAddress(serial: String, services: String, stored: String = "") -> String? {
        for line in services.split(whereSeparator: \.isNewline) {
            let fields = line.split(whereSeparator: \.isWhitespace)
            guard fields.count >= 3, fields[1] == "_adb-tls-connect._tcp",
                  fields[0].hasPrefix("adb-\(serial)-") || "\(fields[0]).\(fields[1])" == stored,
                  let candidate = fields.last, Self.isLAN(String(candidate)) else { continue }
            return String(candidate)
        }
        return nil
    }

    public static func isLAN(_ address: String) -> Bool {
        guard (try? LinkParser.address(address)) == address else { return false }
        let parts = LinkParser.hostPart(address).split(separator: ".").compactMap { Int($0) }
        guard parts.count == 4 else { return false }
        return parts[0] == 10 || (parts[0] == 192 && parts[1] == 168)
            || (parts[0] == 172 && (16...31).contains(parts[1]))
    }
}

public enum LinkAvailability: String, Sendable {
    case usbReady = "可通过 USB 找回"
    case checking = "检测中"
    case reachable = "可尝试重连"
    case unavailable = "暂不可达"
    case unknown = "未发现"
    case changed = "地址已变更"
    case detached = "已断开"
    case failed = "重连失败"
    case connecting = "重连中"
}

/// A short TCP handshake to a previously recorded endpoint, without a debug command.
public enum LinkProbe {
    public static func reachable(_ address: String) async -> Bool {
        guard WirelessPeer.isLAN(address), let raw = address.split(separator: ":").last,
              let port = NWEndpoint.Port(String(raw)) else { return false }
        let link = NWConnection(host: NWEndpoint.Host(LinkParser.hostPart(address)), port: port, using: .tcp)
        let queue = DispatchQueue(label: "XPinCore.reachability")
        let results = AsyncStream<Bool> { result in
            result.onTermination = { _ in link.cancel() }
            link.stateUpdateHandler = { state in
                switch state {
                case .ready: result.yield(true)
                case .failed, .cancelled: result.yield(false)
                default: return
                }
                result.finish()
            }
            link.start(queue: queue)
            queue.asyncAfter(deadline: .now() + 1.2) { result.finish() }
        }
        for await ready in results { return ready }
        return false
    }
}

public struct RetrySchedule {
    public init() {}
    public private(set) var next: TimeInterval = 0
    private var failures = 0

    public mutating func update(now: TimeInterval, reachable: Bool) {
        failures = reachable ? 0 : min(3, failures + 1)
        next = now + [15.0, 30, 60, 300][failures]
    }
}

extension WirelessPeer {
    public func matches(_ query: String) -> Bool {
        query.isEmpty || name.localizedCaseInsensitiveContains(query) ||
            platform.rawValue.localizedCaseInsensitiveContains(query) || address.localizedCaseInsensitiveContains(query)
    }
}

/// Only endpoint metadata crosses application boundaries. A delta is applied
/// under a separate, stable lock because atomic writes replace the JSON inode.
public struct WirelessHistoryStore: Sendable {
    private let directory: URL
    public init(directory: URL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/XPinCore", isDirectory: true)) {
        self.directory = directory
    }

    public func load() throws -> [WirelessPeer] { try edit { _ in } }

    @discardableResult
    public func update(adding peers: [WirelessPeer] = [], forgetting ids: Set<String> = [],
                       importOnly: Bool = false) throws -> [WirelessPeer] {
        try edit { rows in
            rows.removeAll { ids.contains($0.id) }
            var seen = importOnly ? Set(rows.map(\.id)) : Set<String>()
            let fresh = peers.compactMap { peer -> WirelessPeer? in
                guard seen.insert(peer.id).inserted else { return nil }
                var shared = peer
                shared.paused = false
                return shared
            }
            if importOnly { rows += fresh }
            else { rows = fresh + rows.filter { !seen.contains($0.id) } }
        }
    }

    private func edit(_ change: (inout [WirelessPeer]) -> Void) throws -> [WirelessPeer] {
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let fd = Darwin.open(directory.appendingPathComponent("history.lock").path,
                             O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw CommandError.failed("无法打开历史设备锁。") }
        defer { Darwin.close(fd) }
        guard flock(fd, LOCK_EX) == 0 else { throw CommandError.failed("无法更新历史设备。") }
        let file = directory.appendingPathComponent("wireless-v1.json")
        let original = fm.fileExists(atPath: file.path)
            ? try JSONDecoder().decode([WirelessPeer].self, from: Data(contentsOf: file)) : []
        var rows = original
        change(&rows)
        if original != rows { try JSONEncoder().encode(rows).write(to: file, options: .atomic) }
        return rows
    }
}

public extension WirelessPeer {
    func harmonyEndpoint<Row: LinkDevice>(live: [Row], known: [Row],
        identity: (String) async throws -> String,
        currentAddress: (Row) async throws -> String) async throws -> String {
        let previous = try LinkParser.address(address)
        guard platform == .harmonyOS, LinkParser.identity(from: serial) == serial,
              let port = previous.split(separator: ":").last else {
            throw CommandError.failed("无法核实历史设备，请接入 USB 并授权后重新查找。")
        }
        let live = live.filter { $0.state == "device" }
        let knownOthers = Set(known.filter {
            $0.platform == .harmonyOS && $0.hardwareSerial != nil && $0.hardwareSerial != serial
        }.map(\.id))
        // Only query newly seen or potentially matching transports. Never try arbitrary LAN addresses.
        let candidates = live.filter { !knownOthers.contains($0.id) }
        let wifi = candidates.filter(\.isWireless)
        let ordered = wifi.filter { $0.id == previous } + wifi.filter { $0.id != previous }
        for target in ordered {
            try Task.checkCancellation()
            guard (try? LinkParser.address(target.id)) != nil,
                  let output = try? await identity(target.id),
                  LinkParser.identity(from: output) == serial else { continue }
            return target.id
        }
        var key = previous
        for target in candidates where !target.isWireless {
            try Task.checkCancellation()
            let expectedUSB = known.contains { $0.platform == .harmonyOS && $0.id == target.id &&
                $0.hardwareSerial == serial }
            if !expectedUSB {
                guard let output = try? await identity(target.id),
                      LinkParser.identity(from: output) == serial else { continue }
            }
            let current = try await currentAddress(target)
            // usbAddress uses the default port. Preserve manually configured history ports.
            key = LinkParser.hostPart(current) + ":" + String(port)
            break
        }
        guard !knownOthers.contains(key) else {
            throw CommandError.failed("原地址已由其他设备使用。请接入这台 Harmony 手机并授权 USB 调试，或在「手动连接 → Harmony」输入新地址。")
        }
        return key
    }
}
