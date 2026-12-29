import Foundation

/// A battery tick and a meter tick are separate events. Blank cells in the
/// other stream are normal and must neither create a zero nor end its segment.
final class ChargingTable {
    private struct Column {
        let index: Int
        let scale: Double
        func value(_ row: [String]) -> Double? { row.number(index).map { $0 * scale } }
    }
    private struct Meter {
        let time: Double, wall: Double?
        let segment: String, port: String
        let power, voltage, current: Double?
    }
    private let name: String
    private var levelIndex: Int?, wallIndex: Int?, portIndex: Int?, segmentIndex: Int?, deviceIndex: Int?
    private var elapsed: Column?, power: Column?, voltage: Column?, current: Column?
    private var origin: Double?, lastWall: Double?
    private var lastLevelWall: Double?
    private var levels = AnalysisTrace(.level)
    private var meter: [Meter] = []
    private var duration = 0.0, day = 0.0, device = ""
    private var rowCount = 0, skipped = 0
    private var firstRow = true, performanceReport = false
    private(set) var recognized = false
    private var dateCache = (key: "", offset: 0.0)
    private var calendar = Calendar(identifier: .gregorian)

    init(name: String) {
        self.name = name
        // A legacy wall-clock export has no time zone. Use nominal calendar
        // seconds, independent of the current Mac's time zone and DST.
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
    }

    func read(_ row: [String]) throws {
        guard !performanceReport else { return }
        if !recognized {
            let canBeLegacy = firstRow
            firstRow = false
            let header = row.keys
            if header.prefix(4).contains("datav4") || header.contains("fps") || header.contains("1%lowfps") {
                // PerfDog's Power[mW] describes the phone, never the USB port.
                performanceReport = true
                return
            }
            func unit(_ base: [String], _ milli: [String]) -> Column? {
                if let i = header.firstIndex(where: base.contains) { return Column(index: i, scale: 1) }
                if let i = header.firstIndex(where: milli.contains) { return Column(index: i, scale: 0.001) }
                return nil
            }
            elapsed = unit(["测试用时s","用时s","时间s","elapsedseconds","elapseds","times","time/s","elapsedtime/s","持续时间s"],
                           ["测试用时ms","时间ms","timems","elapsedms","elapsedmilliseconds"])
            wallIndex = header.column("时间","时间戳","采样时间","绝对时间","timestamp","time","datetime","elapsedtime","经过时间","测试用时")
            levelIndex = header.column("电量%","电量","电池电量%","电池电量","battery%","level%","batterylevel","battery","soc%","soc")
            power = unit(["usb功率w","usbpowerw","powerw","power/w","功率w","vbuspowerw"],
                         ["usb功率mw","usbpowermw","powermw","power/mw","功率mw"])
            voltage = unit(["usb电压v","usbvoltagev","vbusv","vbus/v","电压v","voltagev"],
                           ["usb电压mv","usbvoltagemv","vbusmv","vbus/mv","电压mv","voltagemv"])
            current = unit(["usb电流a","usbcurrenta","ibusa","ibus/a","电流a","currenta"],
                           ["usb电流ma","usbcurrentma","ibusma","ibus/ma","电流ma","currentma"])
            segmentIndex = header.column("采样段","segment")
            portIndex = header.column("usb端口","端口","port")
            deviceIndex = header.column("设备","设备名称","device","devicename")
            if elapsed != nil || wallIndex != nil {
                guard levelIndex != nil || power != nil || voltage != nil || current != nil else { return }
                recognized = true
                return
            }
            // XPin's original time,level CSV (including a copy saved as XLSX).
            let looksLikeDate = row.cell(0).contains(":") || (row.number(0) ?? 0) >= 20_000
            guard canBeLegacy, row.count == 2, looksLikeDate, clock(row.cell(0)) != nil,
                  row.number(1) != nil else { return }
            recognized = true
            wallIndex = 0
            levelIndex = 1
        }

        let wall = clock(row.cell(wallIndex))
        if let wall, origin == nil { origin = wall }
        let time: Double?
        if let elapsed { time = elapsed.value(row) }
        else if let wall, let origin { time = wall - origin }
        else { time = nil }
        if let time, time < duration { throw AnalysisError("充电记录时间倒退，请分开导入不同场次") }
        guard let time, AnalysisRun.validTime(time) else {
            skipped += 1
            levels.breakLine()
            if !meter.isEmpty { needsBreak = true }
            return
        }
        let label = row.cell(deviceIndex)
        if !label.isEmpty {
            guard device.isEmpty || device == label else { throw AnalysisError("同一张表中有多台设备，请按设备分别导入") }
            device = label
        }
        rowCount += 1
        guard rowCount <= 1_000_000 else { throw AnalysisError("充电记录过长，请分段导入") }
        duration = time
        if !row.cell(levelIndex).isEmpty {
            let cut = wallBreak(wall, after: lastLevelWall, limit: 1.5)
            levels.append(row.number(levelIndex), at: time, split: cut)
            lastLevelWall = wall
        }
        let meterRow = [power, voltage, current].contains { !row.cell($0?.index).isEmpty }
        if meterRow {
            if needsBreak { breaks.insert(meter.count); needsBreak = false }
            meter.append(Meter(time: time, wall: wall, segment: row.cell(segmentIndex), port: row.cell(portIndex),
                               power: power?.value(row), voltage: voltage?.value(row), current: current?.value(row)))
        }
    }

