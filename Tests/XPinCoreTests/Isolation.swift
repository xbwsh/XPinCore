import Foundation
import Darwin
import Testing
@testable import XPinCore

private enum Android: ADBParsing {}
private enum Harmony: HDCParsing {}

@Test func wirelessPayloadRequiresIdentityFromTheSameShell() async throws {
    let body = "level: 15\nstatus: 2\n"
    let value = try await Android.verifiedRead("dumpsys battery", serial: "original") { command in
        #expect(command.contains("getprop ro.serialno"))
        #expect(command.hasSuffix("\ndumpsys battery"))
        return "XPIN_SERIAL=original\r\n" + body
    }
    #expect(value == body)
    for reply in [body, "XPIN_SERIAL=original", "XPIN_SERIAL=\n" + body, "XPIN_SERIAL=unknown\n" + body,
                  "XPIN_SERIAL=other\n" + body, body + "XPIN_SERIAL=original\n"] {
        await #expect(throws: ADBIdentityError.self) {
            try await Android.verifiedRead("dumpsys battery", serial: "original") { _ in reply }
        }
    }
    for serial in [nil, "", "unknown", "two lines\n"] {
        await #expect(throws: CommandError.self) {
            try await Android.verifiedRead("dumpsys battery", serial: serial) { _ in
                Issue.record("unverified connection was used")
                return ""
            }
        }
    }
}

@Test func usbNamesRequireAnUnambiguousSerial() {
    let usb = AndroidUSBNames(entries: [
        ("pad", " REDMI K Pad "), ("phone", "Android"), ("other", "Pixel 9"),
        ("duplicate", "Model A"), ("duplicate", "Model B"), ("duplicate", "Model A")
    ])
    #expect(usb.product(for: "pad") == "REDMI K Pad")
    #expect(usb.product(for: "other") == "Pixel 9")
    #expect(usb.product(for: "phone") == nil)
    #expect(usb.product(for: "duplicate") == nil)
    #expect(usb.product(for: "unknown") == nil)
}

@Test func endpointRules() throws {
    #expect(Android.normalizedConnectAddress(" 192.0.2.1 ") == "192.0.2.1:5555")
    #expect(Android.hostPart("[::1]:5555") == "[::1]")
    #expect(throws: CommandError.self) { try Harmony.address("192.0.2.1:5555 -remove") }
    #expect(try Harmony.address("192.0.2.1:5555") == "192.0.2.1:5555")
}

@Test func simultaneousReaders() throws {
    let key = "test-" + UUID().uuidString
    do {
        let readers = try [DeviceLease(key), DeviceLease(key)]
        defer { withExtendedLifetime(readers) {} }
        #expect(throws: CommandError.self) { try DeviceLease(key, exclusive: true) }
        _ = try DeviceLease(key + "-other", exclusive: true)
    }
    let writer = try DeviceLease(key, exclusive: true)
    defer { withExtendedLifetime(writer) {} }
    #expect(throws: CommandError.self) { try DeviceLease(key) }
}

private struct PeerFixture: ListedTransport {
    var adbSessionID: UUID? = nil
    var transportID: Int? = nil
    let id: String
    var platform = DevicePlatform.android
    var hardwareSerial: String? = "one"
    var name = "Test"
    var modelCode: String? = nil
    var state = "device"
    var isWireless = true
    var transport: String? { isWireless ? "Wi-Fi" : "USB" }
}

@Test func harmonyOnlyTrustsDeviceReportedHDCListeners() {
    let host = "192.0.2.8"
    let property = "XPIN_HDC_PORT=38457"
    let listener = "tcp 0 0 0.0.0.0:45678 0.0.0.0:* LISTEN 126/hdcd"
    #expect(Harmony.debugPort(property, host: host) == 38457)
    #expect(Harmony.debugPort(property + "\n" + listener, host: host) == 45678)
    #expect(Harmony.debugPort(listener.replacingOccurrences(of: "hdcd", with: "httpd"), host: host) == nil)
    #expect(Harmony.debugPort(listener.replacingOccurrences(of: "0.0.0.0:", with: "127.0.0.1:"), host: host) == nil)
    for invalid in ["0", "-1", "65536", "name", "1234;ls", "Get parameter failed"] {
        #expect(Harmony.debugPort("XPIN_HDC_PORT=" + invalid, host: host) == nil)
    }
}

