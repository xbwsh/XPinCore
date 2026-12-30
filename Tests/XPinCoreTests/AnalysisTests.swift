import Foundation
import Testing
@testable import XPinCore

private func parse(_ raw: String, kind: AnalysisKind = .charging) throws -> AnalysisRun {
    try AnalysisImport.delimited(raw, name: "无关文件名", kind: kind)
}

@Test func nativeEnergyAndEfficiencyUseOnlyMeasuredIntervalsAndPairs() throws {
    var fps = AnalysisTrace(.fps), power = AnalysisTrace(.power), cost = AnalysisTrace(.frameEnergy)
    let rates: [Double?] = [60, 55, nil, 0, 40, 60]
    let watts: [Double?] = [3, nil, 9, 5, 2, 6]
    for i in rates.indices {
        let time = Double(i)
        let marks: Set<PerformanceReport.Mark> = i == 3 ? [.cut] : i == 5 ? [.powerBreak] : []
        PerformanceReport.append(rates[i], to: &fps, at: time, marks: marks)
        PerformanceReport.append(watts[i], to: &power, at: time, marks: marks)
        if let rate = rates[i], let w = watts[i], rate > 0 { cost.append(1_000 * w / rate, at: time) }
    }
    let run = try AnalysisRun(kind: .performance, title: "", detail: "", duration: 5, traces: [fps, power, cost])
    let summary = AnalysisSummary(run)
    #expect(summary.fpsPerWatt == 10)
    #expect(summary.efficiency?.millijoulesPerFrame == 100)
    #expect(summary.stats[.power]?.measuredSeconds == 1)
    #expect(summary.stats[.power]?.wattHours == 3.5 / 3600)
    #expect(AnalysisSummary(run, range: 1...2).fpsPerWatt == nil)
    #expect(AnalysisSummary(run, range: 3...3).efficiency?.millijoulesPerFrame == nil)
    #expect(AnalysisSummary(run, range: 4...5).efficiency?.millijoulesPerFrame == 80)
    #expect(AnalysisSummary(run, range: 4...5).stats[.power]?.wattHours == nil)
    #expect(Set(PerformanceReport.metrics.map(PerformanceReport.header)).count == PerformanceReport.metrics.count)
}

@Test func performanceHardwareColumnsRespectPrimaryBatteryChannel() throws {
    let run = try parse("""
        Data_v4
        Num,time,FPS,GUsage[%],GTemp[℃],Current[mA],Power[mW],Voltage[mV],Current1[mA],Voltage1[mV]
        1,0,60,0,32,-500,2000,4000,600,3900
        2,1000,58,68,42,,2500,,650,3900
        3,2000,59,,,-1,,4100,700,3900
        """, kind: .performance)
    #expect(run.traces[.gpuLoad]?.map(\.value) == [0, 68])
    #expect(run.traces[.gpuTemperature]?.map(\.value) == [32, 42])
    #expect(run.traces[.batteryCurrent]?.map(\.value) == [500])
    #expect(run.traces[.batteryVoltage]?.map(\.value) == [4])
    #expect(run.traces[.power]?.map(\.value) == [2, 2.5])
}

@Test func tableReadsRealTimesAndDoesNotAverageLow() throws {
    let run = try parse("""
        Date,Game,,,,,XPinPerfTest
        DeviceInfo
        Device Name,Device Type,OS
        "Test, Device",Code,Android
        Stat
        Avg(FPS),1%Low(FPS)
        55,31
        Data_v4
        Num,time,FPS,Power[mW],1%Low(FPS),AppCPU[%],Notes
        1,0,60,2500,55,0,双电芯 ×2
        2,1000,50,,44,5,
        3,3000,0,0,31,,
        Summary
        avg,,99,99,,,
        1,4000,99,99,,,
        """, kind: .performance)
    #expect(run.title == "Test, Device")
    #expect(run.traces[.fps]?.map(\.time) == [0,1,3])
    #expect(run.traces[.power]?.map(\.value) == [2.5,0])
    #expect(run.traces[.fps]?.last?.link == .gap)
    let all = AnalysisSummary(run)
    #expect(all.low == 31 && all.lowSource == .reported)
    let part = AnalysisSummary(run, range: 0...1)
    #expect(part.low == nil)
    #expect(part.stats[.fps]?.average == 55)
    #expect(part.stats[.fps]?.deviation == 5)
    #expect(part.fpsPerWatt == 22)
    #expect(all.stats[.appCPU]?.minimum == 0)
    #expect(all.stats[.cpu] == nil)
    #expect(AnalysisSummary(run, range: 3...3).fpsPerWatt == nil)
    #expect(run.traces[.power]?.count == 2)
}

