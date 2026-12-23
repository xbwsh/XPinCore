import Foundation

public struct WirelessPortClosed: LocalizedError {
    public init() {}
    public var errorDescription: String? { "无线调试端口未开放。请手动开启无线调试，或通过 USB 点击「转无线」。" }
}

public protocol AndroidLink: ADBParsing {
    associatedtype Row: LinkDevice
    func sharedTransports() async throws -> [Row]
    func advertisedServices() async -> String
    func usbInfo(_ source: Row, command: String) async throws -> String
    func verifiedTransports(_ address: String) async throws -> [Row]
    func connect(address: String) async throws -> String
    func discardNewTransport(_ link: Row, address: String) async
}

private enum EndpointParser: HDCParsing {}

public extension AndroidLink {
    // Re-read the USB identity and address together. Never use an IP from a replaced phone.
    func usbEndpoint(_ source: Row, serial: String, fallback: UInt16) async throws -> String {
        let output = try await usbInfo(source, command: """
            printf 'XPIN_SERIAL=%s\\n' "$(getprop ro.serialno)"
            printf 'XPIN_PORT=%s\\n' "$(getprop service.adb.tcp.port)"
            ip -f inet addr show wlan0 2>/dev/null
            """)
        guard Self.hardwareSerial(from: output) == serial else {
            throw CommandError.failed("USB 设备身份已变化，请重新查找设备。")
        }
        guard let ip = Self.wifiIPv4(output), (try? EndpointParser.address(ip + ":5555")) != nil else {
            throw CommandError.failed("未读取到手机 Wi-Fi 地址，请检查手机和 Mac 是否连接同一 Wi-Fi。")
        }
        let port = Self.marketingName(from: output, key: "XPIN_PORT").flatMap(UInt16.init)
        return "\(ip):\(port.flatMap { $0 > 0 ? $0 : nil } ?? fallback)"
    }

    func resolveWireless(serial: String, usb: Row?, stored: String?) async throws -> Row {
        let shared = try await sharedTransports()
        if let service = shared.first(where: {
            $0.state == "device" && $0.id.hasPrefix("adb-\(serial)-") && $0.isWireless
        }) {
            return try await reconnect(address: service.id, serial: serial)
        }
        let advertised = WirelessPeer.advertisedAddress(serial: serial, services: await advertisedServices(),
                                                        stored: stored ?? "")
        let address: String
        if let usb {
            let fallback = stored?.split(separator: ":").last.flatMap { UInt16($0) } ?? 5555
            let current = try await usbEndpoint(usb, serial: serial, fallback: fallback)
            address = advertised.flatMap { Self.hostPart($0) == Self.hostPart(current) ? $0 : nil } ?? current
        } else if let candidate = advertised ?? stored, WirelessPeer.isLAN(candidate) {
            address = candidate
        } else {
            throw CommandError.failed("未找到有效无线地址，请接 USB 后重试或使用无线调试配对码。")
        }
        do {
            return try await reconnect(address: address, serial: serial)
        } catch let error as CommandError where error.localizedDescription.localizedCaseInsensitiveContains("connection refused") {
            throw WirelessPortClosed()
        }
    }

    func reconnect(address: String, serial: String) async throws -> Row {
        let before = try await verifiedTransports(address)
        if let existing = before.first(where: { $0.isWireless && $0.state == "device" && $0.hardwareSerial == serial }) { return existing }
        if before.contains(where: { $0.state == "unauthorized" }) {
            throw CommandError.failed("请解锁 Android 手机并确认无线调试授权后重试。")
        }
        guard !before.contains(where: { $0.id == address && $0.state != "offline" }) else {
            throw CommandError.failed("无线地址已占用，无法确认原设备。")
        }
        _ = try await connect(address: address)
        let after = try await verifiedTransports(address)
        guard let link = after.first(where: { $0.id == address && $0.state == "device" }) else {
            throw CommandError.failed("尚未确认无线连接，请检查手机的调试授权。")
        }
        guard link.hardwareSerial == serial else {
            // Never remove a shared transport or other ports of a different phone.
            await discardNewTransport(link, address: address)
            throw CommandError.failed("无线地址对应的设备身份不符或无法确认，请检查手机地址。")
        }
        return link
    }
}