@Test func harmonyManualAddressAndHiddenListener() throws {
    let host = "192.0.2.8"
    let saved = "192.0.2.3:38457"
    #expect(try Harmony.manualAddress("  \(host)\n") == "\(host):5555")
    #expect(try Harmony.manualAddress(host, previous: saved) == "\(host):38457")
    #expect(try Harmony.manualAddress("\(host):42721", previous: saved) == "\(host):42721")
    #expect(try Harmony.manualAddress(host, previous: "invalid:0") == "\(host):5555")
    #expect(throws: CommandError.self) { try Harmony.address(host) }
    for bad in ["", "1.2.3", "1.2.3.04", "\(host):", "\(host):0", "\(host):65536", "\(host) -remove"] {
        #expect(throws: CommandError.self) { try Harmony.manualAddress(bad, previous: saved) }
    }

    let hidden = """
        XPIN_HDC_PORT=Get parameter "persist.hdc.port" fail! errNum is:1002!
        tcp        0      0 0.0.0.0:5555        0.0.0.0:*         LISTEN      -
        tcp        0      0 127.0.0.1:38457     0.0.0.0:*         LISTEN      -
        tcp        0      0 \(host):9876         0.0.0.0:*         LISTEN
        tcp        0    188 \(host):5678         192.0.2.7:54321   ESTABLISHED -
        """
    let result = Harmony.debugListeners(hidden, host: host)
    #expect(result.port == nil)
    #expect(result.listening == [5555, 9876])
    #expect(Harmony.debugPort(hidden + "\nXPIN_HDC_PORT=38457 ", host: host) == 38457)
}

@Test func harmonyRefreshIsVerifiedAndCannotUndoDisconnectOrDeletion() throws {
    let serial = String(repeating: "a", count: 64)
    let old = PeerFixture(id: "192.168.2.1:5555", platform: .harmonyOS, hardwareSerial: serial)
    let next = PeerFixture(id: "192.0.2.22:45678", platform: .harmonyOS, hardwareSerial: serial, name: "temporary")
    var peer = try #require(WirelessPeer(old))
    var stale = old
    stale.state = "offline"
    stale.hardwareSerial = nil
    #expect(ConnectionHistory.probe(peer, services: "", visible: [stale]) == .endpoint(old.id))
    stale.state = "device"
    stale.hardwareSerial = String(repeating: "b", count: 64)
    #expect(ConnectionHistory.probe(peer, services: "", visible: [stale]) == .result(.changed))
    peer.paused = true
    let result = ConnectionHistory.refreshingHarmony([peer], from: [next], baseline: [peer])
    #expect(result.first?.paused == true && result.first?.address == next.id && result.first?.name == peer.name)
    var unknown = next
    unknown.hardwareSerial = nil
    #expect(ConnectionHistory.refreshingHarmony([peer], from: [unknown], baseline: [peer]) == [peer])
    #expect(ConnectionHistory.refreshingHarmony([peer], from: [old, next], baseline: [peer]) == [peer])

    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let perf = WirelessHistoryStore(directory: folder), charge = WirelessHistoryStore(directory: folder)
    let baseline = try perf.update(adding: [peer])
    try charge.refreshHarmony(from: [next], baseline: baseline)
    #expect(try perf.load().first?.address == next.id)
    let late = PeerFixture(id: "192.0.2.11:5555", platform: .harmonyOS, hardwareSerial: serial)
    try perf.refreshHarmony(from: [late], baseline: baseline)
    #expect(try charge.load().first?.address == next.id)
    try charge.update(forgetting: [peer.id])
    #expect(try perf.refreshHarmony(from: [next], baseline: baseline).isEmpty)
}

