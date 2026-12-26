import Foundation
import Testing
@testable import XPinCore

@Test func debugHostsStartOnlyOnDemand() {
    for host in [DebugDiscovery.Host.adb, .hdc] {
        #expect(!DebugDiscovery.automatic.allowsStart(host) { _ in false })
        #expect(DebugDiscovery.automatic.allowsStart(host) { _ in true })
        #expect(!DebugDiscovery.existingOnly.allowsStart(host) { _ in true })
        #expect(DebugDiscovery.explicit.allowsStart(host) { _ in false })
        #expect(!DebugDiscovery.matches(host, type: 255, subclass: host.rawValue, protocolID: 2))
        #expect(!DebugDiscovery.matches(host, type: 0, subclass: host.rawValue, protocolID: 1))
    }
    #expect(DebugDiscovery.matches(.adb, type: 255, subclass: 66, protocolID: 1))
    #expect(DebugDiscovery.matches(.hdc, type: 255, subclass: 80, protocolID: 1))
    #expect(!DebugDiscovery.matches(.adb, type: 255, subclass: 80, protocolID: 1))
    #expect(!DebugDiscovery.matches(.hdc, type: 255, subclass: 66, protocolID: 1))
}

@Test func harmonyBorrowAndCleanup() throws {
    let list = ["list", "targets", "-v"]
    #expect(try DebugDiscovery.automatic.hdcListArguments(bundled: true, owner: nil) { _ in false } == nil)
    #expect(try DebugDiscovery.automatic.hdcListArguments(bundled: true, owner: nil) { $0 == .hdc } == ["-p"] + list)
    #expect(try DebugDiscovery.explicit.hdcListArguments(bundled: true, owner: nil) { _ in false } == ["-p"] + list)
    #expect(try DebugDiscovery.existingOnly.hdcListArguments(bundled: true, owner: nil) { _ in true } == nil)
    #expect(try DebugDiscovery.existingOnly.hdcListArguments(bundled: true, owner: "hdc") { _ in false } == ["-p"] + list)
    #expect(try DebugDiscovery.automatic.hdcListArguments(bundled: false, owner: "hdc") { _ in false } == list)
    #expect(throws: CommandError.self) {
        try DebugDiscovery.explicit.hdcListArguments(bundled: true, owner: "other") { _ in true }
    }
}

@Test @MainActor func stopOwnDiscoveryOnly() async {
    let first = DiscoveryTasks(), second = DiscoveryTasks()
    var started = false
    let search = Task {
        await first.run {
            started = true
            try? await Task.sleep(for: .seconds(2))
            #expect(Task.isCancelled)
        }
    }
    while !started { await Task.yield() }
    first.shutdown()
    await search.value
    await first.run { Issue.record("search restarted after shutdown") }
    var otherRan = false
    await second.run { otherRan = true }
    #expect(otherRan)
}

@Test func sharedHostsAreSessionScoped() async throws {
    let tool = URL(fileURLWithPath: "/mock/tool")
    for host in [DebugDiscovery.Host.adb, .hdc] {
        let job = DebugHostLauncher.job(host, executable: tool, port: 1234)
        let args = host == .adb ? ["-L", "tcp:1234", "server", "nodaemon"] : ["-m", "-s", "127.0.0.1:1234"]
        #expect(job["ProgramArguments"] as? [String] == [tool.path] + args)
        #expect(job["KeepAlive"] as? Bool == false)
        #expect(job["LaunchOnlyOnce"] as? Bool == true)
        if host == .adb {
            #expect((job["EnvironmentVariables"] as? [String:String])?["ADB_MDNS_AUTO_CONNECT"] == "0")
        }
        let borrowed = try await DebugHostLauncher.ensure(host, executable: tool, port: 1234) { 42 }
        #expect(borrowed == 42)
    }
}

private actor HostFixture {
    private(set) var starts = 0
    private(set) var ready: Int?
    func start() { starts += 1; ready = starts }
    func crash() { ready = nil }
}

@Test func concurrentColdStartsAndRestart() async throws {
    for host in [DebugDiscovery.Host.adb, .hdc] {
        let fixture = HostFixture()
        let port = UInt16.random(in: 49152...65535)
        @Sendable func connect() async throws -> Int {
            try await DebugHostLauncher.ensure(host, executable: URL(fileURLWithPath: "/mock"),
                port: port, launch: { _ in
                    try await Task.sleep(for: .milliseconds(50))
                    await fixture.start()
                }, probe: { await fixture.ready })
        }
        async let first = connect()
        async let second = connect()
        let values = try await [first, second]
        #expect(values == [1, 1])
        #expect(await fixture.starts == 1)
        await fixture.crash()
        let restarted = try await connect()
        #expect(restarted == 2)
    }
}

