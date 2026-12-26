import Darwin
import Foundation

/// A shared host belongs to the login session. Spawning even a daemonizing
/// client from the app can keep its Dock coalition alive after the window exits.
enum DebugHostLauncher {
    static func job(_ host: DebugDiscovery.Host, executable: URL, port: UInt16) -> [String: Any] {
        let address = "127.0.0.1:\(port)"
        let arguments: [String]
        var environment = [String: String]()
        switch host {
        case .adb:
            // ADB 36 rejects a hostname in -L. tcp:PORT binds loopback unless -a is supplied.
            arguments = ["-L", "tcp:\(port)", "server", "nodaemon"]
            environment["ADB_MDNS_AUTO_CONNECT"] = "0"
            environment["ADB_VENDOR_KEYS"] = ProcessInfo.processInfo.environment["ADB_VENDOR_KEYS"]
        case .hdc:
            arguments = ["-m", "-s", address]
            environment["OHOS_HDC_SERVER_PORT"] = String(port)
        }
        return [
            "Label": "local.xpin.debug.\(host).\(port).\(UUID().uuidString)",
            "ProgramArguments": [executable.path] + arguments,
            "EnvironmentVariables": environment,
            "RunAtLoad": true, "KeepAlive": false, "LaunchOnlyOnce": true
        ]
    }

    static func submit(_ description: [String: Any]) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: directory) }
        // No login item or persistent LaunchAgent. Never unload a shared host on exit.
        let file = directory.appendingPathComponent("host.plist")
        try PropertyListSerialization.data(fromPropertyList: description, format: .xml, options: 0).write(to: file)
        _ = try await Subprocess.run(URL(fileURLWithPath: "/bin/launchctl"),
                                     ["bootstrap", "gui/\(getuid())", file.path], timeout: 4)
    }

    static func ensure<T>(_ host: DebugDiscovery.Host, executable: URL, port: UInt16,
                          timeout: Duration = .seconds(6),
                          launch: ([String: Any]) async throws -> Void = submit,
                          probe: () async throws -> T?) async throws -> T {
        // Serialize cold starts across both apps. Recheck ownership under the lock.
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("local.xpin.debug.\(port).lock")
        let fd = open(file.path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
        let failure = CommandError.failed("\(String(describing: host).uppercased()) 服务未就绪，请检查设备连接诊断。")
        guard fd >= 0 else { throw failure }
        defer { close(fd) }
        let deadline = ContinuousClock.now + timeout
        while flock(fd, LOCK_EX | LOCK_NB) != 0 {
            guard errno == EWOULDBLOCK, ContinuousClock.now < deadline else { throw failure }
            try await Task.sleep(for: .milliseconds(100))
        }
        try Task.checkCancellation()
        if let existing = try await probe() { return existing }
        try Task.checkCancellation()
        guard ContinuousClock.now < deadline else { throw failure }
        try await launch(job(host, executable: executable, port: port))
        repeat {
            try await Task.sleep(until: min(deadline, ContinuousClock.now + .milliseconds(100)), clock: .continuous)
            if let ready = try await probe() { return ready }
        } while ContinuousClock.now < deadline
        throw failure
    }
}
