import Foundation

/// Drain each camera measurement once, on the performance sampler's clock.
/// The phone can deliver several seconds of old FPS rows in the same callback.
final class ThermalPeakBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var pending: ArraySlice<(time: Date, values: [Double])> = []
    private var through: Date?

    func append(_ values: [Double], at time: Date) {
        lock.withLock {
            guard through.map({ time > $0 }) ?? true,
                  pending.last.map({ time > $0.time }) ?? true else { return }
            // Cover the 120 s phone cache plus the host's delivery queue.
            while let first = pending.first, time.timeIntervalSince(first.time) > 125 {
                pending.removeFirst()
            }
            pending.append((time, values))
        }
    }

    func take(through end: Date) -> [Double]? {
        lock.withLock {
            guard through.map({ end > $0 }) ?? true else { return nil }
            through = end
            var peaks: [Double] = []
            let start = end.addingTimeInterval(-1)
            while let first = pending.first, first.time <= end {
                pending.removeFirst()
                guard first.time > start else { continue }
                if peaks.isEmpty { peaks = first.values }
                else if first.values.count == peaks.count {
                    for i in peaks.indices { peaks[i] = max(peaks[i], first.values[i]) }
                }
            }
            return peaks.isEmpty ? nil : peaks
        }
    }
}

extension ThermalRecord {
    /// Older performance recordings didn't store temperatures on each phone
    /// sample. Reconstruct the same windows before applying any timeline edits.
    public func peakTemperatures(at sampleEnds: [Date]) throws -> [[Double]?] {
        guard !sampleEnds.isEmpty else { return [] }
        try Task.checkCancellation()
        let table = (try? String(contentsOf: measurements, encoding: .utf8)) ?? ""
        var rows = table.split(separator: "\n").dropFirst()
        let frames = try? ThermalArchive(url: archive)
        let buffer = ThermalPeakBuffer()
        var values: [[Double]?] = []
        values.reserveCapacity(sampleEnds.count)
        for index in 0..<max(rows.count, frames?.entries.count ?? 0) {
            try Task.checkCancellation()
            let frameTime = frames.flatMap { file in
                file.entries.indices.contains(index) ? Double(info.firstFrameUS + file.entries[index].elapsedUS) / 1e6 : nil
            }
            let row = rows.popFirst().flatMap { peakRow($0, index: index) }
            guard let elapsed = frameTime ?? row?.elapsed else { continue }
            let time = info.startedAt.addingTimeInterval(elapsed)
            while values.count < sampleEnds.count, sampleEnds[values.count] < time {
                values.append(buffer.take(through: sampleEnds[values.count]))
            }
            guard values.count < sampleEnds.count else { break }
            guard time > sampleEnds[values.count].addingTimeInterval(-1) else { continue }
            if let row, row.elapsed == elapsed {
                buffer.append(row.highs, at: time)
            } else if let frames, let reading = try? frames.read(index) {
                // Only decompress matrices when the region table is missing,
                // truncated or no longer matches the original frame clock.
                buffer.append(info.zones.map { $0.box.stats(in: reading).maxC }, at: time)
            }
        }
        while values.count < sampleEnds.count {
            values.append(buffer.take(through: sampleEnds[values.count]))
        }
        return values
    }

    private func peakRow(_ line: Substring, index: Int) -> (elapsed: Double, highs: [Double])? {
        let fields = line.split(separator: ",", omittingEmptySubsequences: false)
        guard fields.count == 4 + 5 * info.zones.count, let elapsed = Double(fields[1]),
              (0...315_576_000).contains(elapsed), Int(fields[2]) == index,
              let segment = Int(fields[3]), segment >= 0 else { return nil }
        let highs = info.zones.indices.compactMap { Double(fields[4 + 5 * $0]) }
        guard highs.count == info.zones.count, highs.allSatisfy({ (-20.05...550.05).contains($0) }) else { return nil }
        return (elapsed, highs)
    }
}
