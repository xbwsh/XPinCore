import Foundation

struct ThermalPoint: Equatable, Sendable {
    let x, y: Int

    init(x: Int, y: Int) {
        self.x = min(C200Decoder.width - 1, max(0, x))
        self.y = min(C200Decoder.height - 1, max(0, y))
    }

    init(location: CGPoint, in size: CGSize) {
        self.init(x: Int(location.x * CGFloat(C200Decoder.width) / max(1, size.width)),
                  y: Int(location.y * CGFloat(C200Decoder.height) / max(1, size.height)))
    }
}

struct RegionStats: Sendable {
    let minC, maxC, meanC: Double
    let hottest: ThermalPoint
}

struct Selection: Equatable, Hashable, Codable, Sendable {
    let x0, y0, x1, y1: Int
    var width: Int { x1 - x0 + 1 }
    var height: Int { y1 - y0 + 1 }
    var isPoint: Bool { width == 1 && height == 1 }

    init(from a: ThermalPoint, to b: ThermalPoint) {
        x0 = min(a.x, b.x)
        y0 = min(a.y, b.y)
        x1 = max(a.x, b.x)
        y1 = max(a.y, b.y)
    }

    func stats(in frame: C200Temperature) -> RegionStats {
        frame.pixels.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            var low = Int.max, high = Int.min, total = 0, hot = 0
            for y in y0...y1 {
                let row = y * C200Decoder.width
                for i in (row + x0)...(row + x1) {
                    let v = Int(raw[2*i]) | (Int(raw[2*i + 1]) << 8)
                    total += v
                    if v > high { high = v; hot = i }
                    low = min(low, v)
                }
            }
            return RegionStats(minC: C200Temperature.celsius(low), maxC: C200Temperature.celsius(high),
                               meanC: Double(total) / Double(width * height * 10) - 273.15,
                               hottest: ThermalPoint(x: hot % C200Decoder.width, y: hot / C200Decoder.width))
        }
    }

    func export(from url: URL, to destination: URL, progress: (Double) throws -> Void = { _ in }) throws {
        let archive = try ThermalArchive(url: url)
        let tmp = destination.deletingLastPathComponent().appendingPathComponent(".xpin-\(UUID().uuidString).csv")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let header = "received_unix_ms,elapsed_us,frame,x0,y0,x1,y1,max_c,min_c,mean_c,hot_x,hot_y\n"
        try Data(header.utf8).write(to: tmp, options: .withoutOverwriting)
        let file = try FileHandle(forWritingTo: tmp)
        try file.seekToEnd()
        for (i, entry) in archive.entries.enumerated() {
            let value = stats(in: try archive.read(i))
            let prefix = "\(entry.unixMS),\(entry.elapsedUS),\(i),\(x0),\(y0),\(x1),\(y1),"
            let fields = String(format: "%.2f,%.2f,%.2f,%d,%d\n", value.maxC, value.minC, value.meanC,
                                value.hottest.x, value.hottest.y)
            try file.write(contentsOf: Data((prefix + fields).utf8))
            try progress(Double(i + 1) / Double(archive.entries.count))
        }
        try file.close()
        try FileManager.default.moveItem(at: tmp, to: destination)
    }
}

struct TracePoint {
    let timeUS: Int64
    let center, max: Double
    init(_ us: Int64, _ frame: C200Temperature) {
        timeUS = us
        center = frame.center
        max = frame.maximum
    }
}

extension ThermalArchive {
    /// Only keep statistics for the chart. The full pixel arrays stay on disk.
    func scan(_ visit: (Int, C200Temperature) throws -> Void) throws -> ThermalScale {
        var low = Double.infinity, high = -Double.infinity
        for i in entries.indices {
            try autoreleasepool {
                let value = try read(i)
                low = min(low, value.minimum)
                high = max(high, value.maximum)
                try visit(i, value)
            }
        }
        return ThermalScale(minimum: low, maximum: high)
    }
}