@Test func failedAndCancelledColdStartsReleaseLock() async throws {
    let port = UInt16.random(in: 49152...65535)
    let tool = URL(fileURLWithPath: "/mock")
    for _ in 0..<2 {
        do {
            _ = try await DebugHostLauncher.ensure(.adb, executable: tool, port: port,
                launch: { _ in throw CommandError.timeout }, probe: { nil as Int? })
            Issue.record("unexpected launch success")
        } catch CommandError.timeout {}
    }
    do {
        _ = try await DebugHostLauncher.ensure(.adb, executable: tool, port: port,
            timeout: .milliseconds(40), launch: { _ in }, probe: { nil as Int? })
        Issue.record("missing readiness timeout")
    } catch CommandError.failed(_) {}
    let (started, signal) = AsyncStream<Void>.makeStream()
    let pending = Task {
        try await DebugHostLauncher.ensure(.adb, executable: tool, port: port,
            launch: { _ in signal.yield(()); signal.finish() }, probe: { nil as Int? })
    }
    for await _ in started { break }
    pending.cancel()
    do { _ = try await pending.value; Issue.record("ignored cancellation") }
    catch is CancellationError {}
    let reused = try await DebugHostLauncher.ensure(.adb, executable: tool, port: port,
        timeout: .seconds(1), probe: { 1 })
    #expect(reused == 1)
}

// Opt in on a Mac with a GUI login. No phone, debug port or installed host is touched.
@Test(.enabled(if: ProcessInfo.processInfo.environment["XPIN_TEST_LAUNCHD"] == "1"))
func launchdStartsIsolatedHost() async throws {
    let fm = FileManager.default
    let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try fm.createDirectory(at: dir, withIntermediateDirectories: false)
    defer { try? fm.removeItem(at: dir) }
    let tool = dir.appendingPathComponent("mock-host")
    try Data("#!/bin/sh\nprintf '%s' \"$*\" > \"$0.ready\"\n".utf8).write(to: tool)
    try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: tool.path)
    for host in [DebugDiscovery.Host.adb, .hdc] {
        let port = UInt16.random(in: 49152...65535)
        let marker = tool.appendingPathExtension("ready")
        var label: String?
        func cleanup() async {
            if let label {
                _ = try? await Subprocess.run(URL(fileURLWithPath: "/bin/launchctl"),
                    ["bootout", "gui/\(getuid())/\(label)"], timeout: 4)
            }
        }
        do {
            let reply = try await DebugHostLauncher.ensure(host, executable: tool, port: port,
                launch: { job in
                    label = job["Label"] as? String
                    try await DebugHostLauncher.submit(job)
                }, probe: { try? String(contentsOf: marker, encoding: .utf8) })
            #expect(reply.contains(host == .adb ? "tcp:\(port)" : "127.0.0.1:\(port)"))
            try fm.removeItem(at: marker)
        } catch { await cleanup(); throw error }
        await cleanup()
    }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["XPIN_TEST_ADB"] != nil))
func realADBListenerAcceptsFirstVersionRequest() async throws {
    let tool = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["XPIN_TEST_ADB"]))
    let port = UInt16.random(in: 49152...65535)
    let job = DebugHostLauncher.job(.adb, executable: tool, port: port)
    let args = try #require(job["ProgramArguments"] as? [String])
    let process = Process()
    process.executableURL = tool
    process.arguments = ["--one-device", "xpin-test-\(UUID())"] + args.dropFirst()
    process.environment = ProcessInfo.processInfo.environment.merging(
        job["EnvironmentVariables"] as? [String:String] ?? [:]) { _, value in value }
    process.standardError = FileHandle.nullDevice
    defer { if process.isRunning { process.terminate() } }
    let expected = try await SharedADBCheck.protocolVersion(tool)
    let version = try await DebugHostLauncher.ensure(.adb, executable: tool, port: port,
        launch: { _ in try process.run() },
        probe: { try SharedADBCheck.readVersion(port: port, allowStartup: true) })
    #expect(process.isRunning && version == expected)
}
