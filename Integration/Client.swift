import Foundation
import XPinCore

// Compiled twice, once with each product's actual connection code.
@main struct Client {
    static func main() async throws {
        let dir = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        let hdc = HDC(executable: dir.appendingPathComponent("hdc"))
        let adb = WirelessADBServer(executable: dir.appendingPathComponent("adb"),
                                    application: UpdateProfile.application)
        let server = try await adb.start()
        let target = "192.0.2.4:5555"
        let identity = String(repeating: "a", count: 64)
        func signal(_ name: String) throws { try Data().write(to: dir.appendingPathComponent(name)) }
        func waitFor(_ name: String) async throws {
            for _ in 0..<300 {
                if FileManager.default.fileExists(atPath: name) { return }
                try await Task.sleep(for: .milliseconds(50))
            }
            throw CommandError.timeout
        }
        let history = WirelessHistoryStore(directory: dir)
        let local = TestDevice(id: target, state: "device", transport: "Wi-Fi",
                               platform: .harmonyOS, hardwareSerial: identity)
        let peer = WirelessPeer(local)!
        if CommandLine.arguments.last == "owner" {
            try history.update(adding: [peer])
            try await hdc.connect(target)
            try signal("connected")
            try await waitFor("reading")
            let remaining = try history.load()
            precondition(remaining.isEmpty)
            precondition((try? DeviceLease("hdc:" + identity, exclusive: true)) == nil)
            precondition((try? DeviceLease("android:sample", exclusive: true)) == nil)
            await hdc.closeWirelessSession()
            await adb.stop(permanently: true)
            try signal("closed")
        } else {
            try await waitFor("connected")
            let saved = try history.load()
            precondition(saved == [peer])
            try history.update(forgetting: [peer.id])
            let leases = try [DeviceLease("hdc:" + identity), DeviceLease("android:sample")]
            defer { withExtendedLifetime(leases) {} }
            try await hdc.connect(target)
            try signal("reading")
            try await waitFor("closed")
            let response = try await hdc.shell(target, "bm get -u")
            precondition(HDC.identity(from: response) == identity)
            let list = try await adb.run(on: server, ["devices"], timeout: 3, input: nil)
            precondition(list.contains("List of devices"))
            await adb.stop(permanently: true)
            await hdc.closeWirelessSession()
        }
    }
}
