import Foundation

final class PerformanceTable {
    private let name: String
    private var device = "", app = "", date = "", os = ""
    private var native = false, dual = false, edited = false
    private var frames = FrameTable()
    private var metrics = PerformanceReport.metrics.map(AnalysisTrace.init)
    private var duration = 0.0, sampleCount = 0
    private var reportedLow: Double?

    init(name: String) { self.name = name }

    static func workbook(_ book: AnalysisWorkbook, name: String) throws -> AnalysisRun {
        if let summary = book.sheets.first(where: { $0.name == PerformanceReport.overview }),
           let detail = book.sheets.first(where: { $0.name == PerformanceReport.samples }) {
            let table = PerformanceTable(name: name)
            try book.rows(in: summary, receive: table.readOverview)
            if table.native {
                try book.rows(in: detail, receive: table.readSamples)
                for sheet in book.sheets where sheet.name == PerformanceReport.frames ||
                    sheet.name.hasPrefix(PerformanceReport.frames + "_") {
                    table.frames.beginPage()
                    try book.rows(in: sheet, receive: table.frames.read)
                }
                return try table.result()
            }
        }
        throw AnalysisError("请选择 XPin 精简版或详细版 Excel 报告")
    }

    private var lowColumn: Int?
    private func readOverview(_ row: [String]) {
        if row.cell(1) == PerformanceReport.title { native = true; return }
        guard native else { return }
        if let lowColumn { reportedLow = row.number(lowColumn) }
        lowColumn = row.firstIndex(of: PerformanceReport.low)
        for i in [1, 5] {
            let value = row.cell(i + 1)
            switch row.cell(i) {
            case "设备": device = value
            case "应用": app = value
            case "系统": os = value
            case "开始时间": date = value
            case "功耗倍率": dual = value == "×2"
            case "已删除采样": edited = (Int(value) ?? 0) > 0
            default: break
            }
        }
    }

    private var elapsedColumn: Int?, noteColumn: Int?
    private var sampleColumns: [Int?] = []
    private func readSamples(_ row: [String]) throws {
        guard let elapsedColumn else {
            guard let time = row.firstIndex(of: PerformanceReport.elapsed) else { return }
            self.elapsedColumn = time
            noteColumn = row.firstIndex(of: PerformanceReport.notes)
            sampleColumns = metrics.map { row.firstIndex(of: PerformanceReport.header($0.metric)) }
            return
        }
        guard let time = row.number(elapsedColumn), AnalysisRun.validTime(time), time >= duration else {
            throw AnalysisError("采样时间缺失、倒退或超出范围，请检查采样明细")
        }
        let marks = Set(row.cell(noteColumn).components(separatedBy: " · ").compactMap(PerformanceReport.Mark.init(rawValue:)))
        for i in metrics.indices where sampleColumns[i] != nil {
            PerformanceReport.append(row.number(sampleColumns[i]), to: &metrics[i], at: time, marks: marks)
        }
        duration = time
        sampleCount += 1
        guard sampleCount <= 500_000 else { throw AnalysisError("性能采样过多，请分段导入") }
    }

    func read(_ row: [String]) throws {
        try frames.read(row)
    }

    func result() throws -> AnalysisRun {
        guard sampleCount > 0 || !frames.rows.isEmpty else {
            throw AnalysisError("缺少时间和有效性能数据，支持 XPin Excel 和逐帧 CSV")
        }
        var notes: [String] = []
        if dual { notes.append("文件已按双电芯修正") }
        if edited { notes.append("已剪辑") }
        if frames.rows.isEmpty { notes.append("不含逐帧间隔") }
        if frames.unrecognized { notes.append("有无法识别的逐帧表") }
        let source = native ? "XPin Excel" : "逐帧 CSV"
        let details = [app, os, date, source, device.isEmpty ? "" : name].filter { !$0.isEmpty }
        return try AnalysisRun(kind: .performance, title: device.isEmpty ? name : device,
                               detail: details.joined(separator: " · "), duration: duration,
                               traces: metrics, frames: frames.unrecognized ? [] : frames.rows,
                               reportedLow: reportedLow, notes: notes)
    }
}

private final class FrameTable {
    var rows: [AnalysisFrame] = []
    private var time: Int?, interval: Int?, segment: Int?
    private var previousSegment: String?
    private var part = 0
    var hasHeader: Bool { time != nil && interval != nil }
    private var unsupported = false
    var unrecognized: Bool { unsupported || (pages > 0 && !hasHeader) }
    private var pages = 0

    func beginPage() {
        if pages > 0 && !hasHeader { unsupported = true }
        pages += 1
        time = nil
        interval = nil
    }

    func read(_ row: [String]) throws {
        guard hasHeader else {
            let keys = row.keys
            guard let i = keys.column("ftimems","ftime"), let t = keys.column("sampletimems","timems","time") else { return }
            interval = i
            time = t
            segment = keys.column("segment")
            return
        }
        guard let t = row.number(time), let ms = row.number(interval),
              AnalysisMetric.frameTime.accepts(ms), AnalysisRun.validTime(t / 1_000) else {
            part += 1
            return
        }
        if let segment {
            let label = row.cell(segment)
            if previousSegment != label { part += 1 }
            previousSegment = label
        }
        guard rows.count < 4_000_000 else { throw AnalysisError("逐帧间隔过多，请分段导入") }
        rows.append(AnalysisFrame(time: t / 1_000, milliseconds: ms, segment: part))
    }
}
