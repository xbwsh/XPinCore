import Foundation

public struct AnalysisStatistics: Sendable {
    public private(set) var count = 0
    public private(set) var minimum: Double?
    public private(set) var maximum: Double?
    public private(set) var gaps = 0
    public private(set) var measuredSeconds = 0.0
    private var joules = 0.0
    private var mean = 0.0
    private var moment = 0.0
    public var average: Double? { count > 0 ? mean : nil }
    public var deviation: Double? { count > 0 ? sqrt(max(0, moment / Double(count))) : nil }
    public var weightedAverage: Double? { measuredSeconds > 0 ? joules / measuredSeconds : nil }
    public var wattHours: Double? { measuredSeconds > 0 ? joules / 3600 : nil }

    init(_ points: ArraySlice<AnalysisPoint>) {
        var previous: AnalysisPoint?
        for sample in points {
            let v = sample.value
            count += 1
            minimum = min(minimum ?? v, v)
            maximum = max(maximum ?? v, v)
            let d = v - mean
            mean += d / Double(count)
            moment += d * (v - mean)
            if let previous {
                if sample.link == .continuous {
                    let dt = sample.time - previous.time
                    measuredSeconds += dt
                    joules += dt * (previous.value + v) / 2
                } else if sample.link == .gap { gaps += 1 }
            }
            previous = sample
        }
    }
}

public struct AnalysisSummary: Sendable {
    public enum LowSource: Sendable { case frames, reported }
    public let stats: [AnalysisMetric: AnalysisStatistics]
    public let frameCount: Int
    public let averageInterval, longestInterval: Double?
    public let low: Double?
    public let lowSource: LowSource?
    public let fpsPerWatt: Double?
    public let efficiency: FrameEfficiency?
    public let charge: ChargeMilestones?

    public init(_ run: AnalysisRun, range selected: ClosedRange<Double>? = nil) {
        let range = selected ?? 0...run.duration
        var stats = [AnalysisMetric: AnalysisStatistics]()
        for (metric, stream) in run.traces {
            stats[metric] = AnalysisStatistics(stream.window(range, by: \.time))
        }
        self.stats = stats
        let batches = run.frames.window(range, by: \.time)
        frameCount = batches.count
        var sum = 0.0, longest = 0.0
        for frame in batches {
            sum += frame.milliseconds
            longest = max(longest, frame.milliseconds)
        }
        averageInterval = batches.isEmpty ? nil : sum / Double(batches.count)
        longestInterval = batches.isEmpty ? nil : longest
        // The slowest ceil(n/100) frame intervals, using the same rule as FrameStatistics.
        // Never average cumulative per-second Low or combine unrelated captures.
        if batches.count >= 100 {
            let tail = batches.map(\.milliseconds).sorted().suffix((batches.count + 99) / 100)
            low = 1_000 * Double(tail.count) / tail.reduce(0, +)
            lowSource = .frames
        } else if run.frames.isEmpty, range.lowerBound <= 0, range.upperBound >= run.duration,
                  let reported = run.reportedLow {
            low = reported
            lowSource = .reported
        } else {
            low = nil
            lowSource = nil
        }
        let fps = run.points(.fps, in: range)
        let power = run.points(.power, in: range)
        efficiency = run.traces[.frameEnergy] != nil ? FrameEfficiency(fps: fps, power: power) : nil
        if let efficiency {
            fpsPerWatt = efficiency.framesPerWatt
        } else if let watts = stats[.power]?.average, watts > 0, let average = stats[.fps]?.average,
           Self.overlap(fps, power) {
            fpsPerWatt = average / watts
        } else { fpsPerWatt = nil }
        charge = run.kind == .charging ? ChargeMilestones(run, range: range) : nil
    }

