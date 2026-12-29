import Foundation
import Darwin

public enum Subprocess {
    /// Fixed-size binary output stays in memory. Never decode untrusted bytes
    /// as diagnostics or spool them to the text runner's temporary files.
    public static func readExactly(_ executable: URL, _ arguments: [String], byteCount: Int,
                                   timeout: Double, environment: [String: String]? = nil) async throws -> Data {
        try await readBinary(executable, arguments, length: byteCount...byteCount,
                             timeout: timeout, environment: environment)
    }

    /// Encoded frames have variable lengths. Always bound the pipe before
    /// launching the tool and reject a partial read or an extra byte.
    public static func readBinary(_ executable: URL, _ arguments: [String], length: ClosedRange<Int>,
                                  timeout: Double, environment: [String: String]? = nil) async throws -> Data {
        try Task.checkCancellation()
        let byteCount = length.upperBound
        guard length.lowerBound > 0, byteCount <= 64 * 1024 * 1024, timeout.isFinite, timeout > 0 else {
            throw CommandError.failed("无效的设备数据长度或超时时间")
        }
        let pipe = Pipe()
        let reader = pipe.fileHandleForReading, writer = pipe.fileHandleForWriting
        defer { try? reader.close(); try? writer.close() }
        let fd = reader.fileDescriptor
        guard fcntl(fd, F_SETFL, O_NONBLOCK) != -1 else { throw CommandError.failed("无法读取设备数据") }
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        if let environment { process.environment = environment }
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = writer
        process.standardError = FileHandle.nullDevice
        try process.run()
        defer { if process.isRunning { _ = kill(process.processIdentifier, SIGKILL) } }
        try writer.close()

        // Keep one extra byte to reject overlong output. Nonblocking reads
        // let a stalled connection respond to cancellation and the deadline.
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        var data = Data(count: byteCount + 1)
        var offset = 0
        while true {
            try Task.checkCancellation()
            guard ProcessInfo.processInfo.systemUptime < deadline else { throw CommandError.timeout }
            let count = data.withUnsafeMutableBytes { buffer in
                Darwin.read(fd, buffer.baseAddress?.advanced(by: offset), buffer.count - offset)
            }
            if count > 0 {
                offset += count
                guard offset <= byteCount else { throw CommandError.failed("设备返回的数据过长") }
            } else if count == 0, !process.isRunning {
                guard process.terminationStatus == 0, length.contains(offset) else {
                    throw CommandError.failed("设备未返回完整数据")
                }
                data.count = offset
                return data
            } else if count == 0 || errno == EAGAIN || errno == EWOULDBLOCK {
                try await Task.sleep(for: .milliseconds(1))
            } else if errno != EINTR {
                throw CommandError.failed("读取设备数据失败")
            }
        }
    }

    public static func run(_ executable: URL, _ arguments: [String], timeout: Double, input: URL? = nil,
                    environment: [String: String]? = nil) async throws -> String {
        try Task.checkCancellation()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }

        let stdoutURL = directory.appendingPathComponent("stdout")
        let stderrURL = directory.appendingPathComponent("stderr")
        try Data().write(to: stdoutURL)
        try Data().write(to: stderrURL)
        let stdout = try FileHandle(forWritingTo: stdoutURL)
        defer { try? stdout.close() }
        let stderr = try FileHandle(forWritingTo: stderrURL)
        defer { try? stderr.close() }

        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        if let environment { process.environment = environment }
        process.standardOutput = stdout
        process.standardError = stderr
        let stdin = try input.map { try FileHandle(forReadingFrom: $0) }
        defer { try? stdin?.close() }
        process.standardInput = stdin ?? FileHandle.nullDevice
        try process.run()
        defer {
            if process.isRunning {
                _ = kill(process.processIdentifier, SIGKILL)
            }
        }

        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        while process.isRunning {
            guard ProcessInfo.processInfo.systemUptime < deadline else { throw CommandError.timeout }
            try await Task.sleep(for: .milliseconds(25))
        }
        guard process.terminationStatus == 0 else {
            let stderrMessage = (try? String(contentsOf: stderrURL, encoding: .utf8))?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let stdoutMessage = (try? String(contentsOf: stdoutURL, encoding: .utf8))?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let response = try? JSONDecoder().decode([String: String].self, from: Data(contentsOf: stdoutURL))
            if let error = response?["error"] { throw CommandError.failed(error) }
            let message = [stderrMessage, stdoutMessage].compactMap { $0 }.filter { !$0.isEmpty }
                .joined(separator: "\n")
            throw CommandError.failed(message.isEmpty ? "退出码 \(process.terminationStatus)" : message)
        }
        return try String(contentsOf: stdoutURL, encoding: .utf8)
    }
}

public enum CommandError: LocalizedError {
    case timeout
    case failed(String)

    public var errorDescription: String? {
        switch self {
        case .timeout: "设备命令超时"
        case .failed(let message): message
        }
    }
}
