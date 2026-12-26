import Foundation

/// Public Wi-Fi links may only rebind passively within the same ADB server. The client must read
/// the replacement's serial through its new pinned transport before resuming.
public struct WirelessRecovery: Sendable {
    public let session: UUID?
    public let address: String
    private let serial: String

    public init?(_ device: some LinkDevice, session: UUID?, transport: Int?) {
        guard device.platform == .android, device.isWireless,
              let transport, transport > 0, let serial = device.hardwareSerial,
              !serial.isEmpty, serial.lowercased() != "unknown",
              !device.id.isEmpty, !device.id.hasPrefix("-"),
              !device.id.contains(where: { $0.isWhitespace }) else { return nil }
        self.session = session
        self.address = device.id
        self.serial = serial
    }

    public func accepts(_ device: some LinkDevice, session: UUID?, transport: Int?) -> Bool {
        device.platform == .android && device.isWireless && device.state == "device" &&
        session == self.session && (transport ?? 0) > 0 &&
        device.id == address && device.hardwareSerial == serial
    }

    public func shouldRetry(misses: Int, visible: [some LinkDevice]) -> Bool {
        guard session != nil, misses == 1 || misses == 3 else { return false }
        return !visible.contains { $0.platform == .android &&
            ($0.id == address || ($0.isWireless && $0.hardwareSerial == serial)) }
    }
}
