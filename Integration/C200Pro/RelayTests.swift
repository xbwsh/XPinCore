import Foundation

/// Separate processes, separate signatures and no access to a camera.
@main
struct RelayFixture {
    static func main() throws {
        let args = CommandLine.arguments
        guard args.count == 4, let frames = Int(args[3]) else { exit(2) }
        let url = URL(fileURLWithPath: args[1])
        let name = args[2]
        let allowed: Set<String> = ["local.xpin.fixture.left", "local.xpin.fixture.right"]
        let bridge = ThermalRelay(root: url, allowed: allowed)
        let stop = DispatchSemaphore(value: 0)
        var seen = 0, own = 0, other = 0
        var raw = [UInt16](repeating: 2980, count: 192 * 256)
        let marker: UInt16 = name == "left" ? 3100 : 3300
        raw[0] = marker
        do {
            _ = try bridge.run(stop: stop, onFrame: { frame in
                guard frame.reading.pixels.count == 98304, abs(frame.received.timeIntervalSinceNow) < 1 else { exit(3) }
                let first = frame.reading.temperature(x: 0, y: 0)
                if first == C200Temperature.celsius(Int(marker)) { own += 1 }
                else if first == C200Temperature.celsius(3100) { other += 1 }
                else { exit(4) }
                seen += 1
                if seen >= frames { stop.signal() }
            }) { send in
                guard name != "denied" else { exit(5) }
                if name == "left" { try Data().write(to: url.appendingPathComponent("ready")) }
                var n = 0
                while stop.wait(timeout: .now() + 0.07) == .timedOut {
                    raw[1] = UInt16(3000 + n)
                    let reading = C200Decoder.decode(raw.withUnsafeBytes { Data($0) })!
                    try send(CameraFrame(time: .now, received: Date(), reading: reading))
                    n += 1
                }
                return (n, n)
            }
        } catch {
            if name == "denied" && seen == 0 { print("PASS 未允许的标识无法读取帧"); return }
            FileHandle.standardError.write(Data((name + ": " + error.localizedDescription + "\n").utf8))
            exit(6)
        }
        print(name, "own", own, "remote", other)
        guard seen == frames, own > 0,
              name == "left" ? other == 0 : (other > 0 && name == "right") else { exit(7) }
    }
}
