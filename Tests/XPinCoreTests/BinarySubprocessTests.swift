import Foundation
import Testing
@testable import XPinCore

private func binary(_ command: String, count: Int = 4, timeout: Double = 2) async throws -> Data {
    try await Subprocess.readExactly(URL(fileURLWithPath: "/bin/sh"), ["-c", command],
                                     byteCount: count, timeout: timeout)
}

@Test func binaryCommandsPreserveOnlyExactStandardOutput() async throws {
    let bytes = try await binary(#"printf '\000\377\015\012'; echo warning >&2"#)
    #expect(bytes == Data([0, 255, 13, 10]))
    let large = try await binary("exec /bin/dd if=/dev/zero bs=65536 count=32", count: 2_097_152)
    #expect(large == Data(count: 2_097_152))
    for command in ["printf abc", "printf abcde", "printf abcd; exit 1", "exec /usr/bin/yes secret"] {
        await #expect(throws: CommandError.self) { try await binary(command) }
    }
    await #expect(throws: CommandError.self) { try await binary("exit 0", count: Int.max) }
}

@Test func binaryCommandsStopDuringStalls() async throws {
    let hung = "printf abcd; exec /bin/sleep 10"
    do {
        _ = try await binary(hung, timeout: 0.1)
        Issue.record("timeout missing after a complete payload with a stalled sender")
    } catch CommandError.timeout {}
    let pending = Task { try await binary(hung) }
    try await Task.sleep(for: .milliseconds(60))
    pending.cancel()
    await #expect(throws: CancellationError.self) { try await pending.value }
}

@Test func binaryCommandsBoundEncodedFrames() async throws {
    func read(_ script: String, length: ClosedRange<Int> = 3...5) async throws -> Data {
        try await Subprocess.readBinary(URL(fileURLWithPath: "/bin/sh"), ["-c", script],
                                        length: length, timeout: 2)
    }
    for payload in ["abc", "abcd", "abcde"] {
        let result = try await read("printf " + payload)
        #expect(result == Data(payload.utf8))
    }
    let raw = try await read(#"printf '\211\000\377\012'; echo ignored >&2"#)
    #expect(raw == Data([137, 0, 255, 10]))
    for script in ["printf ab", "printf abcdef", "printf abcd; exit 2", "exec /usr/bin/yes"] {
        await #expect(throws: CommandError.self) { try await read(script) }
    }
    for invalid in [0...4, 1...Int.max] {
        await #expect(throws: CommandError.self) { try await read("printf abc", length: invalid) }
    }
}
