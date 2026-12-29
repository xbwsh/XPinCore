import Foundation
import Darwin
import os

/// The shared daemon may belong to another application. Use the common smart-socket
/// services directly. In particular, never run a version-negotiating adb client
/// against the public port, even after a successful probe (the owner can change).
public struct SharedADBHost: Sendable {
    let port: UInt16
    public let version: Int

    public static func supports(_ version: Int) -> Bool { version == 39 || version == 41 }

    public func devices() async throws -> String {
        try await query("host:devices-l", timeout: 6)
    }

    public func mdnsServices() async throws -> String {
        guard version == 41 else { return "" }
        return try await query("host:mdns:services", timeout: 3)
    }

    private func query(_ request: String, timeout: Double) async throws -> String {
        try await ADBStream.perform(timeout: timeout) { stream in
            try stream.query(port: port, request)
        }
    }

    public func device(_ serial: String, transportID: Int?) -> Device {
        Device(host: self, serial: serial, transportID: transportID)
    }

    public struct Device: Sendable {
        let host: SharedADBHost
        let serial: String
        let transportID: Int?

        private func service<T: Sendable>(_ name: String, timeout: Double,
                                          _ body: @escaping @Sendable (ADBStream) throws -> T) async throws -> T {
            try await ADBStream.perform(timeout: timeout) { stream in
                guard !serial.isEmpty, !serial.utf8.contains(0), try stream.connect(host.port) else {
                    throw CommandError.failed("共享 ADB 连接已变化，请重新查找设备。")
                }
                if let id = transportID {
                    guard id > 0 else { throw CommandError.failed("无效的 ADB 设备通道。") }
                    try stream.request("host:transport-id:\(id)")
                    // IDs can be reused after a daemon restart. Verify the mapping
                    // before sending anything to the selected device. Never retry
                    // a rejected ID by serial, which could select a new transport.
                    let owner = try ADBStream(deadline: stream.deadline, cancelled: stream.cancelled)
                        .query(port: host.port, "host-transport-id:\(id):get-serialno")
                    guard owner == serial else { throw CommandError.failed("ADB 设备已变化，请重新查找。") }
                } else {
                    try stream.request("host:transport:\(serial)")
                }
                try stream.request(name)
                return try body(stream)
            }
        }

        /// Shell v2 carries stdout, stderr and the exit code separately. Never
        /// replay a command on a short read or treat partial stdout as success.
        public func shell(_ command: String, timeout: Double) async throws -> String {
            try await service("shell,v2,raw:" + command, timeout: timeout) { stream in
                var stdout = Data(), stderr = Data()
                while true {
                    let frame = try stream.read(5)
                    let length = frame.littleEndianLength
                    guard length <= 64 * 1024 * 1024 - stdout.count - stderr.count else {
                        throw CommandError.failed("ADB 命令输出过大。")
                    }
                    switch frame[0] {
                    case 1: stdout += try stream.read(length)
                    case 2: stderr += try stream.read(length)
                    case 3 where length == 1:
                        let code = try stream.read(1)[0]
                        guard code == 0 else {
                            let message = [stderr, stdout].map { String(decoding: $0.prefix(4096), as: UTF8.self)
                                .trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }.joined(separator: "\n")
                            throw CommandError.failed(message.isEmpty ? "退出码 \(code)" : message)
                        }
                        return String(decoding: stdout, as: UTF8.self)
                    default: throw ADBStream.invalid
                    }
                }
            }
        }

        /// SEND v1 works across both server generations. Use it only for the
        /// small, session-specific archives created by XPin.
        public func pushArchive(_ file: URL, to path: String) async throws {
            guard path.hasPrefix("/data/local/tmp/xpin-"), path.hasSuffix(".zip"),
                  !path.contains(".."), !path.contains(","), !path.utf8.contains(0) else {
                throw CommandError.failed("无效的设备临时文件路径。")
            }
            try await service("sync:", timeout: 8) { stream in
                let input = try FileHandle(forReadingFrom: file)
                defer { try? input.close() }
                let name = Data("\(path),\(0o100644)".utf8)
                try stream.write(.sync("SEND", UInt32(name.count)) + name)
                while let data = try input.read(upToCount: 65536), !data.isEmpty {
                    try stream.write(.sync("DATA", UInt32(data.count)) + data)
                }
                try stream.write(.sync("DONE", UInt32(Date().timeIntervalSince1970)))
                let status = try stream.read(8)
                if status.starts(with: "FAIL".utf8), status.littleEndianLength <= 65536 {
                    throw CommandError.failed(String(decoding: try stream.read(status.littleEndianLength), as: UTF8.self))
                }
                guard status.starts(with: "OKAY".utf8) else { throw ADBStream.invalid }
            }
        }

        /// A direct device socket avoids creating or removing any shared forwards.
        public func recorder(channel: UUID, message: String) async throws -> String {
            try await service("localabstract:xpin-" + channel.uuidString.lowercased(), timeout: 6) { stream in
                try stream.write(Data(message.utf8))
                return try stream.textUntilEOF(limit: 8 * 1024 * 1024)
            }
        }

        /// Only the explicit USB-to-Wi-Fi confirmation can reach this operation.
        public func openConfirmedPort() async throws {
            guard host.version == 41 else {
                throw CommandError.failed("正在共用其他工具的 ADB。为保留现有连接，请在手机开启无线调试并用配对码连接，或继续使用 USB。")
            }
            _ = try await service("tcpip:5555", timeout: 10) { try $0.textUntilEOF(limit: 4096) }
        }
    }
}

