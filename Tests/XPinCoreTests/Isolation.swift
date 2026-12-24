import Foundation
import Testing
@testable import XPinCore

private enum Android: ADBParsing {}
private enum Harmony: HDCParsing {}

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

private struct PeerFixture: LinkDevice {
    let id: String
    var platform = DevicePlatform.android
    var hardwareSerial: String? = "one"
    let name = "Test"
    var state = "device"
    var isWireless = true
    var transport: String? { isWireless ? "Wi-Fi" : "USB" }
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

@Test func privateRecoveryRequiresVerifiedIdentity() throws {
    let id = UUID()
    var phone = PeerFixture(id: "192.0.2.3:5555")
    let link = try #require(WirelessRecovery(phone, session: id, transport: 4))
    #expect(WirelessRecovery(phone, session: nil, transport: 4) == nil)
    #expect(link.accepts(phone, session: id, transport: 7))
    #expect(!link.accepts(phone, session: UUID(), transport: 7))
    #expect(!link.accepts(phone, session: nil, transport: 7))
    #expect(!link.accepts(phone, session: id, transport: nil))
    #expect(!link.shouldRetry(misses: 1, visible: [phone]))
    #expect((1...6).filter { link.shouldRetry(misses: $0, visible: [PeerFixture]()) } == [1, 3])
    phone.hardwareSerial = "replacement"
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
    #expect(ConnectionHistory.status(ios, last: .reachable, detached: false).action == .find)
    #expect(ConnectionHistory.status(usb, last: nil, detached: false).action == .check)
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
