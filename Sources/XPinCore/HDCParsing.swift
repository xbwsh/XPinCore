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
            throw CommandError.failed("请填写 Harmony 无线调试中的 IPv4 地址和端口，例如 192.168.1.20:5555。")
        }
        return raw
    }

    /// Some versions only expose a configured port, others identify the
    /// listening process. An unlabeled listener is not evidence of HDC.
    static func debugPort(_ output: String, host: String) -> UInt16? {
        var configured: UInt16?
        var listening = Set<UInt16>()
        for line in output.split(whereSeparator: \.isNewline) {
            if line.hasPrefix("XPIN_HDC_PORT="), let port = UInt16(line.dropFirst("XPIN_HDC_PORT=".count)), port > 0 {
                configured = port
            }
            let fields = line.split(whereSeparator: \.isWhitespace)
            guard fields.count >= 7, fields[0].hasPrefix("tcp"), fields[5] == "LISTEN",
                  fields.last?.hasSuffix("/hdcd") == true, let separator = fields[3].lastIndex(of: ":"),
                  ["0.0.0.0", "::", host].contains(String(fields[3][..<separator])),
                  let port = UInt16(fields[3][fields[3].index(after: separator)...]), port > 0 else { continue }
            listening.insert(port)
        }
        return listening.count == 1 ? listening.first : configured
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