@Test func sidebarIdentityIsSeparateFromConnectionTrust() throws {
    var phone = PeerFixture(id: "wifi:one", platform: .iPhone, hardwareSerial: nil)
    let apple = try #require(WirelessPeer(phone))
    let android = try #require(WirelessPeer(PeerFixture(id: "192.168.1.2:5555")))
    phone.state = "unauthorized"
    #expect(ConnectionHistory.sidebarPeers([apple, android], displayed: [phone]) == [android])
    #expect(ConnectionHistory.offline([apple], connected: [phone]) == [apple])
    let unknown = PeerFixture(id: android.address, hardwareSerial: nil)
    #expect(ConnectionHistory.sidebarPeers([android], displayed: [unknown]) == [android])
}

@Test func sharedWirelessHistory() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let left = WirelessHistoryStore(directory: dir)
    let right = WirelessHistoryStore(directory: dir)
    var a = try #require(WirelessPeer(PeerFixture(id: "192.168.1.2:5555")))
    a.paused = true
    let b = try #require(WirelessPeer(PeerFixture(id: "wifi:demo", platform: .iPhone)))
    try left.update(adding: [a])
    try right.update(adding: [b])
    #expect(try left.load().map(\.paused) == [false, false])
    let moved = try #require(WirelessPeer(PeerFixture(id: "192.168.1.3:5555")))
    try left.update(adding: [moved])
    try right.update(adding: [a], importOnly: true)
    #expect(try right.load() == [moved, b])
    try right.update(forgetting: [a.id])
    #expect(try left.load() == [b])
    #expect(WirelessPeer(PeerFixture(id: "usb", isWireless: false)) == nil)
    #expect(WirelessPeer(PeerFixture(id: "192.168.1.2:5555", hardwareSerial: nil)) == nil)
}

@Test func captureIdentityAndPrivacy() throws {
    for key in ["ios:demo-iphone", "android:demo-android", "hdc:demo-harmony"] {
        let device = CaptureBeacon(key: key, kind: .performance)
        let fields = device.fields(1)
        #expect(!fields.values.contains(where: { $0.contains(key) }))
        #expect(Set(fields.keys) == ["app", "id", "tick", "v"])
        #expect(CaptureBeacon(name: device.session.uuidString, fields: fields) == device)
        #expect(device.matches(key))
        #expect(!device.matches(key + "-other"))
        #expect(device.token != CaptureBeacon(key: key, kind: .performance).token)
        #expect(CaptureBeacon(name: "invalid", fields: fields) == nil)
        var invalid = fields
        invalid["id"] = "bad"
        #expect(CaptureBeacon(name: device.session.uuidString, fields: invalid) == nil)
    }
}

@Test func captureExpiryAndOverlap() {
    let a = CaptureBeacon(key: "android:a", kind: .performance)
    let b = CaptureBeacon(key: "android:a", kind: .charging)
    var directory = CaptureDirectory()
    directory.receive(a, tick: 1, now: 0)
    directory.receive(b, tick: 1, now: 0)
    #expect(directory.entries.count == 2)
    directory.receive(b, tick: 2, now: 12)
    directory.receive(a, tick: 1, now: 17)
    directory.receive(a, tick: 0, now: 17)
    directory.update(visible: [a.session, b.session], now: 18)
    #expect(directory.entries.count == 1)
    #expect(directory.entries[b.session]?.beacon == b)
    directory.update(visible: [], now: 19)
    directory.update(visible: [], now: 20)
    #expect(directory.entries.count == 1)
    directory.update(visible: [], now: 21)
    #expect(directory.entries.isEmpty)
}

