import Foundation
import Darwin

/// Local presentation only. No pairing credentials, server handles or connection commands.
public struct LocalConnections: Equatable, Sendable {
    public enum Client: String, Codable, Sendable {
        case performance, charge
        var other: Self { self == .charge ? .performance : .charge }
    }

    public struct Entry: Codable, Equatable, Sendable {
        public let peer: WirelessPeer
        let testing: Bool

        public init?(_ device: some LinkDevice, testing: Bool) {
            guard let peer = WirelessPeer.verified(device) else { return nil }
            self.peer = peer
            self.testing = testing
        }
    }

    private struct Snapshot: Codable {
        let pid: Int32
        let time: Date
        let entries: [Entry]
    }

    private let client: Client
    private let directory: URL
    private var entries: [Entry] = []
    public init(_ client: Client, directory: URL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/XPinCore", isDirectory: true)) {
        self.client = client
        self.directory = directory
    }

    private func file(_ owner: Client) -> URL {
        directory.appendingPathComponent("live-\(owner.rawValue).json")
    }

    private func read(_ owner: Client) -> Snapshot? {
        guard let data = try? Data(contentsOf: file(owner)) else { return nil }
        return try? JSONDecoder().decode(Snapshot.self, from: data)
    }

    public func publish(_ links: [Entry], now: Date = Date()) {
        if links.isEmpty {
            if read(client)?.pid == getpid() { try? FileManager.default.removeItem(at: file(client)) }
            return
        }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            let data = try JSONEncoder().encode(Snapshot(pid: getpid(), time: now, entries: links))
            try data.write(to: file(client), options: .atomic)
        } catch { NSLog("无法同步本机设备状态 %@", error.localizedDescription) }
    }

    public func refreshed(now: Date = Date()) -> Self {
        var result = self
        result.entries = []
        if let snapshot = read(client.other), snapshot.pid > 0, kill(snapshot.pid, 0) == 0,
           (0..<8).contains(now.timeIntervalSince(snapshot.time)) {
            result.entries = snapshot.entries
        }
        return result
    }

    private func matches(_ device: some LinkDevice, _ peer: WirelessPeer) -> Bool {
        if let identity = ConnectionHistory.sidebarIdentity(device) { return identity == peer.id }
        return device.platform == peer.platform && device.isWireless && device.id == peer.address
    }

    public func label(_ device: some LinkDevice) -> String? {
        guard let entry = entries.first(where: { matches(device, $0.peer) }) else { return nil }
        return label(entry)
    }

    public func usbLabel(_ peer: WirelessPeer) -> String? {
        guard let entry = entries.first(where: { $0.peer.id == peer.id && $0.peer.address.isEmpty }) else { return nil }
        return "USB · " + label(entry)
    }

    public func isTesting(_ peer: WirelessPeer) -> Bool {
        entries.contains { $0.peer.id == peer.id && $0.testing }
    }

    private func label(_ entry: Entry) -> String {
        let name = client.other == .performance ? "性能" : "充电"
        return name + (entry.testing ? "测试中" : "已连接")
    }

    // Require a local history match. A heartbeat cannot re-add a forgotten phone or redirect a dial.
    public func candidates<D: LinkDevice>(_ history: [WirelessPeer], excluding active: [D]) -> [WirelessPeer] {
        history.filter { peer in
            !peer.address.isEmpty && entries.contains { $0.peer.id == peer.id && $0.peer.address == peer.address }
                && !active.contains { matches($0, peer) }
        }
    }

    public func candidate(_ device: some LinkDevice, in peers: [WirelessPeer]) -> WirelessPeer? {
        peers.first { matches(device, $0) }
    }
}

public protocol ListedTransport: LinkDevice, Hashable, Sendable {
    var adbSessionID: UUID? { get }
    var transportID: Int? { get }
}

