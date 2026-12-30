import Foundation
import JavaScriptCore

/// The Data_v4 part of xpkjExcel-js/parser.js, scoped to selected columns and
/// bounded batches. Only this bundled function is evaluated. File contents
/// cross the JS boundary as data, never as executable text. @FrameInfo sheets
/// are consumed directly by Swift to avoid copying millions of XML cells to JS.
private final class DataV4 {
    // Same order as cols in parseData. The other fields are time, skipped, note.
    static let metrics: [AnalysisMetric] = [.fps, .low, .power, .cpu, .appCPU, .temperature,
                                            .gpuLoad, .gpuTemperature, .batteryCurrent, .batteryVoltage]
    // Keep empty fields in place. An empty measurement and a measured zero
    // are different, including in numeric cells encoded as text by Excel.
    private static let script = #"""
    (function (header) {
      function index(...keys) {
        for (const key of keys) {
          const i = header.indexOf(key);
          if (i >= 0) return i;
        }
        return -1;
      }
      const num = index('num','number');
      const ms = index('time','timems','时间ms','测试用时ms');
      const s = index('times','测试用时s','elapsedseconds','elapseds');
      const absolute = index('abstime','abstimems');
      const power = index('powermw','整机功耗mw');
      const watts = index('powerw','整机功耗w');
      const cols = [index('fps','帧率fps','帧率'), index('1%lowfps','1%low'),
                    power < 0 ? watts : power, index('totalcpu%','整机cpu%'), index('appcpu%','应用cpu%'),
                    index('btemp℃','电池温度℃'), index('gusage%'), index('gtemp℃'),
                    index('currentma'), index('voltagemv')];
      const note = index('notes');
      if ((ms < 0 && s < 0 && absolute < 0) || cols.every(i => i < 0)) return null;
      function toNum(v) {
        if (v === undefined || v === null || String(v).trim() === '') return null;
        const raw = String(v).trim().replace(/%$/, '').replace(/^(\d{1,3}(,\d{3})+)(\.\d+)?$/, v => v.replace(/,/g,''));
        if (!/^[+-]?(?:\d+(?:\.\d*)?|\.\d+)(?:e[+-]?\d+)?$/i.test(raw)) return null;
        const n = Number(raw);
        return Number.isFinite(n) ? n : null;
      }
      let lastNum = null, finished = false, start = null;
      return function parseData(rows) {
        const out = [];
        for (const row of rows) {
          if (finished) break;
          if (/^(summary|avg|max)$/i.test(String(row[0]).trim())) continue;
          const n = toNum(row[num]);
          const t = toNum(row[ms >= 0 ? ms : s >= 0 ? s : absolute]);
          if (t === null || (num >= 0 && n === null)) continue;
          if (n !== null && lastNum !== null && n <= lastNum) { finished = true; break; }
          const skipped = n !== null && lastNum !== null && n > lastNum + 1;
          lastNum = n;
          if (start === null) start = t;
          const time = ms >= 0 ? t / 1000 : s >= 0 ? t : (t - start) / 1000;
          const values = cols.map(i => toNum(row[i]));
          if (power >= 0 && values[2] !== null) values[2] /= 1000;
          // Match the primary power channel only. A second sub-sample
          // (Current1/Voltage1) has no independent time column in Data_v4.
          if (!(values[2] > 0)) { values[8] = null; values[9] = null; }
          if (values[8] !== null) values[8] = Math.abs(values[8]);
          if (values[9] !== null) values[9] = values[9] > 0 ? values[9] / 1000 : null;
          out.push([time, ...values, skipped, String(row[note] || '')]);
        }
        return out;
      };
    })
    """#

    private let context: JSContext
    private let parse: JSValue
    private var pending: [[String]] = []
    private var buffered = 0

    init?(_ header: [String]) {
        guard let context = JSContext(), let fn = context.evaluateScript(Self.script),
              let parse = fn.call(withArguments: [header]), parse.isObject else { return nil }
        self.context = context
        self.parse = parse
    }

    func append(_ row: [String], apply: ([Any]) throws -> Void) throws {
        pending.append(row)
        buffered += row.count
        if pending.count >= 256 || buffered > 32_768 { try flush(apply) }
    }

    func flush(_ apply: ([Any]) throws -> Void) throws {
        guard !pending.isEmpty else { return }
        try Task.checkCancellation()
        guard let values = parse.call(withArguments: [pending])?.toArray() as? [[Any]],
              context.exception == nil else { throw AnalysisError("无法解析 Data_v4 采样列") }
        pending.removeAll(keepingCapacity: true)
        buffered = 0
        for row in values {
            guard row.count == Self.metrics.count + 3 else { throw AnalysisError("Data_v4 采样列数量异常") }
            try apply(row)
        }
    }
}

final class PerformanceTable {
    private let name: String
    private var rowCount = 0
    private var device = "", app = "", date = "", os = ""
    private var next = "", columns: [String] = []
    private var native = false, explicitData = false, dual = false, edited = false
    private var data: DataV4?
    private var frames = FrameTable()
    private var powerTicks: [PowerTick] = []
    private var metrics = DataV4.metrics.map(AnalysisTrace.init)
    private var duration = 0.0, sampleCount = 0
    private var reportedLow: Double?

    init(name: String) { self.name = name }

    static func workbook(_ book: AnalysisWorkbook, name: String) throws -> AnalysisRun {
        if let summary = book.sheets.first(where: { $0.name == PerformanceReport.overview }),
           let detail = book.sheets.first(where: { $0.name == PerformanceReport.samples }) {
            let table = PerformanceTable(name: name)
            try book.rows(in: summary, receive: table.readOverview)
            if table.native {
                table.metrics = PerformanceReport.metrics.map(AnalysisTrace.init)
                try book.rows(in: detail, receive: table.readSamples)
                for sheet in book.sheets where sheet.name == PerformanceReport.frames ||
                    sheet.name.hasPrefix(PerformanceReport.frames + "_") {
                    table.frames.beginPage()
                    try book.rows(in: sheet, receive: table.frames.read)
                }
                return try table.result()
            }
        }
        let frameSheets = book.sheets.filter { $0.name.lowercased().hasPrefix("@frameinfo") }
        let regular = book.sheets.filter { !$0.name.hasPrefix("@") && !["quality","metrics"].contains($0.name.lowercased()) }
        let sheets = regular.filter { $0.name.lowercased() == "all" } + regular.filter { $0.name.lowercased() != "all" }
        for sheet in sheets {
            let table = PerformanceTable(name: name)
            try book.rows(in: sheet, receive: table.read)
            guard table.data != nil || table.frames.hasHeader else { continue }
            if table.data != nil {
                try table.finish()
                if table.native, let quality = book.sheets.first(where: { $0.name.lowercased() == "quality" }) {
                    let clock = ExportedPowerClock(table.powerTicks)
                    try book.rows(in: quality, receive: clock.read)
                    if let trace = clock.result { table.metrics[2] = trace }
                }
                table.powerTicks = []
                for page in frameSheets {
                    table.frames.beginPage()
                    try book.rows(in: page, receive: table.frames.read)
                }
            }
            return try table.result()
        }
        throw AnalysisError("找不到可识别的性能数据，请选择 XPin 报告或性能狗 Data_v4 报表")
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
        if let data { try data.append(row, apply: append); return }
        if frames.hasHeader { try frames.read(row); return }
        rowCount += 1
        let keys = row.keys
        if rowCount == 1 {
            native = row.contains { $0.lowercased().hasPrefix("xpinperftest") }
            if native || row.contains(where: { $0.lowercased().contains("perfdog") }) {
                date = row.cell(0)
                app = row.cell(1)
            }
        }
        if keys.contains("ftimems") || keys.contains("ftime") {
            if !keys.contains("fps") { try frames.read(row); return }
        }
        if keys.prefix(4).contains("datav4") {
            explicitData = true
            next = "data"
            return
        }
        if keys.prefix(4).contains("deviceinfo") { next = "device"; return }
        if keys.prefix(4).contains("stat") { next = "stat"; return }
        switch next {
        case "device", "stat":
            columns = keys
            next += "Values"
        case "deviceValues":
            let model = row.cell(columns.column("devicetype"))
            device = native || model.isEmpty ? row.cell(columns.column("devicename")) : model
            os = row.cell(columns.column("os"))
            next = ""
        case "statValues":
            reportedLow = row.number(columns.column("1%lowfps","1%low"))
            next = ""
        default:
            if explicitData || keys.column("fps", "帧率", "帧率fps", "totalcpu%", "整机cpu%", "appcpu%", "应用cpu%") != nil {
                data = DataV4(keys)
                if data == nil && explicitData { throw AnalysisError("Data_v4 缺少真实时间或可识别的指标列") }
            }
        }
    }

    private func append(_ row: [Any]) throws {
        guard let time = row[0] as? Double, AnalysisRun.validTime(time), time >= duration else {
            throw AnalysisError("采样时间倒退或超出范围，请检查报表")
        }
        let note = (row.last as? String) ?? ""
        let cut = note.contains("剪辑接点")
        dual = dual || note.contains("双电芯 ×2")
        edited = edited || cut || note.contains("已删除")
        let split = (row[row.count - 2] as? Bool == true) || cut || note.contains("连接中断") || note.contains("缓存缺包")
        if native {
            powerTicks.append(PowerTick(time: time, watts: row[3] as? Double, split: split || note.contains("仅逐帧补录")))
        }
        for i in metrics.indices {
            metrics[i].append(row[i+1] as? Double, at: time, split: split)
        }
        duration = time
        sampleCount += 1
        guard sampleCount <= 500_000 else { throw AnalysisError("性能采样过多，请分段导入") }
    }

    private func finish() throws { try data?.flush(append) }

    func result() throws -> AnalysisRun {
        try finish()
        guard sampleCount > 0 || !frames.rows.isEmpty else {
            throw AnalysisError("缺少时间和有效性能数据，支持 Data_v4 报表和逐帧 CSV")
        }
        var notes: [String] = []
        if dual { notes.append("文件已按双电芯修正") }
        if edited { notes.append("已剪辑") }
        if frames.rows.isEmpty { notes.append("不含逐帧间隔") }
        if frames.unrecognized { notes.append("有无法识别的逐帧表") }
        let source = native ? "XPin Excel" : explicitData ? "Data_v4" : "外部文件"
        let details = [app, os, date, source, device.isEmpty ? "" : name].filter { !$0.isEmpty }
        return try AnalysisRun(kind: .performance, title: device.isEmpty ? name : device,
                               detail: details.joined(separator: " · "), duration: duration,
                               traces: metrics, frames: frames.unrecognized ? [] : frames.rows,
                               reportedLow: reportedLow, notes: notes)
    }
}

private struct PowerTick {
    let time: Double
    let watts: Double?
    let split: Bool
}

/// Only XPin's full workbook has a Quality row for each visible sample, in
/// export order. The original sample IDs may be non-contiguous after edits.
/// Old workbooks without this clock keep exactly their Data_v4 measurements.
private final class ExportedPowerClock {
    private let ticks: [PowerTick]
    private var columns: [String] = []
    private var count = 0, invalid = false, hasClock = false
    private var priorID: Int?, priorSegment: String?
    private var accepted: UInt64?, connected: UInt64?
    private var output = AnalysisTrace(.power)

    init(_ ticks: [PowerTick]) { self.ticks = ticks }

    func read(_ row: [String]) {
        guard !invalid else { return }
        if columns.isEmpty {
            let keys = row.keys
            guard keys.first == "sampleid" else { return }
            guard keys.contains("电池updatetime"), keys.contains("功耗状态") else { invalid = true; return }
            columns = keys
            return
        }
        guard ticks.indices.contains(count), let id = Int(row.cell(0)), id >= 0,
              priorID.map({ id > $0 }) ?? true else { invalid = true; return }
        let tick = ticks[count]
        func field(_ key: String) -> String { row.cell(columns.firstIndex(of: key)) }
        let segment = field("segment")
        if tick.split || priorID != id - 1 || priorSegment != segment ||
            (count > 0 && (tick.time <= ticks[count - 1].time || tick.time - ticks[count - 1].time > 1.5)) ||
            field("仅逐帧") == "1" || (Int(field("丢包数")) ?? 0) > 0 {
            connected = nil
            output.breakLine()
        }
        count += 1
        priorID = id
        priorSegment = segment
        let status = field("功耗状态")
        guard let stamp = UInt64(field("电池updatetime")), stamp > 0 else {
            connected = nil
            output.append(tick.watts, at: tick.time)
            return
        }
        hasClock = true
        guard let watts = tick.watts, AnalysisMetric.power.accepts(watts), stamp > (accepted ?? 0),
              !status.hasPrefix("电池未刷新") else {
            if stamp != connected || !status.hasPrefix("电池未刷新") { connected = nil }
            output.breakLine()
            return
        }
        let refresh = connected != nil && status.hasPrefix("电池放电") &&
                      tick.time - (output.points.last?.time ?? tick.time) > 1.5
        output.append(watts, at: tick.time, verifiedRefresh: refresh)
        accepted = stamp
        connected = status.hasPrefix("电池放电") ? stamp : nil
    }

    var result: AnalysisTrace? {
        !invalid && count == ticks.count && hasClock ? output : nil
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
