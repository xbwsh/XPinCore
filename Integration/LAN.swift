import Foundation
import XPinCore

// Two independent processes using real Bonjour but no ADB, HDC or phone.
@main struct PresenceClient {
    @MainActor static func main() async throws {
        let args = CommandLine.arguments
        let key = "android:" + args[1]
        let first = args[2] == "performance"
        let mine: CaptureKind = first ? .performance : .charging
        let other: CaptureKind = first ? .charging : .performance
        let presence = CapturePresence.shared
        presence.start()
        presence.set(key, kind: mine, active: true)
        for _ in 0..<100 where !presence.kinds(for: key).contains(other) {
            try await Task.sleep(for: .milliseconds(100))
        }
        guard presence.kinds(for: key) == [other] else {
            throw CommandError.failed("未发现另一进程，Bonjour 异常 \(presence.unavailable)")
        }
        try await Task.sleep(for: .seconds(2))
        do {
            _ = try DeviceLease(key, exclusive: true)
            fatalError("exclusive lease granted to remote device")
        } catch CommandError.failed {}
        _ = try DeviceLease.reading(key, endpoint: nil)
        try CapturePresence.requireIdle(key + "-other")
        do {
            try CapturePresence.requireIdle(key)
            fatalError("missed conflicting restart")
        } catch CommandError.failed {}
        print("PASS \(mine) concurrent, exclusive denied, unrelated device allowed")
        try await Task.sleep(for: .seconds(20))
        guard presence.kinds(for: key) == [other] else { throw CommandError.failed("心跳未续期") }
        try Data().write(to: URL(fileURLWithPath: mine.rawValue))
        for _ in 0..<60 where !FileManager.default.fileExists(atPath: other.rawValue) {
            try await Task.sleep(for: .milliseconds(100))
        }
        if first {
            presence.set(key, kind: mine, active: false)
            for _ in 0..<120 where !FileManager.default.fileExists(atPath: "released") {
                try await Task.sleep(for: .milliseconds(100))
            }
            guard presence.kinds(for: key) == [other] else { throw CommandError.failed("停止时影响了另一端") }
        } else {
            for _ in 0..<100 where !presence.kinds(for: key).isEmpty {
                try await Task.sleep(for: .milliseconds(100))
            }
            try CapturePresence.requireIdle(key)
            _ = try DeviceLease(key, exclusive: true)
            try Data().write(to: URL(fileURLWithPath: "released"))
            try await Task.sleep(for: .seconds(1))
        }
        print("PASS \(mine) heartbeat, stop and release")
    }
}
