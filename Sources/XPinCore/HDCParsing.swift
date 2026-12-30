import Foundation

public protocol HDCParsing {}

public extension HDCParsing {
    static func identity(from data: String) -> String? {
        data.split(whereSeparator: \.isNewline).lazy.map {
            $0.trimmingCharacters(in: .whitespacesAndNewlines)
        }.first { $0.count == 64 && $0.allSatisfy(\.isHexDigit) && $0.contains(where: { $0 != "0" }) }?.lowercased()
    }

    static func address(_ input: String) throws -> String {
        let raw = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = raw.split(separator: ":", omittingEmptySubsequences: false)
        let octets = parts.first?.split(separator: ".", omittingEmptySubsequences: false) ?? []
        guard parts.count == 2, octets.count == 4,
              octets.allSatisfy({ UInt8($0).map(String.init) == String($0) }),
              let port = UInt16(parts[1]), port > 0, String(port) == parts[1] else {
            throw CommandError.failed("请检查 Harmony 无线调试地址，完整格式为 IPv4:端口，例如 192.168.1.20:5555。")
        }
        return raw
    }

    /// An explicit port always wins. A bare IP may reuse a verified phone's
    /// saved port. Keep address(_:) strict for stored keys and transport IDs.
    static func manualAddress(_ input: String, previous: String? = nil) throws -> String {
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.contains(":") { return try address(value) }
        let saved = previous.flatMap { try? address($0) }?.split(separator: ":").last
        return try address("\(value):\(saved ?? "5555")")
    }

    /// Some versions only expose a configured port, others identify the
    /// listening process. An unlabeled listener is not evidence of HDC.
    static func debugPort(_ output: String, host: String) -> UInt16? {
        debugListeners(output, host: host).port
    }

    internal static func debugListeners(_ output: String, host: String) -> (port: UInt16?, listening: Set<UInt16>) {
        var configured: UInt16?
        var listening = Set<UInt16>()
        var identified = Set<UInt16>()
        for line in output.split(whereSeparator: \.isNewline) {
            let line = line.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("XPIN_HDC_PORT="), let port = UInt16(line.dropFirst("XPIN_HDC_PORT=".count)), port > 0 {
                configured = port
            }
            let fields = line.split(whereSeparator: \.isWhitespace)
            guard fields.count >= 6, ["tcp", "tcp6"].contains(fields[0]), fields[5] == "LISTEN",
                  let separator = fields[3].lastIndex(of: ":"),
                  ["0.0.0.0", "::", host].contains(String(fields[3][..<separator])),
                  let port = UInt16(fields[3][fields[3].index(after: separator)...]), port > 0 else { continue }
            listening.insert(port)
            if fields.last?.hasSuffix("/hdcd") == true { identified.insert(port) }
        }
        return (identified.count == 1 ? identified.first : configured, listening)
    }

    static func wifiIPv4(_ output: String) -> String? {
        for line in output.split(whereSeparator: \.isNewline) {
            let words = line.split(whereSeparator: \.isWhitespace)
            guard let i = words.firstIndex(of: "inet"), i + 1 < words.count else { continue }
            var value = words[i + 1].prefix { $0 != "/" }
            if value.hasPrefix("addr:") { value = value.dropFirst(5) }
            guard (try? address("\(value):5555")) != nil, let first = value.split(separator: ".").first,
                  let octet = UInt8(first), octet > 0, octet != 127, octet < 224 else { continue }
            return String(value)
        }
        return nil
    }
}
