import Foundation
import Network
import Darwin

private enum LinkParser: ADBParsing, HDCParsing {}

public protocol LinkDevice {
    var platform: DevicePlatform { get }
    var id: String { get }
    var state: String { get }
    var name: String { get }
    var modelCode: String? { get }
    var isWireless: Bool { get }
    var transport: String? { get }
    var hardwareSerial: String? { get }
}

public enum DevicePlatform: String, CaseIterable, Identifiable, Codable, Sendable {
    case android = "Android"
    case iPhone = "iPhone"
    case harmonyOS = "Harmony"
    public var id: Self { self }
}

public extension LinkDevice {
    var transport: String? { nil }
    var modelCode: String? { nil }
}

/// The v1 format remains readable. An empty address means USB only, never a dial target.
public struct WirelessPeer: Identifiable, Equatable, Codable, Sendable {
    public let platform: DevicePlatform
    public let serial: String
    public fileprivate(set) var name: String
    public fileprivate(set) var modelCode: String?
    public fileprivate(set) var address: String
    public var paused = false

    public var id: String { platform.rawValue + "/" + serial }
    public var displayModelCode: String? {
        guard platform == .iPhone else { return modelCode }
        return AppleModel.code(modelCode) ?? AppleModel.code(name) ?? AppleModel.cachedCode(serial)
    }
    public var cardTitle: String { platform.cardTitle(name, modelCode: displayModelCode) }

    public init?(_ device: some LinkDevice) {
        guard device.state == "device", device.isWireless else { return nil }
        platform = device.platform
        name = device.name
        modelCode = device.modelCode
        address = device.id
        if platform == .iPhone {
            guard address.hasPrefix("wifi:"), address.count > 5 else { return nil }
            serial = String(address.dropFirst(5))
        } else {
            guard let hardware = device.hardwareSerial, !hardware.isEmpty else { return nil }
            serial = hardware
        }
    }

    private init(usb device: some LinkDevice, serial: String) {
        platform = device.platform
        self.serial = serial
        name = device.name
        modelCode = device.modelCode
        address = ""
    }

    // Keep the Wi-Fi initializer strict for callers that authorize wireless sampling.
    public static func verified(_ device: some LinkDevice) -> Self? {
        guard device.state == "device", !device.id.isEmpty else { return nil }
        let serial = device.platform == .iPhone ? device.id : device.hardwareSerial
        guard let serial, !serial.isEmpty, serial.lowercased() != "unknown",
              !serial.contains(where: { $0.isWhitespace }) else { return nil }
        if device.isWireless { return Self(device) }
        guard device.transport == "USB" else { return nil }
        return Self(usb: device, serial: serial)
    }

    // Only accept the recorded LAN endpoint or a service advertising the same serial.
    public func endpoint(services: String) -> String? {
        if platform == .android, let discovered = Self.advertisedAddress(serial: serial, services: services, stored: address) {
            return discovered
        }
        return Self.isLAN(address) ? address : nil
    }

    public static func advertisedAddress(serial: String, services: String, stored: String = "") -> String? {
        guard !serial.isEmpty, serial.lowercased() != "unknown" else { return nil }
        var legacy: Set<String> = []
        for line in services.split(whereSeparator: \.isNewline) {
            let fields = line.split(whereSeparator: \.isWhitespace)
            guard fields.count >= 3, let candidate = fields.last, Self.isLAN(String(candidate)) else { continue }
            let matches = fields[0].hasPrefix("adb-\(serial)-")
            let known = "\(fields[0]).\(fields[1])" == stored
            if fields[1] == "_adb-tls-connect._tcp", matches || known { return String(candidate) }
            // A classic ADB broadcast is only an address hint. Do not switch
            // a paired TLS session to another port. Recheck identity on attach.
            if fields[1] == "_adb._tcp", matches,
               known || (Self.isLAN(stored) && stored.split(separator: ":").last == candidate.split(separator: ":").last) {
                legacy.insert(String(candidate))
            }
        }
        return legacy.count == 1 ? legacy.first : nil
    }