@Test func samplingCanSwitchBeforeCaptureProtectionExpires() {
    let active = CaptureBeacon(key: "hdc:a", kind: .performance)
    let other = CaptureBeacon(key: "hdc:b", kind: .performance)
    var directory = CaptureDirectory()
    directory.receive(active, tick: 1, now: 0)
    directory.receive(other, tick: 1, now: 0)
    #expect(directory.isVisible(.performance, for: "hdc:a", among: [active.session]))
    #expect(!directory.isVisible(.charging, for: "hdc:a", among: [active.session]))
    directory.update(visible: [other.session], now: 1)
    #expect(!directory.isVisible(.performance, for: "hdc:a", among: [other.session]))
    #expect(directory.entries[active.session] != nil)
    directory.update(visible: [other.session], now: 3)
    #expect(directory.entries[active.session] == nil)
    #expect(!directory.isVisible(.performance, for: "hdc:a", among: [active.session]))
}

@Test func privateRecoveryRequiresVerifiedIdentity() throws {
    let id = UUID()
    var phone = PeerFixture(id: "192.0.2.3:5555")
    let link = try #require(WirelessRecovery(phone, session: id, transport: 4))
    let shared = try #require(WirelessRecovery(phone, session: nil, transport: 4))
    #expect(shared.accepts(phone, session: nil, transport: 5))
    #expect(!shared.accepts(phone, session: id, transport: 5))
    #expect(!shared.shouldRetry(misses: 1, visible: [PeerFixture]()))
    #expect(link.accepts(phone, session: id, transport: 7))
    #expect(!link.accepts(phone, session: UUID(), transport: 7))
    #expect(!link.accepts(phone, session: nil, transport: 7))
    #expect(!link.accepts(phone, session: id, transport: nil))
    #expect(!link.shouldRetry(misses: 1, visible: [phone]))
    #expect((1...6).filter { link.shouldRetry(misses: $0, visible: [PeerFixture]()) } == [1, 3])
    phone.hardwareSerial = "replacement"
    #expect(!shared.accepts(phone, session: nil, transport: 5))
    #expect(!link.accepts(phone, session: id, transport: 7))
    phone.hardwareSerial = nil
    #expect(!link.accepts(phone, session: id, transport: 7))
    #expect(WirelessRecovery(phone, session: id, transport: 4) == nil)
    phone.isWireless = false
    phone.hardwareSerial = "one"
    #expect(WirelessRecovery(phone, session: id, transport: 4) == nil)
}

@Test func verifiedLocalDeviceHistory() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let first = WirelessHistoryStore(directory: dir)
    let second = WirelessHistoryStore(directory: dir)
    let otherUser = WirelessHistoryStore(directory: dir.appendingPathComponent("another-user"))
    let usb = PeerFixture(id: "usb-transport", isWireless: false)
    let wifi = PeerFixture(id: "192.168.1.8:5555")
    let other = PeerFixture(id: "192.168.1.9:5555", hardwareSerial: "two")
    var session = ConnectionHistory()
    #expect(session.arrivals([PeerFixture(id: "usb", state: "unauthorized", isWireless: false),
                              PeerFixture(id: "x", hardwareSerial: nil, isWireless: false),
                              PeerFixture(id: "a", hardwareSerial: "unknown")]).isEmpty)
    try first.update(adding: session.arrivals([usb]))
    let wired = try #require(second.load().first)
    #expect(wired.address.isEmpty && wired.endpoint(services: "") == nil)
    #expect(try otherUser.load().isEmpty)
    try second.update(adding: session.arrivals([usb, wifi]))
    let rows = try first.load()
    #expect(rows.count == 1 && rows.first?.address == wifi.id)
    #expect(ConnectionHistory.offline(rows, connected: [usb]).isEmpty)
    #expect(ConnectionHistory.offline(rows, connected: [wifi]).isEmpty)
    try first.update(adding: session.arrivals([wifi, other]))
    #expect(try second.load().map(\.serial) == ["two", "one"])
    #expect(session.arrivals([other, wifi]).isEmpty)
    let moved = PeerFixture(id: "192.168.1.10:5555")
    try second.update(adding: session.arrivals([other, moved]))
    try first.update(adding: [wired])
    #expect(try second.load().map(\.address) == [moved.id, other.id])
    try first.update(forgetting: [wired.id])
    try second.update(adding: session.arrivals([other, moved]))
    #expect(try first.load().map(\.serial) == ["two"])
    let phone = PeerFixture(id: "demo", platform: .iPhone, hardwareSerial: nil, isWireless: false)
    let network = PeerFixture(id: "wifi:demo", platform: .iPhone, hardwareSerial: nil)
    #expect(session.arrivals([phone, network]).map(\.address) == ["wifi:demo"])
    #expect(WirelessPeer.verified(phone)?.id == WirelessPeer(network)?.id)
}