    private var needsBreak = false
    private var breaks = Set<Int>()

    private func wallBreak(_ wall: Double?, after previous: Double?, limit: Double) -> Bool {
        guard wallIndex != nil else { return false }
        guard let wall, let previous else { return true }
        return wall < previous || wall - previous > limit
    }

    private func timeOfDay(_ seconds: Double) -> Double {
        if let lastWall, lastWall - day > 23 * 3600, seconds < 3600 { day += 86_400 }
        lastWall = day + seconds
        return day + seconds
    }

    private func clock(_ raw: String) -> Double? {
        guard !raw.isEmpty else { return nil }
        if let serial = Double(raw), serial.isFinite {
            // Excel dates and fractional days, not a guessed row interval.
            if (20_000...100_000).contains(serial) { return serial * 86_400 }
            if (0..<1).contains(serial) { return timeOfDay(serial * 86_400) }
            if (1e12...1e13).contains(serial) { return serial / 1000 }
            if (1e9...1e10).contains(serial) { return serial }
            return nil
        }
        let parts = raw.split(whereSeparator: { $0 == " " || $0 == "T" })
        guard (1...2).contains(parts.count), let clock = parts.last else { return nil }
        let fields = clock.split(separator: ":", omittingEmptySubsequences: false)
        guard fields.count == 3, let h = Int(fields[0]), (0...9999).contains(h),
              let m = Int(fields[1]), (0..<60).contains(m),
              let s = Double(fields[2]), (0..<60).contains(s) else { return nil }
        let seconds = Double(h * 3600 + m * 60) + s
        if parts.count == 1 { return timeOfDay(seconds) }
        let key = String(parts[0])
        if key != dateCache.key {
            let ymd = key.split(whereSeparator: { $0 == "/" || $0 == "-" })
            guard ymd.count == 3, let y = Int(ymd[0]), let month = Int(ymd[1]), let d = Int(ymd[2]),
                  (1900...9999).contains(y), (1...12).contains(month), (1...31).contains(d) else { return nil }
            let components = DateComponents(year:y, month:month, day:d)
            guard components.isValidDate(in: calendar), let date = calendar.date(from: components) else { return nil }
            dateCache = (key, date.timeIntervalSince1970)
        }
        return dateCache.offset + seconds
    }

    func result() throws -> AnalysisRun {
        guard recognized else { throw AnalysisError("缺少时间和电量或 USB 测量列，支持旧版电量 CSV、POWER-Z 明细和带表头的工作表") }
        var watts = AnalysisTrace(.usbPower), volts = AnalysisTrace(.voltage), amps = AnalysisTrace(.current)
        // Never bridge an explicit boundary. Older files may omit breaks
        // within a segment. Estimate cadence locally so another port or
        // recording period cannot change the threshold for this one.
        var first = 0, inferred = false
        while first < meter.count {
            var end = first + 1, fast = 0, positive = 0
            while end < meter.count, !breaks.contains(end),
                  meter[end].port == meter[first].port, meter[end].segment == meter[first].segment {
                let dt = meter[end].time - meter[end - 1].time
                if dt > 0 {
                    positive += 1
                    if dt <= 0.180001 { fast += 1 }
                }
                end += 1
            }
            // At a tie use the tighter limit to avoid integrating lost ticks.
            // Allow one microsecond for the precision of exported timestamps.
            let limit = fast > 0 && fast * 2 >= positive ? 0.180001 : 1.500001
            if positive > 0 && (meter[first].segment.isEmpty || (fast > 0 && fast < positive)) { inferred = true }
            for i in first..<end {
                let p = meter[i]
                let cut = i == first || wallBreak(p.wall, after: meter[i - 1].wall, limit: limit)
                watts.append(p.power, at: p.time, split: cut, maxGap: limit)
                volts.append(p.voltage, at: p.time, split: cut, maxGap: limit)
                amps.append(p.current, at: p.time, split: cut, maxGap: limit)
            }
            first = end
        }
        var notes: [String] = []
        if inferred { notes.append("电表采样间隔由时间戳推断，缺测可能影响积分") }
        if elapsed == nil { notes.append("按原表时钟计算用时") }
        if skipped > 0 { notes.append("\(skipped) 行时间无效，已跳过") }
        if levels.points.isEmpty { notes.append("无电量读数") }
        if watts.points.isEmpty { notes.append("无 USB 功率读数") }
        let title = device.isEmpty ? name : device
        let source = device.isEmpty ? "外部充电记录" : name
        return try AnalysisRun(kind: .charging, title: title, detail: source,
                               duration: duration, traces: [levels, watts, volts, amps], notes: notes)
    }
}