    public static func isLAN(_ address: String) -> Bool {
        guard (try? LinkParser.address(address)) == address else { return false }
        let parts = LinkParser.hostPart(address).split(separator: ".").compactMap { Int($0) }
        guard parts.count == 4 else { return false }
        return parts[0] == 10 || (parts[0] == 192 && parts[1] == 168)
            || (parts[0] == 172 && (16...31).contains(parts[1]))
    }
}

public enum HistoryAction: String, Sendable {
    case connect = "连接", reconnect = "重连", find = "查找", rediscover = "重新查找"
    case check = "检测", recheck = "重新检测", guide = "查看指引", busy = "请稍候"

    public var requestsConnection: Bool { self == .connect || self == .reconnect }
}

public enum LinkAvailability: String, Sendable {
    case usbRequired = "需要 USB 连接"
    case usbReady = "可通过 USB 找回"
    case checking = "检测中"
    case unverified = "待核实"
    case reachable = "可连接"
    case unavailable = "暂不可达"
    case offline = "离线"
    case unknown = "未发现"
    case waiting = "等待设备上线"
    case authorization = "等待授权"
    case changed = "地址可能已变更"
    case detached = "已断开"
    case failed = "连接失败"
    case connecting = "连接中"

    public var action: HistoryAction {
        switch self {
        case .usbRequired: .check
        case .usbReady, .reachable, .unverified: .connect
        case .unavailable, .failed: .recheck
        case .offline, .unknown, .waiting: .find
        case .authorization: .guide
        case .changed: .rediscover
        case .detached: .reconnect
        case .checking, .connecting: .busy
        }
    }
}

public extension WirelessPeer {
    var connectionGuide: String {
        switch platform {
        case .android: "请解锁手机并确认调试授权。无线连接需在同一局域网开启无线调试，配对失效时请用「手动连接」重新配对。"
        case .harmonyOS: "请解锁手机并允许 HDC 调试。地址变化时可接 USB 后点击「查找设备」再转无线，或在「手动连接」输入当前地址和端口。"
        case .iPhone: "请解锁 iPhone，确认与 Mac 在同一局域网。若仍未发现，请用 USB 连接并信任此电脑，在访达中启用通过 Wi-Fi 显示此 iPhone。"
        }
    }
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
        query.isEmpty || name.localizedCaseInsensitiveContains(query) || cardTitle.localizedCaseInsensitiveContains(query) ||
            platform.rawValue.localizedCaseInsensitiveContains(query) || address.localizedCaseInsensitiveContains(query)
    }
}

/// Track verified connection transitions, not polling frequency. A second client
/// can forget a phone or update its address without a passive scan undoing it.
public struct ConnectionHistory {
    private var observed: [String: String] = [:]
    public init() {}

    public mutating func arrivals(_ connected: [some LinkDevice],
                                  incomplete: Set<DevicePlatform> = []) -> [WirelessPeer] {
        let peers = connected.compactMap { WirelessPeer.verified($0) }
        let wireless = Set(peers.filter { !$0.address.isEmpty }.map(\.id))
        var current: [String: String] = [:]
        var added: [WirelessPeer] = []
        for peer in peers {
            if peer.address.isEmpty && wireless.contains(peer.id) { continue }
            guard current[peer.id] == nil else { continue }
            current[peer.id] = peer.address
            if observed[peer.id] != peer.address && (observed[peer.id] == nil || !peer.address.isEmpty) {
                added.append(peer)
            }
        }
        for (id, address) in observed where current[id] == nil &&
            incomplete.contains(where: { id.hasPrefix($0.rawValue + "/") }) {
            current[id] = address
        }
        observed = current
        return added
    }