@Test func historyActionsRespectDiscoveryAndIdentity() throws {
    let phone = PeerFixture(id: "192.168.1.9:5555")
    let peer = try #require(WirelessPeer(phone))
    let ios = try #require(WirelessPeer(PeerFixture(id: "wifi:demo", platform: .iPhone)))
    let usb = try #require(WirelessPeer.verified(PeerFixture(id: "one", isWireless: false)))
    #expect(ConnectionHistory.status(ios, last: nil, detached: false) == .offline)
    #expect(ConnectionHistory.status(usb, last: nil, detached: false) == .offline)
    #expect(ConnectionHistory.status(peer, last: .reachable, detached: true).action == .reconnect)
    #expect(ConnectionHistory.status(peer, last: .changed, detached: true).action == .rediscover)
    #expect(ConnectionHistory.status(usb, last: .authorization, detached: false).action == .guide)
    #expect(ConnectionHistory.probe(peer, services: "", visible: [PeerFixture(id: phone.id, hardwareSerial: "two")]) == .result(.changed))
    #expect(ConnectionHistory.probe(peer, services: "", visible: [PeerFixture(id: "one", state: "unauthorized", isWireless: false)]) == .result(.authorization))
    #expect(ConnectionHistory.probe(ios, services: "", visible: [phone]) == .result(.waiting))
    #expect(ConnectionHistory.probe(peer, services: "", visible: [phone]) == .endpoint(phone.id))
    for state in [LinkAvailability.unknown, .waiting, .failed, .changed, .authorization, .unavailable, .usbRequired] {
        #expect(!state.action.requestsConnection)
    }
}

@Test func appleNameMigrationPreservesIdentityAndNewerNames() throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
    defer {
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: dir)
    }
    let store = WirelessHistoryStore(directory: dir)
    var phone = PeerFixture(id: "wifi:demo", platform: .iPhone, name: "iPhone19,7")
    let old = try #require(WirelessPeer(phone))
    try store.update(adding: [old])
    defaults.set("iPhone18promax", forKey: "iosInfo.name.demo")
    defaults.set("iPhone17,1", forKey: "iosInfo.model.demo")
    try store.restoreAppleNames(from: defaults)
    #expect(try store.load() == [old])
    defaults.set("iPhone19,7", forKey: "iosInfo.model.demo")
    try store.restoreAppleNames(from: defaults)
    let renamed = try #require(store.load().first)
    #expect(renamed.name == "iPhone18promax" && renamed.id == old.id && renamed.address == old.address)
    #expect(renamed.modelCode == "iPhone19,7")
    #expect(try store.update(adding: [old]) == [renamed])
    phone.name = "新名字"
    phone.modelCode = "iPhone19,7"
    let fresh = try #require(WirelessPeer(phone))
    try store.update(adding: [fresh])
    try store.restoreAppleNames(from: defaults)
    #expect(try store.load() == [fresh])
}