@Test func totalAndAppCPUHaveIndependentColumnsAndLabels() throws {
    let system = try parse("time,TotalCPU[%]\n0,0\n1000,28.5%", kind: .performance)
    #expect(system.traces[.cpu]?.map(\.value) == [0, 28.5])
    #expect(system.traces[.appCPU] == nil)
    let app = try parse("time,应用 CPU[%]\n0,5\n1000,0", kind: .performance)
    #expect(app.traces[.appCPU]?.map(\.value) == [5, 0])
    #expect(app.traces[.cpu] == nil)
    let both = try parse("""
        Data_v4
        Num,time,AppCPU[%],BTemp[℃],整机 CPU[%],Notes
        1,0,4,30,20,
        2,1000,,31,21,剪辑接点
        3,2000,0,32,,
        5,3000,8,33,22,
        """, kind: .performance)
    #expect(both.traces[.cpu]?.map(\.value) == [20, 21, 22])
    #expect(both.traces[.appCPU]?.map(\.value) == [4, 0, 8])
    #expect(both.traces[.temperature]?.map(\.value) == [30, 31, 32, 33])
    #expect(both.traces[.temperature]?.map(\.link) == [.gap, .gap, .continuous, .gap])
    #expect(AnalysisSummary(both).stats[.cpu]?.average == 21)
    #expect(AnalysisSummary(both).stats[.appCPU]?.average == 4)
    #expect(AnalysisMetric.cpu.rawValue == "整机 CPU")
    #expect(AnalysisMetric.appCPU.rawValue == "应用 CPU")
    #expect(AnalysisKind.performance.metrics.contains(.appCPU))
}

@Test func efficiencyRequiresAnObservedOverlapInsideTheSelection() throws {
    let separated = try parse("""
        time,FPS,Power[W]
        0,60,
        1000,60,
        50000,,4
        51000,,4
        100000,60,
        101000,60,
        """, kind: .performance)
    #expect(AnalysisSummary(separated).fpsPerWatt == nil)
    func ratio(_ fps: AnalysisTrace, _ power: AnalysisTrace, _ range: ClosedRange<Double>? = nil) throws -> Double? {
        let run = try AnalysisRun(kind: .performance, title: "A", detail: "", duration: 10, traces: [fps, power])
        return AnalysisSummary(run, range: range).fpsPerWatt
    }
    var fps = AnalysisTrace(.fps), power = AnalysisTrace(.power)
    fps.append(50, at: 0)
    fps.append(70, at: 1, split: true)
    power.append(3, at: 0.4)
    power.append(5, at: 0.6)
    #expect(try ratio(fps, power) == nil)
    fps.append(60, at: 2)
    power.append(4, at: 1.5, split: true)
    #expect(try ratio(fps, power) == 15) // a point inside a continuous span
    #expect(try ratio(fps, power, 1.1...2) == nil) // do not borrow the point at 1
    power.append(4, at: 2)
    #expect(try ratio(fps, power, 2...2) == 15)
    var visual = AnalysisTrace(.power)
    visual.append(4, at: 0.5)
    visual.append(4, at: 3, verifiedRefresh: true)
    #expect(try ratio(fps, visual) == nil)
    var shifted = AnalysisTrace(.power)
    shifted.append(4, at: 0.75)
    shifted.append(4, at: 1.25)
    #expect(try ratio(fps, shifted) == 15)
}