    public static func offline(_ history: [WirelessPeer], connected: [some LinkDevice]) -> [WirelessPeer] {
        let ids = Set(connected.compactMap { WirelessPeer.verified($0)?.id })
        return history.filter { !ids.contains($0.id) }
    }

    // Presentation only. A pending transport must not count as an authorized connection.
    public static func sidebarIdentity(_ device: some LinkDevice) -> String? {
        let serial: String?
        if device.platform == .iPhone {
            serial = device.id.hasPrefix("wifi:") ? String(device.id.dropFirst(5)) : device.id
        } else {
            serial = device.hardwareSerial ?? (device.transport == "USB" ? device.id : nil)
        }
        guard let serial, !serial.isEmpty, serial.lowercased() != "unknown",
              !serial.contains(where: \.isWhitespace) else { return nil }
        return device.platform.rawValue + "/" + serial
    }

    // Reuse labels only for a verified physical match, never for an IP alone.
    public static func savedName(_ device: some DeviceCardDevice, in history: [WirelessPeer]) -> String? {
        guard let id = sidebarIdentity(device), let peer = history.first(where: { $0.id == id }),
              !peer.platform.isPlaceholder(peer.name),
              peer.name != device.modelCode else { return nil }
        return peer.name
    }

    public static func sidebarPeers(_ history: [WirelessPeer], displayed: [some LinkDevice]) -> [WirelessPeer] {
        let ids = Set(displayed.compactMap { sidebarIdentity($0) })
        return history.filter { !ids.contains($0.id) }
    }

    // A listing can outlive its shell. Leave the saved card available for a
    // verified reconnect, without assigning its name or serial to this address.
    private static func unresolved(_ device: some LinkDevice, at peer: WirelessPeer) -> Bool {
        device.platform == peer.platform && device.state == "device" && device.isWireless &&
            !peer.address.isEmpty && device.id == peer.address && sidebarIdentity(device) == nil
    }

    // Forgetting the history card should not expose its previously hidden listing.
    // Discard only this search result, never use an address to disconnect a phone.
    public static func forgottenListings<D: LinkDevice>(_ listings: [D], previous: [WirelessPeer],
                                                        current: [WirelessPeer]) -> [D] {
        let retained = Set(current.map(\.id))
        let removed = previous.filter { !retained.contains($0.id) }
        guard !removed.isEmpty else { return [] }
        return listings.filter { row in removed.contains { unresolved(row, at: $0) } }
    }

    /// Presentation only. Keep the original USB and Wi-Fi rows for connection
    /// choices, capture guards and transport cleanup.
    public static func sidebarCandidates<D: LinkDevice>(_ available: [D], active: [D], history: [WirelessPeer]) -> [D] {
        let attached = Set(active.compactMap { sidebarIdentity($0) })
        var rows: [D] = []
        var positions: [String: Int] = [:]
        func rank(_ row: D) -> (Int, Int) {
            (row.state == "device" ? 2 : row.state == "unauthorized" ? 1 : 0, row.isWireless ? 1 : 0)
        }
        for row in available {
            guard let id = sidebarIdentity(row) else {
                if !history.contains(where: { unresolved(row, at: $0) }) { rows.append(row) }
                continue
            }
            if attached.contains(id) || (row.state == "offline" && history.contains { $0.id == id }) { continue }
            if let index = positions[id] {
                if rank(row) > rank(rows[index]) { rows[index] = row }
            } else {
                positions[id] = rows.count
                rows.append(row)
            }
        }
        return rows
    }

    public static func status(_ peer: WirelessPeer, last: LinkAvailability?, detached: Bool) -> LinkAvailability {
        if let last, [.connecting, .checking, .authorization, .changed, .unverified].contains(last) { return last }
        guard last == .reachable else { return .offline }
        return detached || peer.paused ? .detached : .reachable
    }