public extension LocalConnections {
    /// Only revalidate transports already selected or displayed. Never admit new rows here.
    @MainActor static func missing<D: ListedTransport>(
        _ watched: [D], list: @MainActor (DevicePlatform) async throws -> [D]
    ) async -> Set<D> {
        var missing = Set<D>()
        for (platform, rows) in Dictionary(grouping: watched, by: \.platform) {
            guard !Task.isCancelled else { break }
            guard let current = try? await list(platform) else { continue }
            for row in rows {
                let found = current.contains { device in
                    device.state == "device" && device.id == row.id && device.isWireless == row.isWireless &&
                    (device.hardwareSerial == nil || row.hardwareSerial == nil || device.hardwareSerial == row.hardwareSerial) &&
                    (platform != .android || (row.adbSessionID == device.adbSessionID &&
                        (row.transportID == nil || row.transportID == device.transportID)))
                }
                if !found { missing.insert(row) }
            }
        }
        return missing
    }
}

/// Passive observations only. A listed endpoint is a reason to offer an
/// explicit connection, never authorization to attach or start a reader.
public struct TransportWatch<D: ListedTransport> {
    public init() {}
    private var lastMissing = Set<D>()
    private var lastSeen = Set<String>()
    public private(set) var reachable = Set<String>()
    public private(set) var missing = Set<D>()
    public private(set) var checking = Set<D>()

    @MainActor public mutating func poll(_ watched: [D], history: [WirelessPeer],
        list: @MainActor (DevicePlatform) async throws -> [D]) async {
        await pollSnapshot(watched, history: history) { platform in
            Snapshot(try await list(platform))
        }
    }

    public struct Snapshot {
        let devices: [D]
        let usbComplete: Bool
        let wifiComplete: Bool
        public init(_ devices: [D], usbComplete: Bool = true, wifiComplete: Bool = true) {
            self.devices = devices
            self.usbComplete = usbComplete
            self.wifiComplete = wifiComplete
        }
    }

    @MainActor public mutating func pollSnapshot(_ watched: [D], history: [WirelessPeer],
        list: @MainActor (DevicePlatform) async throws -> Snapshot) async {
        let peers = history.filter { !$0.address.isEmpty }
        let platforms = Set(watched.map(\.platform) + peers.map(\.platform))
        var snapshots = [DevicePlatform: Snapshot]()
        for platform in platforms {
            guard !Task.isCancelled else { return }
            snapshots[platform] = try? await list(platform)
        }
        guard !Task.isCancelled else { return }
        // A failed query provides no evidence of loss or recovery.
        let rows = snapshots.mapValues(\.devices)
        let unmatched = await LocalConnections.missing(watched) { rows[$0] ?? [] }
        let unknown = unmatched.filter { row in
            guard let scan = snapshots[row.platform] else { return true }
            return row.isWireless ? !scan.wifiComplete : !scan.usbComplete
        }
        let absent = unmatched.subtracting(unknown)
        let seen = Set(peers.compactMap { peer -> String? in
            guard let matches = rows[peer.platform]?.filter({
                $0.isWireless && $0.id == peer.address && $0.state == "device"
            }), !matches.isEmpty, matches.allSatisfy({
                $0.hardwareSerial == nil || $0.hardwareSerial == peer.serial
            }) else { return nil }
            return peer.id
        })
        // Do not give an address reassigned to a different phone a grace period.
        let conflicts = Set(unmatched.filter { row in
            guard let serial = row.hardwareSerial else { return false }
            return rows[row.platform]?.contains {
                $0.id == row.id && $0.state == "device" && $0.hardwareSerial != nil && $0.hardwareSerial != serial
            } == true
        })
        missing = absent.intersection(lastMissing).union(conflicts).union(missing.intersection(unknown))
        checking = absent.union(unknown).subtracting(missing)
        lastMissing = absent.union(lastMissing.intersection(unknown))
        let retained = peers.filter { peer in
            lastSeen.contains(peer.id) && rows[peer.platform]?.contains {
                $0.id == peer.address && ($0.state == "unauthorized" ||
                    ($0.hardwareSerial != nil && $0.hardwareSerial != peer.serial))
            } != true
        }
        let unresolved = Set(peers.filter { peer in
            snapshots[peer.platform]?.wifiComplete != true && rows[peer.platform]?.contains { $0.id == peer.address } != true
        }.map(\.id))
        reachable = seen.union(retained.map(\.id)).union(reachable.intersection(unresolved))
        lastSeen = seen.union(lastSeen.intersection(unresolved))
    }
}
