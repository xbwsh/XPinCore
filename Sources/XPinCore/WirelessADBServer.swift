import Foundation
import Darwin

/// Only new Wi-Fi transports live here. A client of the default ADB server
/// cannot tell whether another program has started using the same transport.
/// Own a foreground server on a private socket instead of disconnecting by IP.
public actor WirelessADBServer {
    private struct Session: Sendable {
        let id: UUID
        let directory: URL
        let process: Process
        var listener: ino_t?
        func removeDirectory() {
            _ = chmod(directory.path, 0o700)
            try? FileManager.default.removeItem(at: directory)
        }
        var socket: String { directory.appendingPathComponent("adb").path }
        var arguments: [String] { ["-L", "localfilesystem:" + socket] }
    }

    private let application: String
    private let executable: URL
    private var session: Session?
    private struct Client: Sendable {
        let cancel: @Sendable () -> Void
        let drain: @Sendable () async -> Void

        init<Output: Sendable>(_ task: Task<Output, Error>) {
            cancel = { task.cancel() }
            drain = { _ = await task.result }
        }
    }
    private var clients: [UUID: Client] = [:]
    private var stopping: Task<Void, Never>?
    private var closed = false

    public init(executable: URL, application: String) {
        self.application = application
        self.executable = executable
    }

    deinit {
        if let session {
            if session.process.isRunning { session.process.terminate() }
            session.removeDirectory()
        }
    }

    // Keep adb's normal pairing keys. Never claim USB devices, emulators or
    // automatically discovered devices in the second server.
    private static let environment: [String: String] = {
        var env = ProcessInfo.processInfo.environment
        for key in ["ADB_SERVER_SOCKET", "ANDROID_ADB_SERVER_ADDRESS", "ANDROID_ADB_SERVER_PORT", "ANDROID_SERIAL"] {
            env.removeValue(forKey: key)
        }
        for key in ["ADB_USB", "ADB_EMU", "ADB_MDNS", "ADB_MDNS_AUTO_CONNECT", "ADB_LOCAL_TRANSPORT_MAX_PORT"] {
            env[key] = "0"
        }
        return env
    }()

    public var runningID: UUID? {
        var info = stat()
        guard let session, session.process.isRunning, let listener = session.listener,
              lstat(session.socket, &info) == 0, info.st_ino == listener else { return nil }
        return session.id
    }

    public func start() async throws -> UUID {
        guard !closed, stopping == nil else { throw CancellationError() }
        if let session, !session.process.isRunning {
            session.removeDirectory()
            self.session = nil
        }
        if session == nil {
            // AF_UNIX paths are short on macOS. The user's normal temporary
            // directory can itself be longer than the socket path limit.
            let id = UUID()
            let directory = URL(fileURLWithPath: "/private/tmp/xpin-adb-\(id.uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
            let process = Process()
            let server = Session(id: id, directory: directory, process: process)
            process.executableURL = executable
            process.arguments = server.arguments + ["--one-device", "xpin-no-usb-\(id)", "server", "nodaemon"]
            process.environment = Self.environment
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            do { try process.run() } catch {
                try? FileManager.default.removeItem(at: directory)
                throw error
            }
            session = server
        }
        guard let server = session else { throw CancellationError() }
        for _ in 0..<120 {
            guard session?.id == server.id else { throw CancellationError() }
            // adb clients can try to unlink and rebind a temporarily busy
            // listener. Seal only our own socket directory until teardown.
            var info = stat()
            if session?.listener == nil, server.process.isRunning, lstat(server.socket, &info) == 0 {
                if (info.st_mode & S_IFMT) == S_IFSOCK, chmod(server.directory.path, 0o500) != 0 {
                    break
                }
                session?.listener = info.st_ino
            }
            if runningID == server.id { return server.id }
            if !server.process.isRunning { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        if session?.id == server.id { await stop() }
        throw CommandError.failed("无法启动 \(application) 的独立无线 ADB 服务，请检查 ADB 版本。")
    }

    private var recovering = Set<String>()

    /// Never start, restart, pair, disconnect, or touch the default server.
    /// A connect response is not evidence of identity. Wait for a fresh scan.
    public func retry(_ link: WirelessRecovery) async {
        guard let session = link.session, runningID == session, !Task.isCancelled,
              recovering.insert(link.address).inserted else { return }
        defer { recovering.remove(link.address) }
        _ = try? await run(on: session, ["connect", link.address], timeout: 2, input: nil)
    }

    public func run(on id: UUID, _ arguments: [String], timeout: Double, input: URL?) async throws -> String {
        try await withClient(on: id, arguments) { executable, args in
            try await Subprocess.run(executable, args, timeout: timeout, input: input, environment: Self.environment)
        }
    }

    public func readExactly(on id: UUID, _ arguments: [String], byteCount: Int, timeout: Double) async throws -> Data {
        try await withClient(on: id, arguments) { executable, args in
            try await Subprocess.readExactly(executable, args, byteCount: byteCount, timeout: timeout,
                                             environment: Self.environment)
        }
    }

    private func withClient<Output: Sendable>(
        on id: UUID, _ arguments: [String], operation: @escaping @Sendable (URL, [String]) async throws -> Output
    ) async throws -> Output {
        try Task.checkCancellation()
        guard let server = session, runningID == id else { throw CancellationError() }
        let request = UUID()
        let client = Task { try await operation(executable, server.arguments + arguments) }
        clients[request] = Client(client)
        defer { clients.removeValue(forKey: request) }
        let output = try await withTaskCancellationHandler {
            try await client.value
        } onCancel: {
            client.cancel()
        }
        guard runningID == id else { throw CancellationError() }
        return output
    }

    public func stop(permanently: Bool = false) async {
        if permanently { closed = true }
        if let stopping { await stopping.value; return }
        guard let server = session else { return }
        session = nil
        let pending = Array(clients.values)
        let cleanup = Task {
            // Drain clients before removing the listener. Otherwise a late
            // adb command can spawn a replacement server on the old socket.
            for client in pending { client.cancel() }
            for client in pending { await client.drain() }
            let process = server.process
            if process.isRunning { process.terminate() }
            for _ in 0..<40 where process.isRunning { try? await Task.sleep(for: .milliseconds(25)) }
            if process.isRunning { _ = kill(process.processIdentifier, SIGKILL) }
            server.removeDirectory()
        }
        stopping = cleanup
        await cleanup.value
        stopping = nil
    }
}
