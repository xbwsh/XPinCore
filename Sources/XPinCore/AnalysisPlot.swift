import Foundation

struct AnalysisPlot: Sendable {
    let id: UUID
    private let thermal: ThermalTimeMap?
    let data: ArraySlice<AnalysisPoint>
    let marks: [AnalysisPoint]

    init(run: AnalysisRun, metric: AnalysisMetric, viewport: ClosedRange<Double>) {
        id = run.id
        thermal = metric.isThermal ? run.thermal : nil
        if metric == .frameTime {
            // XPin records multiple intervals per sample tick. Display the
            // actual slowest interval at that tick, not invented sub-timestamps.
            var trace = AnalysisTrace(.frameTime)
            var previous: Double?, peak = 0.0, segment: Int?, split = false
            for f in run.frames.window(viewport, by: \.time) {
                if let t = previous, t != f.time {
                    trace.append(peak, at: t, split: split)
                    peak = 0
                    split = false
                }
                if f.segment != segment { split = true }
                segment = f.segment
                previous = f.time
                peak = max(peak, f.milliseconds)
            }
            if let t = previous { trace.append(peak, at: t, split: split) }
            data = trace.points[...]
        } else { data = run.points(metric, in: viewport) }
        marks = Self.decimate(data, window: viewport)
    }

    /// Retain the endpoints and extrema of each bucket. A break inside a
    /// discarded portion must never turn into a solid line in the overview.
    static func decimate(_ points: ArraySlice<AnalysisPoint>, window: ClosedRange<Double>,
                         buckets: Int = 800) -> [AnalysisPoint] {
        guard points.count > 4 * buckets, window.upperBound > window.lowerBound else { return Array(points) }
        let scale = Double(buckets) / (window.upperBound - window.lowerBound)
        var result: [AnalysisPoint] = []
        var i = points.startIndex
        while i < points.endIndex {
            let bucket = Int((points[i].time - window.lowerBound) * scale)
            var lo = i, hi = i, j = i + 1
            while j < points.endIndex, Int((points[j].time - window.lowerBound) * scale) == bucket {
                if points[j].value < points[lo].value { lo = j }
                if points[j].value > points[hi].value { hi = j }
                j += 1
            }
            var prev = i - 1
            for current in [i, min(lo, hi), max(lo, hi), j - 1] where current > prev {
                let point = points[current]
                var link = point.link
                if current > prev + 1 && points[(prev + 1)...current].contains(where: { $0.link != .continuous }) {
                    link = .gap
                }
                result.append(AnalysisPoint(time: point.time, value: point.value, link: link))
                prev = current
            }
            i = j
        }
        return result
    }

    func nearest(_ t: Double, tolerance: Double) -> AnalysisPoint? {
        guard !data.isEmpty else { return nil }
        var lo = data.startIndex, hi = data.endIndex
        while lo < hi {
            let mid = lo + (hi - lo) / 2
            if data[mid].time < t { lo = mid + 1 } else { hi = mid }
        }
        // The thermal preview displays the last captured frame. The chart
        // must report that same frame, even when a future one is nearer.
        if let thermal {
            if lo == data.endIndex || data[lo].time > t { lo -= 1 }
            guard lo >= data.startIndex, t - data[lo].time <= 1,
                  let section = thermal.section(at: t), thermal.section(at: data[lo].time) == section else { return nil }
            return data[lo]
        }
        if lo == data.endIndex || (lo > data.startIndex && t - data[lo - 1].time < data[lo].time - t) { lo -= 1 }
        guard abs(t - data[lo].time) <= tolerance else { return nil }
        return data[lo]
    }
}

struct AnalysisScale {
    let low, high, step: Double
    let digits: Int

    init(_ plots: [AnalysisPlot], metric: AnalysisMetric, fit: Bool = true) {
        var minValue = Double.infinity, maxValue = -Double.infinity
        for plot in plots {
            for point in plot.marks {
                minValue = min(minValue, point.value)
                maxValue = max(maxValue, point.value)
            }
        }
        if !minValue.isFinite { minValue = 0; maxValue = 1 }
        if metric == .level && (!fit || maxValue - minValue >= 60) {
            low = 0; high = 100; step = 25; digits = 0
            return
        }
        if fit {
            // Include room around close curves without magnifying sensor noise.
            let minSpan: Double
            switch metric {
            case .fps, .low: minSpan = max(4, maxValue * 0.08)
            case .level: minSpan = 10
            case .cpu, .appCPU, .temperature, .frameTime, .zoneMax, .zoneMean, .zoneMin,
                 .gpuLoad, .gpuTemperature, .frameEnergy: minSpan = 2
            case .gpuClock, .appRSS, .batteryCurrent: minSpan = max(10, maxValue * 0.05)
            case .power, .usbPower: minSpan = max(0.2, maxValue * 0.08)
            case .current, .voltage, .batteryVoltage: minSpan = 0.1
            }
            let padding = max((maxValue - minValue) * 0.06, (minSpan - (maxValue - minValue)) / 2)
            if minValue >= 0 { minValue = max(0, minValue - padding) }
            else { minValue -= padding }
            maxValue += padding
            if metric == .level { maxValue = min(100, maxValue) }
        } else {
            minValue = min(0, minValue)
            maxValue = max(0, maxValue)
        }
        let span = max(maxValue - minValue, 0.001)
        let order = pow(10.0, floor(log10(span / 4)))
        let unit = [1.0, 2, 2.5, 3, 4, 5, 6, 8, 10].map { order * $0 }.first { $0 >= span / 4 } ?? order * 10
        let lower = (minValue / unit).rounded(.down) * unit
        low = lower
        let upper = max(lower + unit * 2, (maxValue / unit).rounded(.up) * unit)
        high = metric == .level ? min(100, upper) : upper
        step = unit
        digits = (0...5).first {
            let scaled = unit * pow(10, Double($0))
            return abs(scaled - scaled.rounded()) < 1e-7
        } ?? 5
    }
}
