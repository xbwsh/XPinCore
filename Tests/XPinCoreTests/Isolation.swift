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
    let state = "device"
    var isWireless = true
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