    public static func sidebarStatus(_ peer: WirelessPeer, last: LinkAvailability?, listed: Bool, detached: Bool,
                                     visible: [some LinkDevice]) -> LinkAvailability {
        if let last, last == .connecting || last == .checking { return last }
        // A live identity mismatch takes precedence over a passive address match.
        let occupants = visible.filter {
            $0.platform == peer.platform && $0.isWireless && $0.state == "device" && $0.id == peer.address
        }
        if occupants.compactMap({ sidebarIdentity($0) }).contains(where: { $0 != peer.id }) { return .changed }
        if occupants.contains(where: { unresolved($0, at: peer) }) { return .unverified }
        let reachable = listed && last != .changed && last != .authorization
        let recent = last == .unverified ? nil : last
        return status(peer, last: reachable ? .reachable : recent, detached: detached)
    }

    public enum Probe: Equatable {
        case result(LinkAvailability)
        case endpoint(String)
    }

    // A cached address alone cannot establish identity or authorization.
    public static func probe(_ peer: WirelessPeer, services: String, visible: [some LinkDevice]) -> Probe {
        if visible.contains(where: {
            $0.platform == peer.platform && $0.state == "unauthorized" &&
            ($0.hardwareSerial == peer.serial || (!$0.isWireless && $0.id == peer.serial) ||
             (peer.platform == .iPhone && $0.id == "wifi:" + peer.serial))
        }) { return .result(.authorization) }
        if peer.platform == .iPhone { return .result(.waiting) }
        guard let address = peer.endpoint(services: services) else { return .result(.unknown) }
        // HDC keeps Offline aliases after USB removal and tconn -remove.
        // They say nothing about the current owner of this endpoint.
        let occupants = visible.filter { $0.platform == peer.platform && $0.isWireless && $0.id == address &&
            !(peer.platform == .harmonyOS && $0.state == "offline") }
        if occupants.contains(where: { !unresolved($0, at: peer) && WirelessPeer($0)?.id != peer.id }) {
            return .result(.changed)
        }
        if occupants.contains(where: { unresolved($0, at: peer) }) { return .result(.unverified) }
        return .endpoint(address)
    }

    /// Explicit discovery may refresh an existing address but never create a
    /// peer or undo a local detach. Only accept one unambiguous, verified route.
    public static func refreshingHarmony(_ history: [WirelessPeer], from rows: [some LinkDevice],
                                         baseline: [WirelessPeer]) -> [WirelessPeer] {
        let sources = Dictionary(grouping: rows.compactMap { row -> WirelessPeer? in
            guard row.platform == .harmonyOS, row.isWireless, let peer = WirelessPeer(row),
                  LinkParser.identity(from: peer.serial) == peer.serial,
                  (try? LinkParser.address(peer.address)) == peer.address else { return nil }
            return peer
        }, by: \.id)
        return history.map { peer in
            guard let hits = sources[peer.id], let new = hits.first, new.address != peer.address,
                  hits.allSatisfy({ $0.address == new.address }),
                  baseline.contains(where: { $0.id == peer.id && $0.address == peer.address }) else { return peer }
            var refreshed = peer
            refreshed.address = new.address
            return refreshed
        }
    }