    // Walk both sorted streams once. An isolated observation covers just its
    // timestamp. Only a continuous link with both ends selected covers a span.
    private static func overlap(_ a: ArraySlice<AnalysisPoint>, _ b: ArraySlice<AnalysisPoint>) -> Bool {
        func start(_ points: ArraySlice<AnalysisPoint>, _ i: Int) -> Double {
            i > points.startIndex && points[i].link == .continuous ? points[i - 1].time : points[i].time
        }
        var i = a.startIndex, j = b.startIndex
        while i < a.endIndex && j < b.endIndex {
            if a[i].time < start(b, j) { i += 1 }
            else if b[j].time < start(a, i) { j += 1 }
            else { return true }
        }
        return false
    }
}

public struct ChargeMilestones: Sendable {
    public let firstLevel, lastLevel: Double?
    public let at10, at30: AnalysisPoint?
    public let to80, to100, trickle: Double?
    public let origin: Double

    init(_ run: AnalysisRun, range: ClosedRange<Double>) {
        let levels = run.points(.level, in: range)
        let origin = range.lowerBound
        self.origin = origin
        // Report an observed level at (or immediately after) the requested instant.
        // In particular, don't look through a long gap or borrow the final point.
        func observed(_ seconds: Double) -> AnalysisPoint? {
            let target = origin + seconds
            guard let p = levels.first(where: { $0.time >= target }),
                  p.time - target <= 1.5 else { return nil }
            return p
        }
        let initial = observed(0)?.value
        firstLevel = initial
        lastLevel = levels.last?.value
        at10 = observed(600)
        at30 = observed(1800)
        func firstReach(_ target: Double) -> Double? {
            guard let initial, initial < target else { return nil }
            return levels.first(where: { $0.value >= target }).map { $0.time - origin }
        }
        to80 = firstReach(80)
        to100 = firstReach(100)
        if let to100 {
            trickle = Self.trickleDuration(from: origin + to100, levels: levels,
                                           power: run.points(.usbPower, in: range))
        } else { trickle = nil }
    }

    /// Compatibility with the charging tool's end criterion, in measured time.
    /// A truncated capture is not proof of completion. Require contiguous USB
    /// and battery confirmation instead of treating the end of a file as full.
    private static func trickleDuration(from full: Double, levels: ArraySlice<AnalysisPoint>,
                                        power: ArraySlice<AnalysisPoint>) -> Double? {
        guard let last = power.last, last.time >= full + 120 else { return nil }
        var belowSince: Double?
        var battery = levels.startIndex
        var stableSince: Double?
        var verified = power.startIndex
        var reboundCheck = power.startIndex
        var lastRebound = -Double.infinity
        var powerStart = power.first?.time ?? .infinity
        for i in power.indices {
            let p = power[i]
            if p.link != .continuous {
                belowSince = nil
                powerStart = p.time
            }
            if powerStart > full + 1.5 { return nil }
            guard (0..<1).contains(p.value) else { belowSince = nil; continue }
            if belowSince == nil { belowSince = p.time }
            guard p.time >= full, let start = belowSince, p.time - start >= 600 else { continue }
            let end = p.time + 120
            guard last.time >= end else { break }
            // The two clocks need not agree to the millisecond. Inspect every
            // actual tick through the confirmation window, including its edges.
            verified = max(verified, i)
            while verified < power.endIndex - 1, power[verified].time < end {
                verified += 1
                let q = power[verified]
                if q.link != .continuous || q.value < 0 { return nil }
            }
            reboundCheck = max(reboundCheck, i)
            while reboundCheck < verified, power[reboundCheck + 1].time <= p.time + 60 {
                reboundCheck += 1
                if power[reboundCheck].value > 5 { lastRebound = power[reboundCheck].time }
            }
            if lastRebound > p.time { continue }
            while battery < levels.endIndex {
                let b = levels[battery]
                if b.time > full + 0.000_001 && b.link != .continuous { return nil }
                if b.link != .continuous || b.value < 99.9 { stableSince = nil }
                if b.value >= 99.9 && stableSince == nil { stableSince = b.time }
                if b.time >= end { break }
                battery += 1
            }
            guard battery < levels.endIndex else { return nil }
            if let stableSince, stableSince <= p.time, levels[battery].time - end <= 1.5 {
                return levels[battery].time - full
            }
        }
        return nil
    }
}
