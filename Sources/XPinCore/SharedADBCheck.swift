import Foundation

/// Query the shared server without invoking an ADB client that could restart it.
public actor SharedADBCheck {
    public init() {}
    private var clientVersion: Int?
    static let incompatible = CommandError.failed("无法核实共享 ADB 版本，已保留其他工具的连接。请查看设备连接诊断。")

    public static func version(_ reply: [UInt8]) throws -> Int {
        guard reply.count == 12, reply.starts(with: "OKAY0004".utf8),
              reply.suffix(4).allSatisfy({ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) }),
              let value = Int(String(decoding: reply.suffix(4), as: UTF8.self), radix: 16),
              value > 0 else { throw incompatible }
        return value
    }

    static func localPort(_ env: [String: String]) throws -> UInt16 {
        guard env["ADB_SERVER_SOCKET"] == nil,
              ["localhost", "127.0.0.1"].contains(env["ANDROID_ADB_SERVER_ADDRESS"] ?? "127.0.0.1"),
              let port = UInt16(env["ANDROID_ADB_SERVER_PORT"] ?? "5037"), port > 0 else {
            throw CommandError.failed("共享 ADB 仅支持本机 TCP 端口，请检查 ADB 服务地址配置。")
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

    /// Clients using the adb executable still require an exact match.
    @discardableResult
    public func validate(_ executable: URL, discovery: DebugDiscovery = .explicit) async throws -> Bool {
        guard !closed else { throw CancellationError() }
        if clientVersion == nil { clientVersion = try await Self.protocolVersion(executable) }
        guard let host = try await resolve(executable, discovery: discovery) else { return false }
        try Self.check(server: host.version, client: clientVersion)
        return true
    }

    /// A separate API for callers that use only SharedADBHost's direct services.
    /// Obtaining this handle never authorizes invoking a CLI against the port.
    public func direct(_ executable: URL, discovery: DebugDiscovery = .existingOnly) async throws -> SharedADBHost? {
        guard let host = try await resolve(executable, discovery: discovery) else { return nil }
        guard SharedADBHost.supports(host.version) else {
            throw CommandError.failed("暂不支持共享 ADB 协议 \(host.version)，已保留其他工具的连接。可改用独立无线连接。")
        }
        return host
    }

    private func resolve(_ executable: URL, discovery: DebugDiscovery) async throws -> SharedADBHost? {
        guard !closed else { throw CancellationError() }
        let port = try Self.localPort(ProcessInfo.processInfo.environment)
        // A cold-starting daemon can listen before its first USB scan finishes.
        let timeout = discovery == .existingOnly ? 0.5 : 5.0
        func probe() async throws -> Int? {
            try await ADBStream.perform(timeout: timeout) { try Self.readVersion(port: port, stream: $0) }
        }
        let server: Int
        if let existing = try await probe() {
            server = existing
        } else {
            guard discovery.allowsStart(.adb) else { return nil }
            guard !closed else { throw CancellationError() }
            server = try await DebugHostLauncher.ensure(.adb, executable: executable, port: port, probe: probe)
        }
        try Task.checkCancellation()
        guard !closed else { throw CancellationError() }
        return SharedADBHost(port: port, version: server)
    }

    public static func check(server: Int?, client: Int?) throws {
        if let server, server != client {
            guard let client else { throw incompatible }
            throw CommandError.failed("共享 ADB 版本不兼容（客户端 \(client)，服务端 \(server)），已保留其他工具的连接。")
        }
    }

    public static func readVersion(port: UInt16, allowStartup: Bool = false) throws -> Int? {
        try readVersion(port: port, stream: ADBStream(deadline: .now + .milliseconds(allowStartup ? 5000 : 500)))
    }

    private static func readVersion(port: UInt16, stream: ADBStream) throws -> Int? {
        do {
            guard try stream.connect(port) else { return nil }
            try stream.write(Data("000chost:version".utf8))
            return try version(Array(stream.read(12)))
        } catch is CancellationError { throw CancellationError() }
        catch CommandError.timeout { throw CommandError.failed("共享 ADB 版本探测超时，已保留其他工具的连接。") }
        catch { throw incompatible }
    }
}