@Test func localStatusDoesNotGrantConnection() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let perf = LocalConnections(.performance, directory: dir)
    let charge = LocalConnections(.charge, directory: dir)
    let now = Date()
    for platform in DevicePlatform.allCases {
        let device = PeerFixture(id: platform == .iPhone ? "wifi:one" : "192.168.1.8:5555", platform: platform)
        var peer = try #require(WirelessPeer(device))
        peer.paused = true
        let none: [PeerFixture] = []
        perf.publish([try #require(LocalConnections.Entry(device, testing: true))], now: now)
        let seen = charge.refreshed(now: now)
        #expect(seen.label(device) == "性能测试中")
        #expect(seen.candidates([peer], excluding: none) == [peer])
        #expect(seen.candidates([peer], excluding: [device]).isEmpty)
        #expect(seen.candidates([], excluding: none).isEmpty)
        #expect(charge.refreshed(now: now.addingTimeInterval(9)).label(device) == nil)
        charge.publish([try #require(LocalConnections.Entry(device, testing: false))], now: now)
        perf.publish([])
        #expect(charge.refreshed(now: now).label(device) == nil)
        #expect(perf.refreshed(now: now).label(device) == "充电已连接")
        charge.publish([try #require(LocalConnections.Entry(device, testing: true))], now: now)
        #expect(perf.refreshed(now: now).label(device) == "充电测试中")
        perf.publish([try #require(LocalConnections.Entry(device, testing: false))], now: now)
        #expect(charge.refreshed(now: now).label(device) == "性能已连接")
        #expect(ConnectionHistory.status(peer, last: .unavailable, detached: true) == .offline)
        #expect(!ConnectionHistory.status(peer, last: nil, detached: true).action.requestsConnection)
        let missing = await LocalConnections.missing([device]) { _ in [] }
        #expect(missing.contains(device))
        let present = await LocalConnections.missing([device]) { _ in [device] }
        #expect(present.isEmpty)
    }
    let usb = PeerFixture(id: "one", isWireless: false)
    perf.publish([try #require(LocalConnections.Entry(usb, testing: false))])
    let old = try #require(WirelessPeer(PeerFixture(id: "192.168.1.8:5555")))
    #expect(charge.refreshed().usbLabel(old) == "USB · 性能已连接")
    #expect(charge.refreshed().candidates([old], excluding: [PeerFixture]()).isEmpty)
}

@Test func inheritedDescriptorCannotExtendHistoryProtection() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = WirelessHistoryStore(directory: dir)
    let peer = try #require(WirelessPeer(PeerFixture(id: "192.168.1.2:5555")))
    _ = try store.update(adding: [peer])
    // Model the window between process creation and close-on-exec without
    // a timing race. A duplicated fd shares the same open file description.
    let inherited: Int32
    do {
        let reader = try store.protect(peer.id)
        defer { withExtendedLifetime(reader) {} }
        inherited = Darwin.dup(reader.descriptor)
        try #require(inherited >= 0)
        #expect(!store.canForget(peer))
    }
    defer { Darwin.close(inherited) }
    #expect(store.canForget(peer))
    #expect(try store.update(forgetting: [peer.id]).isEmpty)
}

@Test func historyProtectionSurvivesLossOfPresenceAndOneClientDisconnecting() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let left = WirelessHistoryStore(directory: dir)
    let right = WirelessHistoryStore(directory: dir)
    for platform in DevicePlatform.allCases {
        let wifi = PeerFixture(id: platform == .iPhone ? "wifi:one" : "192.168.1.2:5555", platform: platform)
        let peer = try #require(WirelessPeer(wifi))
        let usb = try #require(WirelessPeer.verified(PeerFixture(id: "one", platform: platform, isWireless: false)))
        let other = try #require(WirelessPeer.verified(PeerFixture(id: "two", platform: platform,
                                                                   hardwareSerial: "two", isWireless: false)))
        let original = try left.update(adding: [peer, other])
        #expect(right.canForget(peer))
        do {
            let first = try left.protect(usb.id)
            defer { withExtendedLifetime(first) {} }
            do {
                let second = try right.protect(peer.id)
                defer { withExtendedLifetime(second) {} }
                #expect(!left.canForget(peer))
                #expect(throws: (any Error).self) { try right.update(forgetting: [other.id, peer.id]) }
                #expect(try left.load() == original)
            }
            // No live snapshots are published while reconnecting.
            #expect(!right.canForget(peer))
            #expect(throws: (any Error).self) { try right.update(forgetting: [peer.id]) }
            #expect(try right.update(forgetting: [other.id]) == [peer])
        }
        #expect(right.canForget(peer))
        #expect(try right.update(forgetting: [peer.id]).isEmpty)
    }
}

@MainActor @Test func passiveWatchSeparatesAvailabilityFromSelection() async throws {
    for platform in DevicePlatform.allCases {
        let row = PeerFixture(id: platform == .iPhone ? "wifi:one" : "192.168.1.8:5555", platform: platform)
        let peer = try #require(WirelessPeer(row))
        var watch = TransportWatch<PeerFixture>()
        await watch.poll([], history: [peer]) { _ in [row] }
        #expect(watch.reachable == [peer.id])
        #expect(watch.missing.isEmpty)
        for _ in 0..<3 {
            await watch.poll([row], history: [peer]) { _ in throw URLError(.timedOut) }
            #expect(watch.missing.isEmpty && watch.checking == [row] && watch.reachable == [peer.id])
        }
        await watch.poll([row], history: [peer]) { _ in [] }
        #expect(watch.missing.isEmpty && watch.checking == [row])
        await watch.poll([row], history: [peer]) { _ in [row] }
        #expect(watch.missing.isEmpty && watch.checking.isEmpty)
        for _ in 0..<2 { await watch.poll([row], history: [peer]) { _ in [] } }
        #expect(watch.missing == [row] && watch.reachable.isEmpty)
        await watch.poll([], history: [peer]) { _ in [row] }
        #expect(watch.reachable == [peer.id] && watch.missing.isEmpty)
        let other = PeerFixture(id: row.id, platform: platform, hardwareSerial: "replacement")
        await watch.poll([row], history: [peer]) { _ in [other] }
        #expect(watch.missing == [row] && watch.reachable.isEmpty)
        await watch.poll([], history: []) { _ in Issue.record("queried forgotten device"); return [] }
        #expect(watch.reachable.isEmpty)
    }
}

@Test func forgottenResultsStayHiddenUntilAnExplicitNewSearch() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let left = WirelessHistoryStore(directory: dir), right = WirelessHistoryStore(directory: dir)
    for platform in DevicePlatform.allCases {
        let wifi = PeerFixture(id: platform == .iPhone ? "wifi:one" : "192.168.1.8:5555", platform: platform)
        let usb = PeerFixture(id: "one", platform: platform, isWireless: false)
        let other = PeerFixture(id: wifi.id, platform: platform, hardwareSerial: "two")
        let peer = try #require(WirelessPeer(wifi))
        let start = Date().addingTimeInterval(-1)
        try left.update(adding: [peer])
        do {
            let active = try right.protect(peer.id)
            defer { withExtendedLifetime(active) {} }
            #expect(throws: (any Error).self) { try left.update(forgetting: [peer.id]) }
            #expect(!right.forgotten(wifi, since: start))
        }
        try left.update(forgetting: [peer.id])
        #expect(right.forgotten(wifi, since: start))
        #expect(right.forgotten(usb, since: start))
        if platform != .iPhone { #expect(!right.forgotten(other, since: start)) }
        #expect(!right.forgotten(wifi, since: Date().addingTimeInterval(1)))
        #expect(try right.update(adding: [peer], importOnly: true).isEmpty)
        #expect(try right.update(adding: [peer]) == [peer])
        try right.update(forgetting: [peer.id])
    }
}

@MainActor @Test func incompleteWirelessScanStillConfirmsUSBRemoval() async {
    var usb = PeerFixture(id: "usb", platform: .iPhone)
    usb.isWireless = false
    let wifi = PeerFixture(id: "wifi:one", platform: .iPhone)
    var watch = TransportWatch<PeerFixture>()
    for _ in 0..<2 {
        await watch.pollSnapshot([usb, wifi], history: []) { _ in .init([], wifiComplete: false) }
    }
    #expect(watch.missing == [usb] && watch.checking == [wifi])
    await watch.pollSnapshot([usb, wifi], history: []) { _ in .init([wifi], wifiComplete: false) }
    #expect(watch.missing == [usb] && watch.checking.isEmpty)
}
