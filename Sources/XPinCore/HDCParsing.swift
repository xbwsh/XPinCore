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
