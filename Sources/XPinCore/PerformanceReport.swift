import Foundation

/// Stable, unit-bearing labels shared by the native workbook writer and reader.
/// Detail columns with no measurements may be omitted or reordered.
public enum PerformanceReport {
    public static let title = "XPinPerfTest · 性能报告"
    public static let overview = "概览", samples = "采样明细", frames = "逐帧"
    public static let elapsed = "测试用时 [s]", notes = "采样标记", low = "1% Low [FPS]"
    public static let metrics: [AnalysisMetric] = [
        .fps, .low, .power, .temperature, .cpu, .appCPU, .gpuLoad, .gpuClock, .gpuTemperature,
        .appRSS, .batteryCurrent, .batteryVoltage, .frameEnergy
    ]

    public static func header(_ metric: AnalysisMetric) -> String {
        let name: String
        switch metric {
        case .low: name = "累计 1% Low"
        case .appCPU: name = "主进程 CPU"
        case .gpuTemperature: name = "GPU 最高温"
        default: name = metric.rawValue
        }
        return "\(name) [\(metric.unit)]"
    }

    // A refresh is a chart link only. Never integrate the intervening time.
    public enum Mark: String, Sendable {
        case cut = "剪辑接点", gap = "连接中断", missing = "缓存缺包", layer = "帧源切换"
        case powerBreak = "功耗断点", refresh = "电池刷新间隔"
    }

    public static func append(_ value: Double?, to trace: inout AnalysisTrace, at time: Double, marks: Set<Mark>) {
        var split = !marks.isDisjoint(with: [.cut, .gap, .missing])
        switch trace.metric {
        case .fps, .low: split = split || marks.contains(.layer)
        case .power, .batteryCurrent, .batteryVoltage: split = split || marks.contains(.powerBreak)
        case .frameEnergy: split = split || marks.contains(.powerBreak) || marks.contains(.layer)
        default: break
        }
        trace.append(value, at: time, split: split, verifiedRefresh: marks.contains(.refresh))
    }
}

/// Compare the same observations on both sides of the ratio. An actual
/// zero-FPS sample can still consume power, but cannot produce a per-tick ratio.
public struct FrameEfficiency: Sendable {
    private var frames = 0.0, watts = 0.0
    public var framesPerWatt: Double? { watts > 0 ? frames / watts : nil }
    public var millijoulesPerFrame: Double? { frames > 0 ? 1_000 * watts / frames : nil }

    public init() {}

    public mutating func add(fps: Double?, power: Double?) {
        guard let fps, let power, fps.isFinite, power.isFinite, fps >= 0, power >= 0 else { return }
        frames += fps
        watts += power
    }

    init(fps: ArraySlice<AnalysisPoint>, power: ArraySlice<AnalysisPoint>) {
        var i = fps.startIndex, j = power.startIndex
        while i < fps.endIndex && j < power.endIndex {
            if fps[i].time < power[j].time { i += 1 }
            else if power[j].time < fps[i].time { j += 1 }
            else {
                add(fps: fps[i].value, power: power[j].value)
                i += 1
                j += 1
            }
        }
    }
}
