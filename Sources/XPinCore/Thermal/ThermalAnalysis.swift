import Foundation

/// A continuous retained portion of the original test. Times are seconds.
/// Charging has a single session-wide clock. Performance may have edited spans.
public struct ThermalSpan: Sendable {
    let original: ClosedRange<Double>
    let visibleStart: Double
    var visibleEnd: Double { visibleStart + original.upperBound - original.lowerBound }
    public init(original: ClosedRange<Double>, visibleStart: Double) {
        self.original = original
        self.visibleStart = visibleStart
    }
}

struct ThermalTimeMap: Sendable {
    let file: ThermalRecord
    let name: String
    let offset: Double
    let spans: [ThermalSpan]

    func project(_ seconds: Double) -> (time: Double, segment: Int)? {
        let original = seconds + offset
        let i = spans.insertionIndex { $0.original.upperBound >= original }
        guard spans.indices.contains(i), spans[i].original.contains(original),
              i == 0 || original > spans[i].original.lowerBound else { return nil }
        let span = spans[i]
        return (span.visibleStart + (original - span.original.lowerBound), i)
    }

    func section(at seconds: Double) -> Int? {
        let i = spans.insertionIndex { $0.visibleEnd >= seconds }
        guard spans.indices.contains(i), seconds >= spans[i].visibleStart else { return nil }
        return i
    }

    func frame(at seconds: Double, archive: ThermalArchive) -> Int? {
        guard let i = section(at: seconds) else { return nil }
        let original = spans[i].original.lowerBound + (seconds - spans[i].visibleStart)
        let elapsed = original - offset
        guard AnalysisRun.validTime(elapsed) else { return nil }
        let us = Int64((elapsed * 1e6).rounded()) - file.info.firstFrameUS
        guard us >= 0 && us < archive.durationUS else { return nil }
        let index = archive.index(at: us)
        let captured = archive.entries[index].elapsedUS
        guard us - captured <= 1_000_000,
              project(Double(captured + file.info.firstFrameUS) / 1e6)?.segment == i else { return nil }
        return index
    }
}

private struct ZoneTraces {
    var high = AnalysisTrace(.zoneMax)
    var mean = AnalysisTrace(.zoneMean)
    var low = AnalysisTrace(.zoneMin)
}

extension ThermalRecord {
    /// Region streams are standalone comparison series. They have no phone ID
    /// and are never joined to a phone by array position or by a display name.
    public func analysisRuns(kind: AnalysisKind, duration: Double, name: String,
                             origin: Date? = nil, spans: [ThermalSpan]? = nil) async throws -> [AnalysisRun] {
        guard AnalysisRun.validTime(duration), let text = try? String(contentsOf: measurements, encoding: .utf8)
        else { return [] }
        let projection = ThermalTimeMap(file: self, name: name,
                                        offset: origin.map { info.startedAt.timeIntervalSince($0) } ?? 0,
                                        spans: spans ?? [ThermalSpan(original: 0...duration, visibleStart: 0)])
        var curves = info.zones.map { _ in ZoneTraces() }
        var prior: (frame: Int, part: Int, segment: Int)?
        var lastTime = -Double.infinity
        for (lineNo, row) in text.split(separator: "\n").dropFirst().enumerated() {
            if lineNo.isMultiple(of: 128) { try Task.checkCancellation() }
            let values = row.split(separator: ",", omittingEmptySubsequences: false)
            guard values.count == 4 + 5 * curves.count, let raw = Double(values[1]), raw.isFinite,
                  raw >= 0, let position = projection.project(raw), position.time >= 0,
                  position.time > lastTime, position.time <= duration + 0.000_001,
                  let index = Int(values[2]), index >= 0, let part = Int(values[3]) else { continue }
            let split = prior.map { $0.frame != index - 1 || $0.part != part || $0.segment != position.segment } ?? true
            for i in curves.indices {
                let offset = 4 + 5 * i
                guard let high = Double(values[offset]), let mean = Double(values[offset + 1]),
                      let low = Double(values[offset + 2]), low <= mean, mean <= high,
                      low >= -20.05, high <= 550.05 else {
                    curves[i].high.breakLine(); curves[i].mean.breakLine(); curves[i].low.breakLine()
                    continue
                }
                let t = min(duration, position.time)
                curves[i].high.append(high, at: t, split: split, maxGap: 1)
                curves[i].mean.append(mean, at: t, split: split, maxGap: 1)
                curves[i].low.append(low, at: t, split: split, maxGap: 1)
            }
            prior = (index, part, position.segment)
            lastTime = position.time
        }
        let date = info.startedAt.formatted(date: .numeric, time: .standard)
        return try zip(info.zones, curves).compactMap { zone, curve in
            guard !curve.high.points.isEmpty else { return nil }
            let detail = "C200 Pro · 框 \(zone.number) · \(date)"
            let note = kind == .charging ? "测温框按整场测试用时对齐，单台设备的剪辑不改变框的时间轴" : "热像已按性能记录保留的时段对齐"
            var run = try AnalysisRun(kind: kind, title: zone.name, detail: detail, duration: duration,
                                      traces: [curve.high, curve.mean, curve.low], notes: [note])
            run.thermal = projection
            run.thermalZone = zone
            return run
        }
    }
}
