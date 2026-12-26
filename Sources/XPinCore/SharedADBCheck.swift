import Foundation
import Darwin

/// Query the shared server without invoking an ADB client that could restart it.
/// Only the independently managed private server bypasses this check.
public actor SharedADBCheck {
    public init() {}
    private var clientVersion: Int?
    static let incompatible = CommandError.failed("共享 ADB 版本不兼容或无法核实，已跳过访问以保护其他工具的连接。请使用与现有服务兼容的 ADB。")

    public static func version(_ reply: [UInt8]) throws -> Int {
        guard reply.count == 12, reply.starts(with: "OKAY0004".utf8),
              let value = Int(String(decoding: reply.suffix(4), as: UTF8.self), radix: 16),
              value > 0 else { throw incompatible }
        return value
    }

    static func localPort(_ env: [String: String]) throws -> UInt16 {
        guard env["ADB_SERVER_SOCKET"] == nil,
              ["localhost", "127.0.0.1"].contains(env["ANDROID_ADB_SERVER_ADDRESS"] ?? "127.0.0.1"),
              let port = UInt16(env["ANDROID_ADB_SERVER_PORT"] ?? "5037"), port > 0 else {
            throw Self.incompatible
        }
        return port
    }

    static func protocolVersion(_ executable: URL) async throws -> Int {
        let output = try await Subprocess.run(executable, ["version"], timeout: 2)
        guard let first = output.split(separator: "\n").first, first.hasPrefix("Android Debug Bridge version "),
              let number = first.split(separator: ".").last, let value = Int(number) else {
            throw incompatible
        }
        return value
    }

    private var closed = false
    public func close() { closed = true }

    @discardableResult
    public func validate(_ executable: URL, discovery: DebugDiscovery = .explicit) async throws -> Bool {
        guard !closed else { throw CancellationError() }
        let port = try Self.localPort(ProcessInfo.processInfo.environment)
        // Keep blocking socket I/O off the main actor and the sampling executor.
        if clientVersion == nil { clientVersion = try await Self.protocolVersion(executable) }
        // ADB can listen for several seconds before its first USB scan finishes.
        // This also applies when the other XPin app initiated the cold start.
        let allowStartup = discovery != .existingOnly
        func probe() async throws -> Int? {
            try await Task.detached(priority: .utility) {
                try Self.readVersion(port: port, allowStartup: allowStartup)
            }.value
        }
        var server = try await probe()
        if server == nil {
            guard discovery.allowsStart(.adb) else { return false }
            guard !closed else { throw CancellationError() }
            server = try await DebugHostLauncher.ensure(.adb, executable: executable, port: port, probe: probe)
        }
        try Task.checkCancellation()
        guard !closed else { throw CancellationError() }
        try Self.check(server: server, client: clientVersion)
        return true
    }

    public static func check(server: Int?, client: Int?) throws {
        if let server, server != client { throw incompatible }
    }

    public static func readVersion(port: UInt16, allowStartup: Bool = false) throws -> Int? {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw incompatible }
        defer { Darwin.close(fd) }
        var limit = allowStartup ? timeval(tv_sec: 5, tv_usec: 0) : timeval(tv_sec: 0, tv_usec: 500000)
        var one: Int32 = 1
        guard setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size)) == 0,
              setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size)) == 0,
              setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size)) == 0
        else { throw incompatible }
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        addr.sin_port = port.bigEndian
        let result = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        if result != 0 {
            if errno == ECONNREFUSED { return nil }
            throw incompatible
        }
        let request = Array("000chost:version".utf8)
        var response = [UInt8](repeating: 0, count: 12)
        guard Darwin.send(fd, request, request.count, 0) == request.count,
              Darwin.recv(fd, &response, 12, MSG_WAITALL) == 12 else { throw incompatible }
        return try version(response)
    }
}
