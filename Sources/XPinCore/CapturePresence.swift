import CryptoKit
import Foundation
import Network
import os
import SwiftUI

public enum CaptureKind: String, Sendable {
    case performance = "perf"
    case charging = "charge"

    var label: String { self == .performance ? "性能测试" : "充电测试" }
}

// One random name per capture. Never put a device ID, package, or measurement in DNS.
struct CaptureBeacon: Equatable, Sendable {
    let session: UUID
    let kind: CaptureKind
    let token: String

    static func digest(_ key: String, session: UUID) -> String {
        let text = "XPin/1/\(session.uuidString)/\(key)"
        return Data(SHA256.hash(data: Data(text.utf8)).prefix(16)).base64EncodedString()
    }

    init(key: String, kind: CaptureKind) {
        session = UUID()
        self.kind = kind
        token = Self.digest(key, session: session)
    }

    init?(name: String, fields: [String: String]) {
        guard let session = UUID(uuidString: name), fields["v"] == "1",
              let kind = fields["app"].flatMap(CaptureKind.init(rawValue:)),
              let token = fields["id"], token.utf8.count == 24,
              Data(base64Encoded: token)?.count == 16 else { return nil }
        self.session = session
        self.kind = kind
        self.token = token
    }

    func fields(_ tick: UInt64) -> [String: String] {
        ["v": "1", "app": kind.rawValue, "id": token, "tick": String(tick)]
    }

    func matches(_ key: String) -> Bool { token == Self.digest(key, session: session) }
}

struct CaptureDirectory {
    struct Entry {
        let beacon: CaptureBeacon
        let tick: UInt64
        var expires: TimeInterval
    }

    private(set) var entries: [UUID: Entry] = [:]
    func isVisible(_ kind: CaptureKind, for key: String, among visible: Set<UUID>) -> Bool {
        entries.contains { id, entry in
            visible.contains(id) && entry.beacon.kind == kind && entry.beacon.matches(key)
        }
    }

    // Use local monotonic time. Replayed/cached TXT values never extend a lease.
    mutating func receive(_ beacon: CaptureBeacon, tick: UInt64, now: TimeInterval) {
        if let old = entries[beacon.session] {
            guard tick > old.tick, beacon == old.beacon else { return }
        } else if entries.count >= 512 { return }
        entries[beacon.session] = Entry(beacon: beacon, tick: tick, expires: now + 18)
    }

    mutating func update(visible: Set<UUID>, now: TimeInterval) {
        for (id, entry) in entries where !visible.contains(id) {
            entries[id]?.expires = min(entry.expires, now + 2)
        }
        entries = entries.filter { $0.value.expires > now }
    }
}

@MainActor
public final class CapturePresence: ObservableObject {
    public static let shared = CapturePresence()
    private static let service = "_xpin-cap._udp"
    private let queue = DispatchQueue(label: "XPinCore.capture", qos: .utility)
    private var browser: NWBrowser?
    private var timer: Task<Void, Never>?
    private var directory = CaptureDirectory()
    private var visible = Set<UUID>()
    // A late removal or cached TXT record must not show our own stopped capture.
    private var retired: [UUID: TimeInterval] = [:]
    private var local: [String: CaptureBeacon] = [:]
    private var listeners: [String: NWListener] = [:]
    private var failed = Set<String>()
    private var browsingFailed = false
    // Cleanup may run while AppKit is in a modal termination loop. Never wait
    // for the main actor from a transport's exclusive section.
    private struct Snapshot: Sendable {
        var peers: [UUID: CaptureBeacon] = [:]
        var unavailable = false
        var readyAfter: TimeInterval = 0
    }
    nonisolated private static let gate = OSAllocatedUnfairLock(initialState: Snapshot())
    private var tick: UInt64 = 0
    @Published private var peers: [UUID: CaptureBeacon] = [:]
    @Published public private(set) var unavailable = false
    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    private init() {}