@Test func projectionBatchesKeepFractionalTimeAndZeros() throws {
    var csv = "number;time;FPS;Power[W];1%Low(FPS)\r\n"
    for i in 0...599 { csv += "\(i + 1);\(Double(i)*1001.5);60;1.25;\r\n" }
    csv += "601;601000;%;--;50\r\n"
    let run = try parse(csv, kind: .performance)
    #expect(run.traces[.fps]?.count == 600)
    #expect(run.traces[.power]?.count == 600)
    #expect(run.traces[.power]?.last?.value == 1.25)
    #expect(run.traces[.fps]?.last?.time == 599.8985)
    #expect(AnalysisSummary(run).low == nil)
}

@Test func framesOnlyAndExactIntervals() throws {
    let points = Array(repeating: "1000,10", count: 100) + Array(repeating: "2000,20", count: 100) + ["2000,40"]
    let run = try parse("sampleTime[ms],FTime[ms]\n" + points.joined(separator: "\n"), kind: .performance)
    #expect(run.traces.isEmpty)
    #expect(AnalysisSummary(run).frameCount == 201)
    #expect(AnalysisSummary(run).low == 37.5)
    #expect(AnalysisSummary(run, range: 1...1).low == 100)
    #expect(AnalysisSummary(run, range: 2...2).low == 1_000.0/30)
    #expect(AnalysisSummary(run, range: 1.01...1.99).low == nil)
    let plot = AnalysisPlot(run: run, metric: .frameTime, viewport: 0...2)
    #expect(plot.marks.map(\.value) == [10,40])
    #expect(AnalysisSummary(run).longestInterval == 40)
    #expect(AnalysisSummary(run, range: 1...1).averageInterval == 10)
    let cut = try parse("sampleTime[ms],FTime[ms],segment\n0,10,0\n1000,15,0\n2000,40,1\n3000,20,1", kind: .performance)
    let chart = AnalysisPlot(run: cut, metric: .frameTime, viewport: 0...3)
    #expect(chart.marks.map(\.link) == [.gap,.continuous,.gap,.continuous])
}

