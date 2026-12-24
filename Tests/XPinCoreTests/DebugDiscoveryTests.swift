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
    #expect(try DebugDiscovery.automatic.hdcListArguments(bundled: true, owner: nil) { $0 == .hdc } == list)
    #expect(try DebugDiscovery.explicit.hdcListArguments(bundled: true, owner: nil) { _ in false } == list)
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