    public func start() {
        guard timer == nil else { return }
        let warmup = now + 2
        Self.gate.withLock { $0.readyAfter = warmup }
        browse()
        timer = Task { [weak self] in
            var seconds = 0
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                guard let self else { return }
                seconds += 1
                self.refresh()
                if seconds % 5 == 0 { self.heartbeat() }
            }
        }
    }

    private func browse() {
        let net = NWBrowser(for: .bonjourWithTXTRecord(type: Self.service, domain: "local."), using: .udp)
        browser = net
        net.stateUpdateHandler = { [weak self, weak net] state in
            Task { @MainActor in
                guard let self, let net, self.browser === net else { return }
                switch state {
                case .ready: self.browsingFailed = false
                case .waiting: self.browsingFailed = true
                case .failed:
                    self.browsingFailed = true
                    self.browser = nil
                    net.cancel()
                default: break
                }
                self.refresh()
            }
        }
        net.browseResultsChangedHandler = { [weak self, weak net] results, _ in
            Task { @MainActor in
                guard let self, let net, self.browser === net else { return }
                var seen = Set<UUID>()
                for result in results {
                    guard case .service(let name, _, _, _) = result.endpoint,
                          case .bonjour(let txt) = result.metadata else { continue }
                    let fields = txt.dictionary
                    guard let beacon = CaptureBeacon(name: name, fields: fields),
                          let tick = fields["tick"].flatMap(UInt64.init),
                          self.retired[beacon.session] == nil,
                          !self.local.values.contains(beacon) else { continue }
                    seen.insert(beacon.session)
                    self.directory.receive(beacon, tick: tick, now: self.now)
                }
                self.visible = seen
                self.refresh()
            }
        }
        net.start(queue: queue)
    }

    private func refresh() {
        let time = now
        retired = retired.filter { $0.value > time }
        directory.update(visible: visible, now: time)
        let snapshot = directory.entries.mapValues(\.beacon)
        let problem = browsingFailed || !failed.isEmpty
        guard peers != snapshot || unavailable != problem else { return }
        Self.gate.withLock {
            $0.peers = snapshot
            $0.unavailable = problem
        }
        if peers != snapshot { peers = snapshot }
        if unavailable != problem { unavailable = problem }
    }

    public func set(_ key: String, kind: CaptureKind, active: Bool) {
        guard timer != nil, !key.isEmpty else { return }
        if active {
            guard local[key] == nil else { return }
            let beacon = CaptureBeacon(key: key, kind: kind)
            local[key] = beacon
            publish(key, beacon: beacon)
        } else {
            if let old = local.removeValue(forKey: key) { retired[old.session] = now + 60 }
            listeners.removeValue(forKey: key)?.cancel()
            failed.remove(key)
            refresh()
        }
    }

    private func service(for beacon: CaptureBeacon) -> NWListener.Service {
        NWListener.Service(name: beacon.session.uuidString, type: Self.service, domain: "local.",
                           txtRecord: NWTXTRecord(beacon.fields(tick)))
    }

    private func publish(_ key: String, beacon: CaptureBeacon) {
        do {
            let listener = try NWListener(using: .udp)
            listeners[key] = listener
            // Discovery only. No control channel or incoming device commands.
            listener.newConnectionHandler = { $0.cancel() }
            listener.stateUpdateHandler = { [weak self, weak listener] state in
                Task { @MainActor in
                    guard let self, let listener, self.listeners[key] === listener else { return }
                    switch state {
                    case .ready: self.failed.remove(key)
                    case .waiting: self.failed.insert(key)
                    case .failed:
                        self.failed.insert(key)
                        self.listeners.removeValue(forKey: key)?.cancel()
                    default: break
                    }
                    self.refresh()
                }
            }
            listener.service = service(for: beacon)
            listener.start(queue: queue)
        } catch {
            failed.insert(key)
            refresh()
        }
    }

    private func heartbeat() {
        tick &+= 1
        if browser == nil { browse() }
        for (key, beacon) in local {
            if let listener = listeners[key] { listener.service = service(for: beacon) }
            else { publish(key, beacon: beacon) }
        }
    }

    public func kinds(for key: String) -> Set<CaptureKind> {
        Set(peers.values.compactMap { $0.matches(key) ? $0.kind : nil })
    }

    /// Scheduling hint only. Destructive operations must still respect
    /// requireIdle, including its grace period after a beacon disappears.
    public func isVisible(_ kind: CaptureKind, for key: String) -> Bool {
        !browsingFailed && directory.isVisible(kind, for: key, among: visible)
    }

    public nonisolated static func requireIdle(_ key: String) throws {
        let snapshot = gate.withLock { $0 }
        guard ProcessInfo.processInfo.systemUptime >= snapshot.readyAfter else {
            throw CommandError.failed("正在检查局域网采集状态，请稍后再试。")
        }
        guard !snapshot.peers.values.contains(where: { $0.matches(key) }) else {
            throw CommandError.failed("其他 XPin 应用正在采集这台设备。可同时读取，请等对方结束后再重启调试服务。")
        }
        if snapshot.unavailable { throw CommandError.failed("局域网采集状态不可用，已保留现有连接。请检查本地网络权限。") }
    }
}

@MainActor
public struct CaptureNotice: View {
    @ObservedObject private var presence = CapturePresence.shared
    private let key: String
    public init(_ key: String) { self.key = key }
    public var body: some View {
        let kinds = presence.kinds(for: key)
        if !kinds.isEmpty {
            Label("其他端 · " + kinds.map(\.label).sorted().joined(separator: "、") + "采集中",
                  systemImage: "network")
                .font(.caption).foregroundStyle(XPin.brand)
                .help("允许同时采集。已保护手机调试服务和正在使用的 Harmony 连接。")
        } else if presence.unavailable {
            Label("局域网状态不可用", systemImage: "exclamationmark.triangle")
                .font(.caption).foregroundStyle(XPin.warning)
                .help("请检查本地网络权限。仍可使用已有连接采集。")
        }
    }
}

