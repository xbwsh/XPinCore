import Foundation
import IOKit

public protocol ADBParsing {}

/// Distinguish a reused or unverified transport from a single unavailable metric.
public struct ADBIdentityError: LocalizedError {
    public var errorDescription: String? { "Android 设备身份已变化或无法确认，已忽略本次读数。" }
}

// Read only the registry metadata. Discovery must not open a USB interface or run adb shell.
public struct AndroidUSBNames {
    private var names: [String: String] = [:]
    private var ambiguous = Set<String>()

    public init() {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOUSBHostDevice"), &iterator) == KERN_SUCCESS else { return }
        defer { IOObjectRelease(iterator) }
        while case let device = IOIteratorNext(iterator), device != 0 {
            defer { IOObjectRelease(device) }
            func property(_ key: String) -> String? {
                IORegistryEntryCreateCFProperty(device, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? String
            }
            if let serial = property("USB Serial Number"), let product = property("USB Product Name") {
                register(serial: serial, product: product)
            }
        }
    }

    init(entries: [(String, String)]) {
        for (serial, product) in entries { register(serial: serial, product: product) }
    }

    private mutating func register(serial: String, product: String) {
        let name = product.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !serial.isEmpty, serial.lowercased() != "unknown", !name.isEmpty, name != serial,
              name.rangeOfCharacter(from: .controlCharacters) == nil,
              !["android", "android phone", "android device", "adb", "mtp", "unknown"].contains(name.lowercased()) else { return }
        if let previous = names[serial], previous != name { ambiguous.insert(serial) }
        names[serial] = name
    }

    public func product(for serial: String) -> String? {
        ambiguous.contains(serial) ? nil : names[serial]
    }
}

public extension ADBParsing {
    static var nameProperties: [String] { [
        "ro.product.marketname",
        "ro.vivo.market.name",
        "ro.oppo.market.name",
        "ro.vendor.oplus.market.name",
        "ro.vendor.oplus.market.enname",
        "ro.oplus.market.name",
        "ro.product.market_name",
        "ro.config.marketing_name",
        "ro.semc.product.name",
        "ro.product.vendor.marketname",
        "ro.product.odm.marketname",
        "ro.product.system.marketname",
        "persist.sys.device_name",
    ] }

    static func hardwareSerial(from output: String) -> String? {
        for line in output.split(separator: "\n") {
            let text = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard text.hasPrefix("XPIN_SERIAL=") else { continue }
            let value = text.dropFirst("XPIN_SERIAL=".count)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !value.isEmpty, value.lowercased() != "unknown" { return value }
        }
        return nil
    }

    /// A restarted daemon can reuse both a TCP address and a transport ID.
    /// Read the identity and payload on one device shell, without an extra round trip.
    static func verifiedRead(_ command: String, serial: String?,
                             run: @Sendable (String) async throws -> String) async throws -> String {
        guard let serial, !serial.isEmpty, serial.lowercased() != "unknown",
              !serial.contains(where: \.isWhitespace) else {
            throw CommandError.failed("无法核实 Android 设备身份，请重新查找设备。")
        }
        let result = try await run("""
            printf 'XPIN_SERIAL=%s\\n' "$(getprop ro.serialno 2>/dev/null)"
            \(command)
            """)
        guard let end = result.firstIndex(where: \.isNewline),
              result[..<end] == "XPIN_SERIAL=\(serial)" else {
            throw ADBIdentityError()
        }
        return String(result[result.index(after: end)...])
    }

    static func marketingName(from output: String) -> String? {
        var values: [String: String] = [:]
        for line in output.split(separator: "\n") {
            let text = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let equals = text.firstIndex(of: "="), equals > text.startIndex else { continue }
            let key = String(text[..<equals])
            let value = text[text.index(after: equals)...].trimmingCharacters(in: .whitespacesAndNewlines)
            if !value.isEmpty { values[key] = value }
        }
        for key in nameProperties {
            if let value = values[key], !value.isEmpty { return value }
        }
        return nil
    }

    static func marketingName(from output: String, key: String) -> String? {
        for line in output.split(separator: "\n") {
            let text = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard text.hasPrefix(key + "=") else { continue }
            let value = text.dropFirst(key.count + 1)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !value.isEmpty, value.lowercased() != "unknown" { return value }
        }
        return nil
    }

    static func isWirelessSerial(_ serial: String) -> Bool {
        serial.contains(":") || serial.contains("_adb-tls-connect._tcp") || serial.hasSuffix("._adb._tcp")
    }

    static func normalizedConnectAddress(_ raw: String) -> String {
        let address = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !address.isEmpty, !address.contains(":") else { return address }
        return address + ":5555"
    }

    static func mdnsWirelessAddresses(_ output: String, excluding: Set<String> = [], requireTLS: Bool = false) -> [String] {
        mdnsWirelessServices(output, excluding: excluding, requireTLS: requireTLS).map(\.address)
    }

    static func mdnsWirelessServices(_ output: String, excluding: Set<String> = [],
                                     requireTLS: Bool = false) -> [(name: String, address: String)] {
        var seen = Set<String>()
        var services: [(String, String)] = []
        for line in output.split(separator: "\n") {
            let fields = line.split(whereSeparator: { $0.isWhitespace })
            guard fields.count >= 3 else { continue }
            let address = String(fields[fields.count - 1])
            let legacy = !requireTLS && fields[1] == "_adb._tcp" && fields[0].hasPrefix("adb-") && WirelessPeer.isLAN(address)
            guard fields[1] == "_adb-tls-connect._tcp" || legacy else { continue }
            // adb devices can list a service name instead of its IP address.
            let service = "\(fields[0]).\(fields[1])"
            guard address.contains(":"), !excluding.contains(service),
                  !isExcluded(address, excluding: excluding) else { continue }
            if seen.insert(address).inserted { services.append((service, address)) }
        }
        return services
    }

    static func wifiIPv4(_ output: String) -> String? {
        var interface = ""
        var preferred: String?
        var fallback: String?
        for rawLine in output.split(separator: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if !line.hasPrefix("inet ") && !line.hasPrefix("inet6 ") {
                if let colon = line.firstIndex(of: ":") {
                    let tail = line[line.index(after: colon)...]
                        .drop(while: { $0 == " " || $0 == "\t" })
                    if let end = tail.firstIndex(where: { $0 == ":" || $0 == " " || $0 == "<" }) {
                        let name = String(tail[..<end])
                        if !name.isEmpty { interface = name }
                    }
                }
            }
            guard !line.hasPrefix("inet6 "),
                  let range = line.range(of: #"(?<![0-9])(?:\d{1,3}\.){3}\d{1,3}(?![0-9])"#,
                                         options: .regularExpression) else { continue }
            let ip = String(line[range])
            if ip.hasPrefix("127.") { continue }
            if interface.localizedCaseInsensitiveContains("wlan") || interface.localizedCaseInsensitiveContains("wifi") {
                if preferred == nil { preferred = ip }
            } else if fallback == nil {
                fallback = ip
            }
        }
        return preferred ?? fallback
    }

    static func isExcluded(_ address: String, excluding: Set<String>) -> Bool {
        if excluding.contains(address) { return true }
        let host = hostPart(address)
        return excluding.contains(host) || excluding.contains { $0.hasPrefix(host + ":") }
    }

    static func hostPart(_ address: String) -> String {
        let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("["), let bracket = trimmed.firstIndex(of: "]") {
            return String(trimmed[...bracket])
        }
        guard let colon = trimmed.lastIndex(of: ":"), !trimmed[..<colon].contains(":") else { return trimmed }
        return String(trimmed[..<colon])
    }

    static func quote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
