import Foundation

@main
struct RecordingTests {
    static func main() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let writer = try ThermalRecording(directory: folder)
        defer { try? FileManager.default.removeItem(at: folder) }
        var raw = [UInt16](repeating: 3000, count: 192 * 256)
        raw[0] = 2750
        raw[191 + 255 * 192] = 3400
        raw[96 + 128 * 192] = 3199
        let frame = C200Decoder.decode(raw.withUnsafeBytes { Data($0) })!
        let first = ContinuousClock.now
        let times: [Int64] = [0, 301820, 645010, 2310000]
        let ms: Int64 = 1_700_000_400_000
        for us in times {
            let wall = Date(timeIntervalSince1970: Double(ms) / 1000 + Double(us) / 1_000_000)
            try writer.append(CameraFrame(time: first + .microseconds(us), received: wall, reading: frame))
        }
        try writer.finish(at: first + .milliseconds(2800))
        let file = try ThermalArchive(url: writer.archive)
        precondition(file.entries.map(\.elapsedUS) == times && !file.interrupted)
        precondition(file.durationUS == 2_800_000)
        precondition(file.index(at: -1) == 0 && file.index(at: 301819) == 0 && file.index(at: 301820) == 1)
        precondition(file.index(at: 1_490_600) == 2 && file.index(at: 9_000_000) == 3)
        precondition(file.entries.first?.unixMS == ms)
        for i in [3, 0, 2, 1] {
            let decoded = try file.read(i)
            precondition(decoded.pixels == frame.pixels)
        }
        precondition((try? file.read(4)) == nil)
        let scale = try file.scan { _, _ in }
        let image = scale.image(frame)
        precondition(image.width == 192 && image.height == 256)
        precondition(scale.low <= frame.minimum && scale.high >= frame.maximum)
        let colors = image.dataProvider!.data! as Data
        for i in [0, 96 + 128 * 192, 49151] {
            let actual = colors.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 4 * i, as: UInt32.self) }
            let color = ThermalScale.color((C200Temperature.celsius(Int(raw[i])) - scale.low) / (scale.high - scale.low))
            precondition(actual == color)
        }
        let csv = try String(contentsOf: folder.appendingPathComponent("temperatures.csv"), encoding: .utf8)
        precondition(csv.split(separator: "\n").count == 5)
        precondition(frame.temperature(x: 191, y: 255) == 66.85)
        precondition(frame.temperature(x: 0, y: 256) == nil && frame.temperature(x: -1, y: 0) == nil)
        let center = ThermalPoint(location: CGPoint(x: 144, y: 192), in: CGSize(width: 288, height: 384))
        let last = ThermalPoint(location: CGPoint(x: 300, y: 390), in: CGSize(width: 288, height: 384))
        precondition(center == ThermalPoint(x: 96, y: 128) && last == ThermalPoint(x: 191, y: 255))
        let point = Selection(from: center, to: center).stats(in: frame)
        precondition(point.maxC == frame.center && point.minC == frame.center && point.hottest == center)
        let box = Selection(from: center, to: ThermalPoint(x: 95, y: 127))
        let values = box.stats(in: frame)
        precondition(box.width == 2 && box.height == 2 && values.hottest == center)
        precondition(abs(values.meanC - 31.825) < 1e-7 && values.maxC == 46.75 && values.minC == 26.85)
        let out = folder.appendingPathComponent("selection.csv")
        try box.export(from: writer.archive, to: out)
        precondition((try? box.export(from: writer.archive, to: out)) == nil)
        let report = try String(contentsOf: out, encoding: .utf8).split(separator: "\n")
        precondition(report.count == 5 && report[1].contains(",0,0,95,127,96,128,46.75,26.85,") && report[4].hasSuffix(",96,128"))
        precondition((try? ThermalRecording(directory: folder)) == nil)
        let data = try Data(contentsOf: writer.archive)
        let damaged = folder.appendingPathComponent("bad.xthermal")
        try data.dropLast(20).write(to: damaged)
        let withoutTail = try ThermalArchive(url: damaged)
        precondition(withoutTail.interrupted && withoutTail.entries.count == 4)
        try data.dropLast(30).write(to: damaged)
        let partial = try ThermalArchive(url: damaged)
        precondition(partial.interrupted && partial.entries.count == 3)
        let valid = try partial.read(2)
        precondition(valid.pixels == frame.pixels)
        var corrupt = data
        corrupt[corrupt.count - 21] ^= 0xff
        try corrupt.write(to: damaged)
        let checksum = try ThermalArchive(url: damaged)
        precondition((try? checksum.read(3)) == nil)
        try Data("not a recording".utf8).write(to: damaged)
        precondition((try? ThermalArchive(url: damaged)) == nil)
        precondition(durationLabel(2_876_534) == "00:02.876" && durationLabel(7_200_000_000) == "02:00:00.000")
        print("PASS 录制、无损回放、时间轴、像素映射、框选统计、CSV、防覆盖、异常中断和坏帧")
        if CommandLine.arguments.contains("--long") {
            let long = try ThermalRecording(directory: folder.appendingPathComponent("one-hour"))
            raw[0] += 1
            let other = C200Decoder.decode(raw.withUnsafeBytes { Data($0) })!
            for n in 0..<10_800 {
                let us = Int64(n) * 1_000_000 / 3
                try long.append(CameraFrame(time: first + .microseconds(us),
                                            received: Date(timeIntervalSince1970: Double(ms)/1000 + Double(us)/1_000_000),
                                            reading: n.isMultiple(of: 2) ? frame : other))
            }
            try long.finish(at: first + .seconds(3600))
            let hour = try ThermalArchive(url: long.archive)
            precondition(hour.durationUS == 3_600_000_000 && !hour.interrupted && hour.entries.count == 10_800)
            _ = try hour.scan { i, value in
                precondition(value.pixels == (i.isMultiple(of: 2) ? frame : other).pixels)
                precondition(hour.index(at: hour.entries[i].elapsedUS) == i)
            }
            print("PASS 模拟 1 小时的 10,800 帧均可无损还原并按时定位")
        }
    }
}
