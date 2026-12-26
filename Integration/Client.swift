import Foundation
import XPinCore

// Compiled twice, once with each product's actual connection code.
@main struct Client {
    static func main() async throws {
        let dir = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        let hdc = HDC(executable: dir.appendingPathComponent("hdc"))
        let adb = WirelessADBServer(executable: dir.appendingPathComponent("adb"),
                                    application: UpdateProfile.application)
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
        let links = LocalConnections(UpdateProfile.application == "XPinPerfTest" ? .performance : .charge, directory: dir)
        let entry = LocalConnections.Entry(local, testing: true)!
        if CommandLine.arguments.last == "discover" {
            try history.update(adding: [peer])
            try signal("original")
            try await waitFor("snapshot")
            try signal("moved")
            let found = try await hdc.devices()
            let refreshed = try history.refreshHarmony(from: found, baseline: [peer])
            precondition(found.count == 1 && refreshed.first?.address == "192.0.2.44:38457")
            links.publish([LocalConnections.Entry(found[0], testing: true)!])
            try signal("published")
            try await waitFor("detached")
            let state = try await hdc.shell(found[0].id, "bm get -u")
            precondition(HDC.identity(from: state) == identity)
            links.publish([])
            return
        }
        if CommandLine.arguments.last == "follow" {
            try await waitFor("original")
            let snapshot = try history.load()
            try signal("snapshot")
            try await waitFor("published")
            let current = try history.load()
            precondition(current.first?.address == "192.0.2.44:38457" && current.first?.id == peer.id)
            precondition(links.refreshed().candidates(current, excluding: [TestDevice]()) == current)
            // An explicit user action still verifies a stale history card
            // against the current phone, without owning the other client's link.
            let address = try await hdc.reconnect(snapshot[0], known: [local])
            let owns = await hdc.owns(address, identity: identity)
            precondition(!owns && address == current[0].address)
            let delayed = TestDevice(id: "192.0.2.99:5555", state: "device", transport: "Wi-Fi",
                                 platform: .harmonyOS, hardwareSerial: identity)
            let after = try history.refreshHarmony(from: [delayed], baseline: snapshot)
            precondition(after == current)
            await hdc.closeWirelessSession()
            try signal("detached")
            return
        }
        let server = try await adb.start()
        if CommandLine.arguments.last == "owner" {
            let protection = try history.protect(peer.id)
            defer { withExtendedLifetime(protection) {} }
            try history.update(adding: [peer])
            try await hdc.connect(target)
            links.publish([entry])
            try signal("connected")
            try await waitFor("reading")
            precondition(links.refreshed().label(local) != nil)
            links.publish([])
            let remaining = try history.load()
            precondition(remaining == [peer])
            precondition((try? DeviceLease("hdc:" + identity, exclusive: true)) == nil)
            precondition((try? DeviceLease("android:sample", exclusive: true)) == nil)
            await hdc.closeWirelessSession()
            await adb.stop(permanently: true)
            try signal("closed")
        } else {
            try await waitFor("connected")
            let saved = try history.load()
            precondition(saved == [peer])
            let other = links.refreshed()
            precondition(other.candidates(saved, excluding: [TestDevice]()) == saved)
            precondition(other.candidates(saved, excluding: [local]).isEmpty)
            links.publish([entry])
            precondition(!history.canForget(peer))
            do {
                try history.update(forgetting: [peer.id])
                fatalError("Removed peer held by the other client")
            } catch CommandError.failed { }
            print("PASS protected peer across processes")
            let leases = try [DeviceLease("hdc:" + identity), DeviceLease("android:sample")]
            defer { withExtendedLifetime(leases) {} }
            try await hdc.connect(target)
            try signal("reading")
            try await waitFor("closed")
            precondition(links.refreshed().label(local) == nil)
            let response = try await hdc.shell(target, "bm get -u")
            precondition(HDC.identity(from: response) == identity)
            let list = try await adb.run(on: server, ["devices"], timeout: 3, input: nil)
            precondition(list.contains("List of devices"))
            await adb.stop(permanently: true)
            await hdc.closeWirelessSession()
        }
    }
}