private extension Data {
    var littleEndianLength: Int { suffix(4).reversed().reduce(0) { ($0 << 8) | Int($1) } }
    static func sync(_ type: String, _ value: UInt32) -> Data {
        var result = Data(type.utf8)
        Swift.withUnsafeBytes(of: value.littleEndian) { result.append(contentsOf: $0) }
        return result
    }
}

/// One local socket per command, never shared between samplers. Blocking work
/// runs on a dispatch queue with a single deadline for the entire exchange.
final class ADBStream {
    static let invalid = CommandError.failed("未收到完整有效的 ADB 响应。")
    private let fd: Int32
    let deadline: ContinuousClock.Instant
    let cancelled: OSAllocatedUnfairLock<Bool>

    init(deadline: ContinuousClock.Instant, cancelled: OSAllocatedUnfairLock<Bool> = .init(initialState: false)) throws {
        self.deadline = deadline
        self.cancelled = cancelled
        fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw Self.invalid }
    }

    deinit { Darwin.close(fd) }

    static func perform<T: Sendable>(timeout: Double, _ operation: @escaping @Sendable (ADBStream) throws -> T) async throws -> T {
        let cancelled = OSAllocatedUnfairLock(initialState: false)
        let deadline = ContinuousClock.now + .seconds(timeout)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .utility).async {
                    continuation.resume(with: Result {
                        try operation(ADBStream(deadline: deadline, cancelled: cancelled))
                    })
                }
            }
        } onCancel: {
            cancelled.withLock { $0 = true }
        }
    }

    func connect(_ port: UInt16) throws -> Bool {
        var yes: Int32 = 1
        guard fcntl(fd, F_SETFL, O_NONBLOCK) == 0, fcntl(fd, F_SETFD, FD_CLOEXEC) == 0,
              setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size)) == 0 else {
            throw Self.invalid
        }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        if result == 0 { return true }
        var code = errno
        if code == EINPROGRESS {
            try wait(POLLOUT)
            var length = socklen_t(MemoryLayout<Int32>.size)
            guard getsockopt(fd, SOL_SOCKET, SO_ERROR, &code, &length) == 0 else { throw Self.invalid }
        }
        if code == ECONNREFUSED { return false }
        guard code == 0 else { throw Self.invalid }
        return true
    }

    private func wait(_ events: Int32) throws {
        var descriptor = pollfd(fd: fd, events: Int16(events), revents: 0)
        while true {
            if cancelled.withLock({ $0 }) { throw CancellationError() }
            let remaining = ContinuousClock.now.duration(to: deadline)
            guard remaining > .zero else { throw CommandError.timeout }
            let ms = remaining >= .milliseconds(100) ? 100 : max(1, Int32(remaining.components.attoseconds / 1_000_000_000_000_000))
            let result = Darwin.poll(&descriptor, 1, ms)
            if result > 0 { return }
            if result < 0 && errno != EINTR { throw Self.invalid }
        }
    }

    func write(_ bytes: Data) throws {
        try bytes.withUnsafeBytes { buffer in
            var offset = 0
            while offset < buffer.count {
                try wait(POLLOUT)
                let n = Darwin.send(fd, buffer.baseAddress!.advanced(by: offset), buffer.count - offset, 0)
                if n < 0 && (errno == EAGAIN || errno == EINTR) { continue }
                guard n > 0 else { throw Self.invalid }
                offset += n
            }
        }
    }

    private func receive(_ buffer: UnsafeMutableRawPointer, count: Int) throws -> Int {
        while true {
            try wait(POLLIN)
            let n = Darwin.recv(fd, buffer, count, 0)
            if n < 0 && (errno == EAGAIN || errno == EINTR) { continue }
            guard n >= 0 else { throw Self.invalid }
            return n
        }
    }

    func read(_ count: Int) throws -> Data {
        var result = Data(count: count)
        try result.withUnsafeMutableBytes { buffer in
            var offset = 0
            while offset < count {
                let n = try receive(buffer.baseAddress!.advanced(by: offset), count: count - offset)
                guard n > 0 else { throw Self.invalid }
                offset += n
            }
        }
        return result
    }

    func textUntilEOF(limit: Int) throws -> String {
        var result = Data()
        var chunk = [UInt8](repeating: 0, count: 16384)
        while result.count <= limit {
            let n = try receive(&chunk, count: 16384)
            if n == 0 {
                guard !result.isEmpty, let text = String(data: result, encoding: .utf8) else { throw Self.invalid }
                return text
            }
            result.append(contentsOf: chunk.prefix(n))
        }
        throw Self.invalid
    }

    func query(port: UInt16, _ request: String) throws -> String {
        guard try connect(port) else { throw CommandError.failed("共享 ADB 已停止，请重新查找设备。") }
        try self.request(request)
        return try string()
    }

    func request(_ service: String) throws {
        let length = service.utf8.count
        guard length <= 0xffff, !service.utf8.contains(0) else { throw Self.invalid }
        try write(Data(String(format: "%04x", length).utf8) + Data(service.utf8))
        let status = try read(4)
        if status == Data("FAIL".utf8) { throw CommandError.failed(try string()) }
        guard status == Data("OKAY".utf8) else { throw Self.invalid }
    }

    private func string() throws -> String {
        let header = try read(4)
        guard let size = UInt16(String(decoding: header, as: UTF8.self), radix: 16) else { throw Self.invalid }
        return String(decoding: try read(Int(size)), as: UTF8.self)
    }
}