@Test func percentStylesAndMidnightInSparseWorkbook() throws {
    let fm = FileManager.default
    let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? fm.removeItem(at: dir) }
    func save(_ path: String, _ xml: String) throws {
        let url = dir.appendingPathComponent(path)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try xml.write(to: url, atomically: true, encoding: .utf8)
    }
    try save("xl/workbook.xml", #"<workbook xmlns:r="urn:test"><sheets><sheet name="表一" r:id="r1"/></sheets></workbook>"#)
    try save("xl/_rels/workbook.xml.rels", """
        <Relationships>
        <Relationship Id="r1" Type="urn:test/worksheet" Target="/xl/worksheets/sheet1.xml"/>
        <Relationship Id="r2" Type="urn:test/sharedStrings" Target="sharedStrings.xml"/>
        <Relationship Id="r3" Type="urn:test/styles" Target="styles.xml"/>
        </Relationships>
        """)
    try save("xl/sharedStrings.xml", "<sst><si><r><t>电</t></r><r><t>量</t></r></si></sst>")
    try save("xl/styles.xml", #"""
        <styleSheet><numFmts><numFmt numFmtId="170" formatCode="0.0%"/>
        <numFmt numFmtId="171" formatCode="0.0\%"/></numFmts>
        <cellStyleXfs><xf numFmtId="9"/></cellStyleXfs>
        <cellXfs><xf numFmtId="0"/><xf numFmtId="10"/><xf numFmtId="170"/><xf numFmtId="171"/></cellXfs>
        </styleSheet>
        """#)
    try save("xl/worksheets/sheet1.xml", """
        <worksheet><sheetData>
        <row><c r="A1" t="inlineStr"><is><t>时间</t></is></c><c r="D1" t="s"><v>0</v></c></row>
        <row><c r="A2"><v>0.999988425925926</v></c><c r="D2" s="1"><v>0.75</v></c></row>
        <row><c r="A3"><v>0</v></c><c r="D3" s="2"><v>0.76</v></c></row>
        <row><c r="A4"><v>0.0000115740740741</v></c><c r="D4" s="3"><v>77</v></c></row>
        <row><c r="A5"><v>0.0000231481481481</v></c><c r="D5" s="1" t="inlineStr"><is><t>78%</t></is></c></row>
        </sheetData></worksheet>
        """)
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
    process.currentDirectoryURL = dir
    process.arguments = ["-qr", "sample.xlsx", "xl"]
    try process.run()
    process.waitUntilExit()
    try #require(process.terminationStatus == 0)
    let url = dir.appendingPathComponent("sample.xlsx")
    let run = try AnalysisImport.read(url, kind: .charging)
    #expect(run.traces[.level]?.map(\.value) == [75,76,77,78])
    #expect(abs(run.duration - 3) < 0.0001)
    #expect(throws: AnalysisError.self) { try AnalysisImport.read(url, kind: .performance) }
    try Data("invalid".utf8).write(to: url)
    #expect(throws: AnalysisError.self) { try AnalysisImport.read(url, kind: .charging) }
}

@Test func interleavedUSBAndPhoneSnapshots() throws {
    let run = try parse("""
        时间,USB功率_W,电量_%,测试用时_s,USB电流_A,USB电压_V,采样段,USB端口,原上位机功率_W
        2026/1/2 01:02:03.000,0,,0,0,5,1,3.1,51
        2026/1/2 01:02:03.020,,40,0.02,,,,,
        2026/1/2 01:02:04.000,10,,1,2,5,1,3.1,50
        2026/1/2 01:02:04.010,,41,1.01,,,,,
        2026/1/2 01:02:05.000,20,,2,4,5,2,3.1,55
        2026/1/2 01:02:06.000,-5,,3,-1,5,2,3.1,54
        2026/1/2 01:02:08.000,90,,5,9,10,2,3.1,80
        """)
    #expect(run.traces[.level]?.map(\.time) == [0.02,1.01])
    #expect(run.traces[.usbPower]?.map(\.value) == [0,10,20,-5,90])
    let all = AnalysisSummary(run)
    let power = try #require(all.stats[.usbPower])
    #expect(power.gaps == 2 && power.measuredSeconds == 2)
    #expect(power.weightedAverage == 6.25 && power.wattHours == 12.5 / 3600.0)
    #expect(AnalysisSummary(run, range: 0.02...1.01).stats[.usbPower]?.weightedAverage == nil)
    #expect(all.charge?.at10 == nil && all.charge?.to80 == nil)
}

@Test func legacyBatteryClockAndStaleSentinel() throws {
    let run = try parse("\u{feff}2026/4/8 23:59:59,0\r\n2026/4/9 00:00:00,-1\r\n2026/4/9 00:00:02,2\r\n")
    #expect(run.traces[.level]?.map(\.value) == [0,2])
    #expect(run.traces[.level]?.map(\.time) == [0,3])
    #expect(run.traces[.level]?.last?.link == .gap)
    #expect(run.traces[.usbPower] == nil)
    let english = try parse("Time\tBattery (%)\n23:59:59\t25%\n00:00:01\t27%")
    #expect(english.duration == 2)
    let serial = try parse("时间,电量\n45800,18\n45800.00001157408,19")
    #expect(abs(serial.duration - 1) < 0.001)
}

@Test func chargeMilestonesAreFirstObservedNotInterpolated() throws {
    let run = try parse("""
        测试用时_s,电量_%
        0.1,10
        200,32
        599.4,71
        600.2,72
        760.5,83
        1700,99
        1803,100
        """)
    let c = try #require(AnalysisSummary(run).charge)
    #expect(c.firstLevel == 10 && c.at10?.value == 72)
    #expect(c.to80 == 760.5 && c.to100 == 1803)
    #expect(c.at30 == nil && c.trickle == nil)
    let part = try #require(AnalysisSummary(run, range: 200...760.5).charge)
    #expect(part.to80 == 560.5 && part.firstLevel == 32 && part.at10 == nil)
    #expect(AnalysisSummary(run, range: 760.5...1803).charge?.to80 == nil)
    #expect(AnalysisSummary(run, range: 201...760.5).charge?.to80 == nil)
}

@Test func usbCadencePortAndWallBreak() throws {
    let run = try parse("""
        时间,测试用时_s,USB功率_mW,USB电流_mA,USB电压_mV,USB端口
        01:02:03.0,0,10000,2000,5000,A
        01:02:03.1,0.1,10000,2000,5000,A
        01:02:03.3,0.3,10000,2000,5000,A
        01:02:03.4,0.4,10000,2000,5000,B
        01:03:03.5,0.5,10000,2000,5000,B
        """)
    let s = AnalysisSummary(run)
    #expect(s.stats[.usbPower]?.measuredSeconds == 0.1)
    #expect(s.stats[.voltage]?.average == 5 && s.stats[.current]?.average == 2)
    #expect(s.stats[.usbPower]?.gaps == 3)
    #expect(s.stats[.level] == nil && s.charge?.to100 == nil)
}

@Test func chargingCadenceRespectsLocalSegmentsAndFlagsAmbiguousLegacyFiles() throws {
    let legacy = try parse("""
        测试用时_s,USB功率_W,采样段
        0,5,1
        0.1,5,1
        0.4,5,1
        0.7,5,1
        0.8,5,1
        """)
    let stats = try #require(AnalysisSummary(legacy).stats[.usbPower])
    #expect(abs(stats.measuredSeconds - 0.2) < 1e-8)
    #expect(stats.gaps == 2)
    #expect(legacy.notes.contains { $0.contains("推断") })
    let mixed = try parse("""
        测试用时_s,USB功率_W,采样段,USB端口
        0,5,1,A
        0.1,5,1,A
        0.2,5,1,A
        0.3,5,1,A
        0.4,5,2,A
        1.4,5,2,A
        1.5,5,2,B
        2.5,5,2,B
        """)
    let local = try #require(AnalysisSummary(mixed).stats[.usbPower])
    #expect(abs(local.measuredSeconds - 2.3) < 1e-8)
    #expect(local.gaps == 2)
    #expect(!mixed.notes.contains { $0.contains("推断") })
}

@Test func noMeasurementFromUnsupportedColumnsOrBrokenClock() throws {
    for text in ["时间,温度\n12:00:00,25", "序号,电量\n1,42", "0,50\n1,51", "时间,电量\n12:00:01,42\n12:00:00,50",
                 "时间,电量\n12:00:00,101", "时间,电量\n12:00:00,\"50", "time,FPS,Power[mW]\n0,60,5000",
                 "测试用时_s,电量,设备\n0,50,a\n1,55,b", "Data_v4\ntime,Power[mW]\n0,5000"] {
        #expect(throws: AnalysisError.self) { try parse(text) }
    }
    #expect(throws: AnalysisError.self) { try parse("Num,FPS\n1,60", kind: .performance) }
    #expect(throws: AnalysisError.self) { try parse("time,FPS\n1000,60\n0,60", kind: .performance) }
}

@Test func originalMeterCsvHasIndependentTimestamps() throws {
    let run = try parse("""
        时间戳,电压_V,电流_A,功率_W,最大功率_W,最大功率时电压_V,最大功率时电流_A
        2026-12-26 12:01:01.002,5,2,10,100,10,10
        2026-12-26 12:01:01.102,5,1,5,100,10,10
        """)
    #expect(run.traces[.level] == nil)
    #expect(run.traces[.usbPower]?.map(\.value) == [10,5])
    #expect(abs(run.duration - 0.1) < 0.00001)
    #expect(AnalysisSummary(run).stats[.usbPower]?.weightedAverage == 7.5)
}

@Test func chargeEndRequiresActualContinuityAndObservationAfterFull() throws {
    func duration(until stop: Int = 730, powerGap: Int? = nil, batteryGap: Int? = nil,
                  rebound: Set<Int> = []) throws -> Double? {
        var level = AnalysisTrace(.level), power = AnalysisTrace(.usbPower)
        for second in 0...stop {
            level.append(second == batteryGap ? nil : (second >= 10 ? 100 : 99), at: Double(second) + 0.1)
            let watts = second < 10 ? 10.0 : (rebound.contains(second) ? 6.0 : 0.25)
            power.append(second == powerGap ? nil : watts, at: Double(second) + 0.05)
        }
        let run = try AnalysisRun(kind: .charging, title: "", detail: "", duration: Double(stop),
                                  traces: [level,power])
        return AnalysisSummary(run).charge?.trickle
    }
    #expect(try duration() == 720)
    #expect(try duration(until: 729) == nil)
    #expect(try duration(powerGap: 50) == nil)
    #expect(try duration(powerGap: 715) == nil)
    #expect(try duration(batteryGap: 700) == nil)
    #expect(try duration(rebound: [620,710]) == nil)
}

@Test func chartDownsamplingPreservesPeaksAndGaps() throws {
    var trace = AnalysisTrace(.power)
    for i in 0...9000 { trace.append(i == 397 ? 20 : i == 1604 ? 0 : 3, at: Double(i), split: i == 4090) }
    let run = try AnalysisRun(kind: .performance, title: "A", detail: "", duration: 9000, traces: [trace])
    let plot = AnalysisPlot(run: run, metric: .power, viewport: 20...8990)
    #expect(plot.marks.count < plot.data.count)
    #expect(plot.marks.contains { $0.value == 20 } && plot.marks.contains { $0.value == 0 })
    #expect(plot.marks.first { $0.time >= 4090 }?.link == .gap)
    #expect(plot.nearest(397.1, tolerance: 0.25)?.value == 20)
    #expect(plot.nearest(396.5, tolerance: 0.25) == nil)
    #expect(AnalysisSummary(run).stats[.power]?.count == 9001)
}

@Test func rangeEntryAndVisibleDomain() {
    #expect(AnalysisFormat.parseTime("01:02:03.45") == 3723.45)
    #expect(AnalysisFormat.parseTime("20：30") == 1230)
    #expect(AnalysisFormat.parseTime("nan") == nil)
    #expect(AnalysisFormat.parseTime("4:60") == nil)
    #expect(AnalysisFormat.parseTime("10.02") == 10.02)
    #expect(AnalysisFormat.clock(59.9998, precision: 3) == "01:00.000")
}

@Test @MainActor func workspaceHandlesRemovalDeduplicationAndCancellation() async throws {
    let store = AnalysisWorkspace(.charging)
    let run = try parse("时间,电量\n01:00:00,45\n01:00:01,46")
    let entry = AnalysisRecord(id: UUID(), name: "A", date: Date(), subtitle: "", duration: 1, revision: "1") { [run] }
    store.toggle(entry)
    store.toggle(entry)
    #expect(store.pending.isEmpty && store.items.isEmpty)
    store.toggle(entry)
    for _ in 0..<60 where !store.pending.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
    #expect(store.visible.count == 1)
    store.selection = 0...0.5
    store.setVisible(run.id)
    #expect(store.visible.isEmpty && store.selection == nil)
    store.setVisible(run.id)
    #expect(store.visible.count == 1)
    store.reconcile([])
    #expect(store.items.isEmpty && store.hidden.isEmpty)
    store.toggle(entry)
    store.clear()
    await Task.yield()
    #expect(store.items.isEmpty && store.pending.isEmpty)
}