    public static func merging(_ peers: [WirelessPeer], into rows: [WirelessPeer]) -> [WirelessPeer] {
        let previous = Dictionary(rows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var seen = Set<String>()
        let fresh = peers.compactMap { peer -> WirelessPeer? in
            guard seen.insert(peer.id).inserted else { return nil }
            var entry = peer
            entry.paused = false
            if entry.address.isEmpty { entry.address = previous[peer.id]?.address ?? "" }
            if let old = previous[peer.id] {
                if entry.platform.isPlaceholder(entry.modelCode ?? "") { entry.modelCode = old.modelCode }
                let fallback = entry.platform.isPlaceholder(entry.name) || entry.name == entry.modelCode ||
                    (entry.platform == .iPhone && AppleModel.code(entry.name) != nil)
                if fallback && !old.platform.isPlaceholder(old.name) { entry.name = old.name }
            }
            return entry
        }
        return fresh + rows.filter { !seen.contains($0.id) }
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

    private var locks: URL { directory.appendingPathComponent("HistoryLocks", isDirectory: true) }

    // Keep this lease for the entire session, including pauses and recovery.
    // A process exit releases it even if the last status snapshot is stale.
    public func protect(_ identity: String) throws -> DeviceLease {
        do { return try DeviceLease(identity, directory: locks, exclusive: false) }
        catch { throw CommandError.failed("无法保护设备历史，请稍后重新连接。") }
    }

    /// The compare-and-update runs under the same file lock as forget/connect.
    /// A late scan cannot replace a fresher address published by the other app.
    @discardableResult
    public func refreshHarmony(from devices: [some LinkDevice], baseline: [WirelessPeer]) throws -> [WirelessPeer] {
        try edit { rows in
            rows = ConnectionHistory.refreshingHarmony(rows, from: devices, baseline: baseline)
        }
    }

    private func deletionLease(_ id: String) throws -> DeviceLease {
        do { return try DeviceLease(id, directory: locks, exclusive: true) }
        catch {
            throw CommandError.failed("设备正在使用或无法核实占用状态。请确认性能版和充电版均已断开后再忘记设备。")
        }
    }

    public func canForget(_ peer: WirelessPeer) -> Bool {
        (try? deletionLease(peer.id)) != nil
    }

    public func load() throws -> [WirelessPeer] { try edit { _ in } }

    @discardableResult
    public func update(adding peers: [WirelessPeer] = [], forgetting ids: Set<String> = [],
                       importOnly: Bool = false) throws -> [WirelessPeer] {
        // Hold all exclusive locks through the atomic write, including batch operations.
        let guards = try ids.sorted().map(deletionLease)
        defer { withExtendedLifetime(guards) {} }
        let result = try edit { rows in
            rows.removeAll { ids.contains($0.id) }
            guard !peers.isEmpty else { return }
            if importOnly {
                let existing = Set(rows.map(\.id))
                rows += ConnectionHistory.merging(peers, into: []).filter {
                    !existing.contains($0.id) && !DeviceLease.forgotten($0.id, directory: locks, since: .distantPast)
                }
            } else {
                rows = ConnectionHistory.merging(peers, into: rows)
            }
        }
        for lease in guards { lease.markForgotten() }
        return result
    }

    /// Drop stale search results in either client, including USB/Wi-Fi aliases.
    /// A subsequent explicit search starts a new visibility window.
    public func forgotten(_ device: some LinkDevice, since search: Date) -> Bool {
        guard let id = ConnectionHistory.sidebarIdentity(device) else { return false }
        return DeviceLease.forgotten(id, directory: locks, since: search)
    }

    // A client may have selected the phone again since the delete. Hold
    // the same history lock until private transport teardown completes.
    public func cleanupLease(_ device: some LinkDevice, since search: Date) -> DeviceLease? {
        guard device.isWireless, let id = ConnectionHistory.sidebarIdentity(device),
              let lease = try? deletionLease(id), forgotten(device, since: search),
              let rows = try? load(), !rows.contains(where: { $0.id == id }) else { return nil }
        return lease
    }

    /// Upgrade only legacy hardware labels for a matching device and ProductType.
    public func restoreAppleNames(from defaults: UserDefaults) throws {
        _ = try edit { rows in
            for i in rows.indices where rows[i].platform == .iPhone {
                let serial = rows[i].serial
                guard let model = defaults.string(forKey: "iosInfo.model." + serial),
                      model == rows[i].name,
                      let name = defaults.string(forKey: "iosInfo.name." + serial)?
                          .trimmingCharacters(in: .whitespacesAndNewlines),
                      !DevicePlatform.iPhone.isPlaceholder(name) else { continue }
                rows[i].modelCode = model
                rows[i].name = name
            }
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
        defer { _ = flock(fd, LOCK_UN) }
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
