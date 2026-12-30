import Foundation

public enum AnalysisKind: String, Sendable {
    case performance, charging

    var title: String { self == .performance ? "性能分析" : "充电分析" }
    var metrics: [AnalysisMetric] {
        switch self {
        case .performance: return PerformanceReport.metrics + [.frameTime, .zoneMax, .zoneMean, .zoneMin]
        case .charging: return [.level, .usbPower, .voltage, .current, .zoneMax, .zoneMean, .zoneMin]
        }
    }
}

public enum AnalysisMetric: String, Sendable, CaseIterable {
    case fps = "帧率", low = "1% Low", power = "整机功耗"
    case cpu = "整机 CPU", appCPU = "应用 CPU"
    case temperature = "电池温度", frameTime = "帧间隔"
    case gpuLoad = "GPU 占用", gpuClock = "GPU 频率", gpuTemperature = "GPU 温度"
    case appRSS = "主进程 RSS", batteryCurrent = "放电电流", batteryVoltage = "电池电压"
    case frameEnergy = "每帧能耗"
    case level = "电量", usbPower = "USB 功率", voltage = "USB 电压", current = "USB 电流"

    case zoneMax = "框内最高温", zoneMean = "框内平均温", zoneMin = "框内最低温"

    var isThermal: Bool { self == .zoneMax || self == .zoneMean || self == .zoneMin }

    var unit: String {
        switch self {
        case .fps, .low: return "FPS"
        case .power, .usbPower: return "W"
        case .level, .cpu, .appCPU, .gpuLoad: return "%"
        case .temperature, .gpuTemperature, .zoneMax, .zoneMean, .zoneMin: return "℃"
        case .gpuClock: return "MHz"
        case .appRSS: return "MiB"
        case .batteryCurrent: return "mA"
        case .batteryVoltage: return "V"
        case .frameEnergy: return "mJ/帧"
        case .voltage: return "V"
        case .current: return "A"
        case .frameTime: return "ms"
        }
    }

    var precision: Int {
        switch self {
        case .voltage, .current, .batteryVoltage: return 3
        case .gpuLoad, .gpuClock, .gpuTemperature, .appRSS, .batteryCurrent: return 1
        case .level: return 0
        case .fps, .low, .cpu, .appCPU, .temperature, .zoneMax, .zoneMean, .zoneMin: return 1
        default: return 2
        }
    }

    func accepts(_ value: Double) -> Bool {
        guard value.isFinite else { return false }
        switch self {
        case .level, .gpuLoad: return (0...100).contains(value)
        case .gpuClock, .appRSS, .batteryCurrent, .batteryVoltage, .frameEnergy: return value >= 0
        case .fps, .low, .power, .cpu, .appCPU, .voltage: return (0...1_000_000).contains(value)
        case .frameTime: return value > 0 && value <= 86_400_000
        case .temperature, .gpuTemperature, .zoneMax, .zoneMean, .zoneMin: return (-273.15...1_000).contains(value)
        case .current, .usbPower: return abs(value) <= 1_000_000
        }
    }
}

/// All times are elapsed test seconds, never row offsets or a phone's uptime.
public struct AnalysisPoint: Sendable {
    public enum Link: Sendable { case gap, continuous, refresh }
    public let time: Double
    public let value: Double
    public let link: Link
}

public struct AnalysisTrace: Sendable {
    public let metric: AnalysisMetric
    public private(set) var points: [AnalysisPoint] = []
    private var interrupted = true

    public init(_ metric: AnalysisMetric) { self.metric = metric }

    public mutating func breakLine() { interrupted = true }

    /// A refresh link is purely visual, only when verified by the device clock.
    /// A missing observation, unlike a valid zero, ends a continuous segment.
    public mutating func append(_ value: Double?, at time: Double, split: Bool = false,
                                maxGap: Double = 1.5, verifiedRefresh: Bool = false) {
        guard AnalysisRun.validTime(time), let value, metric.accepts(value),
              time >= (points.last?.time ?? 0) else { interrupted = true; return }
        var link = AnalysisPoint.Link.gap
        if let prior = points.last, !split {
            let dt = time - prior.time
            if verifiedRefresh && metric == .power && dt > 0 { link = .refresh }
            else if !interrupted && dt > 0 && dt <= maxGap { link = .continuous }
        }
        points.append(AnalysisPoint(time: time, value: value, link: link))
        interrupted = false
    }
}

public struct AnalysisFrame: Sendable {
    public let time: Double
    public let milliseconds: Double
    public let segment: Int
    public init(time: Double, milliseconds: Double, segment: Int = 0) {
        self.time = time
        self.milliseconds = milliseconds
        self.segment = segment
    }
}

/// Immutable snapshot. Raw sample streams remain independent, including the two
/// clocks in an interleaved POWER-Z export. Importing never writes to history.
public struct AnalysisRun: Identifiable, Sendable {
    public let id = UUID()
    public let title: String
    public let detail: String
    public let duration: Double
    public let traces: [AnalysisMetric: [AnalysisPoint]]
    public let frames: [AnalysisFrame]
    var thermal: ThermalTimeMap?
    var thermalZone: ThermalZone?
    public let reportedLow: Double?
    public let notes: [String]
    public let kind: AnalysisKind

    static func validTime(_ value: Double) -> Bool {
        value.isFinite && (0...315_576_000).contains(value)
    }

    public init(kind: AnalysisKind, title: String, detail: String, duration: Double,
                traces input: [AnalysisTrace], frames: [AnalysisFrame] = [],
                reportedLow: Double? = nil, notes: [String] = []) throws {
        var traces: [AnalysisMetric: [AnalysisPoint]] = [:]
        for trace in input where !trace.points.isEmpty && kind.metrics.contains(trace.metric) {
            traces[trace.metric] = trace.points
        }
        guard !traces.isEmpty || (kind == .performance && !frames.isEmpty) else {
            throw AnalysisError("没有可分析的有效读数")
        }
        var lastFrame = 0.0
        for frame in frames {
            guard Self.validTime(frame.time), frame.time >= lastFrame,
                  AnalysisMetric.frameTime.accepts(frame.milliseconds) else {
                throw AnalysisError("逐帧时间轴异常，无法可靠计算区间指标")
            }
            lastFrame = frame.time
        }
        self.kind = kind
        self.title = title.isEmpty ? "未命名设备" : title
        self.detail = detail
        self.notes = notes
        self.traces = traces
        self.frames = frames
        self.reportedLow = reportedLow.flatMap { AnalysisMetric.low.accepts($0) ? $0 : nil }
        self.duration = max(Self.validTime(duration) ? duration : 0, lastFrame,
                            traces.values.compactMap { $0.last?.time }.max() ?? 0)
    }

    func has(_ metric: AnalysisMetric) -> Bool {
        metric == .frameTime ? !frames.isEmpty : traces[metric] != nil
    }

    func points(_ metric: AnalysisMetric, in range: ClosedRange<Double>) -> ArraySlice<AnalysisPoint> {
        (traces[metric] ?? []).window(range, by: \.time)
    }
}

extension Array {
    func insertionIndex(start: Int = 0, matching condition: (Element) -> Bool) -> Int {
        var lo = start, hi = count
        while lo < hi {
            let mid = lo + (hi - lo) / 2
            if condition(self[mid]) { hi = mid } else { lo = mid + 1 }
        }
        return lo
    }

    func window(_ range: ClosedRange<Double>, by time: KeyPath<Element, Double>) -> ArraySlice<Element> {
        let start = insertionIndex { $0[keyPath: time] >= range.lowerBound }
        let end = insertionIndex(start: start) { $0[keyPath: time] > range.upperBound }
        return self[start..<end]
    }
}

public struct AnalysisError: LocalizedError, Sendable {
    public let errorDescription: String?
    public init(_ message: String) { errorDescription = message }
}
