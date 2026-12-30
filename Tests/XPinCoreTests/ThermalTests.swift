import Foundation
import Testing
@testable import XPinCore

private struct ThermalFixture {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("xpin-test-" + UUID().uuidString)
    let start = Date(timeIntervalSince1970: 1_700_000_000)
    let id = UUID()
    var layout: ThermalLayout { ThermalLayout(url: root.appendingPathComponent("layout/regions.json")) }
    let zones = [
        ThermalZone(number: 1, name: "左, \"测试\"", box: .init(from: .init(x: 1, y: 1), to: .init(x: 0, y: 0))),
        ThermalZone(number: 2, name: "=右侧", box: .init(from: .init(x: 190, y: 254), to: .init(x: 191, y: 255)))
    ]

    func frame(_ seconds: Double, high: UInt16 = 3100) throws -> CameraFrame {
        var raw = [UInt16](repeating: 2980, count: C200Decoder.width * C200Decoder.height)
        raw[0] = high
        raw[raw.count - 1] = 3200
        raw[300] = 3700 // Hottest pixel is outside both rectangles.
        let reading = try #require(C200Decoder.decode(raw.withUnsafeBytes { Data($0) }))
        return CameraFrame(time: .now, received: start.addingTimeInterval(seconds), reading: reading)
    }

    func cleanup() { try? FileManager.default.removeItem(at: root) }
}

@Test func thermalPhoneLabelsFollowTheBoundRegionAndDevice() throws {
    let zones = ThermalFixture().zones
    let left = zones[0], right = zones[1]
    let page = ThermalPageContext(backTitle: "返回性能", back: {}, deviceName: "iQOO 16 #1",
                                  otherDevices: [("iQOO 16 #2", [right])])
    let editing = page.phoneLabels(for: zones, selected: [], checked: [left.id])
    #expect(editing[left.id]?.detail == "待绑定 iQOO 16 #1")
    #expect(editing[left.id]?.tag == "iQOO 16 #1")
    #expect(editing[right.id]?.detail == "已绑定 iQOO 16 #2")
    let shared = page.phoneLabels(for: zones, selected: zones)
    #expect(shared[left.id]?.tag == "iQOO 16 #1")
    #expect(shared[right.id]?.tag == "iQOO 16 #1 +1")
    #expect(shared[right.id]?.detail == "已绑定 iQOO 16 #1、iQOO 16 #2")
    let removing = page.phoneLabels(for: zones, selected: [right], checked: [])
    #expect(removing[right.id]?.detail == "待解除 iQOO 16 #1  ·  已绑定 iQOO 16 #2")
    #expect(removing[left.id]?.tag == "未绑定")
    // Renaming keeps the binding, replacing a region with the same number
    // or moving its bounds cannot attribute another phone's measurement to it.
    var changed = right
    changed.name = "新名称"
    #expect(page.otherOwners(of: changed) == ["iQOO 16 #2"])
    changed.box = left.box
    #expect(page.otherOwners(of: changed).isEmpty)
    let replacement = ThermalZone(number: right.number, name: right.name, box: right.box)
    #expect(page.otherOwners(of: replacement).isEmpty)
    let replay = ThermalPageContext(backTitle: "返回分析", back: {}, deviceName: "测试时的手机")
    #expect(replay.phoneLabels(for: zones, selected: zones)[right.id]?.detail == "已绑定 测试时的手机")
    let layout = ThermalPageContext(backTitle: "返回连接", back: {})
    #expect(layout.phoneLabels(for: zones, selected: zones).isEmpty)
}

@Test func thermalLayoutCanRetryAfterWriterUnlocks() throws {
    let test = ThermalFixture()
    defer { test.cleanup() }
    let layout = test.layout
    try layout.save(test.zones, replacing: [])
    let lock = layout.url.deletingLastPathComponent().appendingPathComponent("regions.lock")
    let writer = try FileHandle(forUpdating: lock)
    defer { try? writer.close() }
    try #require(flock(writer.fileDescriptor, LOCK_EX | LOCK_NB) == 0)
    #expect(throws: Failure.self) { try layout.save([], replacing: test.zones) }
    #expect(try layout.load() == test.zones)
    try #require(flock(writer.fileDescriptor, LOCK_UN) == 0)
    try layout.save([], replacing: test.zones)
    #expect(try layout.load().isEmpty)
}

@Test func thermalLayoutProtectsConcurrentEditorsAndHistory() throws {
    let test = ThermalFixture()
    defer { test.cleanup() }
    let layout = test.layout
    #expect(try layout.load().isEmpty)
    try layout.save(test.zones, replacing: [])
    let snapshot = try layout.load()
    #expect(snapshot == test.zones)
    var invalid = test.zones
    invalid[0].name = "  =右侧 "
    #expect(throws: Failure.self) { try layout.save(invalid, replacing: snapshot) }
    #expect(throws: Failure.self) { try layout.save([test.zones[0], test.zones[0]], replacing: snapshot) }
    try layout.save([test.zones[0]], replacing: snapshot)
    #expect(throws: Failure.self) { try layout.save([], replacing: snapshot) }
    #expect(try layout.load() == [test.zones[0]])
    let track = ThermalTrack(root: test.root, id: test.id, start: test.start, zones: snapshot)
    #expect(ThermalRecord.load(in: test.root, id: test.id) == nil)
    let frame = try test.frame(0.25)
    let stats = snapshot.map { $0.box.stats(in: frame.reading) }
    #expect(stats[0].hottest == .init(x: 0, y: 0))
    #expect(stats[1].hottest == .init(x: 191, y: 255))
    #expect(abs(stats[0].meanC - 27.85) < 0.0001)
    #expect(stats.map(\.maxC) == [36.85, 46.85])
    #expect(try track.append(frame, stats: stats))
    try track.finish(elapsed: 0.5)
    let record = try #require(ThermalRecord.load(in: test.root, id: test.id))
    #expect(record.info.zones == snapshot)
    let text = try String(contentsOf: record.measurements, encoding: .utf8)
    #expect(text.contains("\"框1 左, \"\"测试\"\" 最高_℃\""))
    #expect(text.contains("\"框2 =右侧 最高_℃\""))
    #expect(text.contains("0.250000,0,0,36.85,27.850,24.85,0,0,46.85,30.350,24.85,191,255"))
    let exported = record.directory.appendingPathComponent("my-own.csv")
    try Data("keep".utf8).write(to: exported)
    let copy = test.root.appendingPathComponent("export")
    try record.export(to: copy)
    #expect(throws: Failure.self) { try record.export(to: copy) }
    #expect(!FileManager.default.fileExists(atPath: copy.appendingPathComponent("my-own.csv").path))
    try ThermalRecord.remove(in: test.root, id: test.id)
    let restored = try #require(ThermalRecord.load(directory: copy))
    #expect(restored.info == record.info)
    #expect(try ThermalArchive(url: restored.archive).read(0).pixels == frame.reading.pixels)
    #expect(ThermalRecord.load(in: test.root, id: test.id) == nil)
    #expect(try Data(contentsOf: exported) == Data("keep".utf8))
}

@Test func thermalClocksFollowPauseCutsAndCameraGaps() async throws {
    let test = ThermalFixture()
    defer { test.cleanup() }
    let track = ThermalTrack(root: test.root, id: test.id, start: test.start, zones: test.zones)
    func add(_ seconds: Double) throws -> Bool {
        let frame = try test.frame(seconds)
        return try track.append(frame, stats: test.zones.map { $0.box.stats(in: frame.reading) })
    }
    #expect(try !add(-0.1))
    #expect(try add(0.2))
    #expect(try !add(0.2))
    #expect(try !add(0.1))
    #expect(try add(0.5))
    track.resume(at: test.start.addingTimeInterval(40), elapsed: 0.6)
    #expect(try !add(39.9))
    #expect(try add(40.1))
    #expect(try add(40.4))
    #expect(try add(43.4))
    try track.finish(elapsed: 4.3)
    let record = try #require(ThermalRecord.load(in: test.root, id: test.id))
    let archive = try ThermalArchive(url: record.archive)
    #expect(archive.durationUS == 4_100_000)
    #expect(archive.entries.map(\.elapsedUS) == [0, 300_000, 500_000, 800_000, 3_800_000])
    #expect(archive.entries[2].unixMS == 1_700_000_040_100)
    let runs = try await record.analysisRuns(kind: .charging, duration: 4.3, name: "测试")
    #expect(runs.map(\.title) == record.regionNames)
    let run = try #require(runs.first)
    let points = try #require(run.traces[.zoneMax])
    #expect(points.map(\.link) == [.gap, .continuous, .gap, .continuous, .gap])
    #expect(points.map(\.time) == [0.2, 0.5, 0.7, 1, 4])
    #expect(run.traces[.zoneMean]?.first?.value == 27.85)
    #expect(run.traces[.zoneMin]?.first?.value == 24.85)
    #expect(run.traces[.temperature] == nil)
    let plot = AnalysisPlot(run: run, metric: .zoneMax, viewport: 0...4.3)
    #expect(plot.nearest(0.49, tolerance: 0.02)?.time == 0.2)
    #expect(plot.nearest(0.19, tolerance: 0.02) == nil)
    #expect(plot.nearest(3.99, tolerance: 0.2) == nil)
    let map = try #require(run.thermal)
    #expect(map.frame(at: 0.1, archive: archive) == nil)
    #expect(map.frame(at: 0.5, archive: archive) == 1)
    #expect(map.frame(at: 2.1, archive: archive) == nil)
    #expect(map.frame(at: 4.2, archive: archive) == 4)
    let spans = [ThermalSpan(original: 0...0.4, visibleStart: 0),
                 ThermalSpan(original: 0.8...4.2, visibleStart: 0.4)]
    let edited = try await record.analysisRuns(kind: .performance, duration: 3.8, name: "测试",
                                                origin: test.start.addingTimeInterval(0.1), spans: spans)
    let cut = try #require(edited.last)
    let editedPoints = try #require(cut.traces[.zoneMax])
    #expect(editedPoints.count == 4)
    #expect(editedPoints[2].link == .gap)
    #expect(abs(editedPoints[2].time - 0.5) < 0.000_001)
    #expect(cut.thermal?.frame(at: 0.45, archive: archive) == nil)
    #expect(cut.thermal?.frame(at: 0.51, archive: archive) == 3)
}

@Test func thermalPeaksUseTheOriginalFPSWindows() throws {
    let test = ThermalFixture()
    defer { test.cleanup() }
    let track = ThermalTrack(root: test.root, id: test.id, start: test.start, zones: test.zones)
    let live = ThermalPeakBuffer()
    // All frames arrive before the delayed phone batches. The hottest pixel
    // in the first second is neither the last frame nor the full-image high.
    for (seconds, high) in [(0.2, 3300), (0.6, 3100), (1.0, 3150), (1.3, 3200), (1.9, 3000), (4.2, 3500)] {
        let frame = try test.frame(seconds, high: UInt16(high))
        let stats = test.zones.map { $0.box.stats(in: frame.reading) }
        #expect(try track.append(frame, stats: stats))
        live.append(stats.map(\.maxC), at: frame.received)
    }
    try track.finish(elapsed: 5)
    let ends = (0...5).map { test.start.addingTimeInterval(Double($0)) }
    let expected: [[Double]?] = [nil, [56.85, 46.85], [46.85, 46.85], nil, nil, [76.85, 46.85]]
    #expect(ends.map { live.take(through: $0) } == expected)
    let file = try #require(ThermalRecord.load(in: test.root, id: test.id))
    #expect(try file.peakTemperatures(at: ends) == expected)
    #expect(try file.peakTemperatures(at: [ends[3]]) == [nil])
    #expect(try ThermalArchive(url: file.archive).entries.count == 6)

    // A damaged or truncated region table can be recovered from the original
    // rectangles and frame timestamps. No data source means empty Excel cells.
    let table = try String(contentsOf: file.measurements, encoding: .utf8)
    let partial = table.split(separator: "\n").prefix(5).joined(separator: "\n")
        .replacingOccurrences(of: "0.200000,0,0,56.85", with: "8.200000,0,0,99.95")
        .replacingOccurrences(of: "1.300000,3,0,46.85", with: "1.300000,3,0,NaN")
    try partial.write(to: file.measurements, atomically: true, encoding: .utf8)
    #expect(try file.peakTemperatures(at: ends) == expected)
    try FileManager.default.removeItem(at: file.measurements)
    #expect(try file.peakTemperatures(at: ends) == expected)
    try FileManager.default.removeItem(at: file.archive)
    #expect(try file.peakTemperatures(at: ends) == Array(repeating: nil, count: ends.count))
    try table.write(to: file.measurements, atomically: true, encoding: .utf8)
    #expect(try file.peakTemperatures(at: ends) == expected)

    // A late measurement cannot leak into a following tick or span a gap.
    live.append([99], at: ends[4])
    live.append([-1], at: ends[5].addingTimeInterval(0.3))
    #expect(live.take(through: ends[5].addingTimeInterval(0.4)) == [-1])
    #expect(live.take(through: ends[5].addingTimeInterval(0.8)) == nil)
}

private final class ManualThermalSource: @unchecked Sendable {
    private let lock = NSLock()
    private var receiver: ThermalReceiver?
    private var count = 0
    var opens: Int { lock.withLock { count } }
    var streaming: Bool { lock.withLock { receiver != nil } }

    func read(_ stop: DispatchSemaphore, _ deliver: @escaping ThermalReceiver) throws {
        let first = lock.withLock {
            count += 1
            receiver = deliver
            return count == 1
        }
        defer { lock.withLock { receiver = nil } }
        if first { throw Failure("test disconnect") }
        _ = stop.wait(timeout: .now() + 8)
    }

    func send(_ frame: CameraFrame) {
        let callback = lock.withLock { receiver }
        callback?(frame)
    }
}

@MainActor
private func waitThermal(_ check: () -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(3)
    while !check(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(8)) }
    try #require(check())
}

@Test @MainActor func thermalPageHandsPreviewToRecordingWithoutReopeningCamera() async throws {
    let test = ThermalFixture()
    defer { test.cleanup() }
    let input = ManualThermalSource()
    let source = ThermalSource { stop, receive in try input.read(stop, receive) }
    let session = ThermalSession(source: source, layout: test.layout)
    defer { session.stop(elapsed: 2) }
    session.preview()
    try await waitThermal { session.state == .unavailable }
    session.retry()
    try await waitThermal { input.streaming }
    input.send(try test.frame(0.1))
    try await waitThermal { session.latest != nil }
    try session.configure(test.zones)
    session.begin(in: test.root, id: test.id, at: test.start.addingTimeInterval(0.2))
    session.closePreview() // The editor disappears when the live page replaces it.
    input.send(try test.frame(0.3))
    try await waitThermal { session.latest?.count == 1 }
    #expect(session.recording && session.regionCount == 2 && input.opens == 2)
    session.stop(elapsed: 1)
    try await waitThermal { !input.streaming }
    let file = try #require(session.record)
    #expect(try ThermalArchive(url: file.archive).entries.count == 1)

    session.preview()
    try await waitThermal { input.streaming }
    session.closePreview()
    try await waitThermal { !input.streaming }
    #expect(session.state == .off && session.record == file)

    session.preview()
    session.begin(in: nil, id: UUID(), at: test.start)
    session.closePreview()
    #expect(!session.active && session.issue != nil)
}

@Test @MainActor func thermalSessionsShareOneStreamWithIndependentBoxesAndClocks() async throws {
    let test = ThermalFixture()
    defer { test.cleanup() }
    let input = ManualThermalSource()
    let source = ThermalSource { stop, receive in try input.read(stop, receive) }
    let a = ThermalSession(source: source, layout: test.layout)
    let b = ThermalSession(source: source, layout: test.layout)
    let second = UUID()
    defer { a.stop(elapsed: 3); b.stop(elapsed: 3) }
    a.begin(in: test.root, id: test.id, at: test.start)
    #expect(!a.active && !a.enabled && input.opens == 0)
    try a.configure(test.zones)
    a.begin(in: test.root, id: test.id, at: test.start, samplePeaks: true)
    try await waitThermal { a.state == .unavailable }
    #expect(a.active && a.problem == "test disconnect" && !a.hasCapture)
    a.retry()
    try await waitThermal { input.streaming }
    b.preview()
    input.send(try test.frame(0.3))
    try await waitThermal { b.latest != nil && a.latest?.count == 1 }
    #expect(!b.hasCapture)
    try b.configure([test.zones[1]])
    b.closePreview()
    b.begin(in: test.root, id: second, at: test.start.addingTimeInterval(0.4))
    input.send(try test.frame(0.6))
    try await waitThermal { b.latest?.count == 1 && a.latest?.count == 2 }
    #expect(a.latest?.elapsed == 600_000 && b.latest?.elapsed == 200_000)
    #expect(b.latest?.values.map(\.maxC) == [46.85])
    #expect(a.latest?.values.map(\.maxC) == [36.85, 46.85])
    #expect(a.takePeaks(at: test.start.addingTimeInterval(1)) == [36.85, 46.85])
    #expect(a.sampledPeaks == [36.85, 46.85])
    #expect(!b.samplingPeaks && b.takePeaks(at: test.start.addingTimeInterval(1)) == nil)
    #expect(throws: Failure.self) { try b.configure(test.zones) }
    b.pause(elapsed: 0.4)
    #expect(b.state == .paused && b.latest == nil)
    input.send(try test.frame(1.5))
    b.resume(at: test.start.addingTimeInterval(2), elapsed: 0.4)
    input.send(try test.frame(2.3))
    // Stop before the main actor has had a chance to consume the previous frame.
    a.stop(elapsed: 2.4)
    #expect(!a.samplingPeaks && a.sampledPeaks == nil)
    #expect(input.streaming)
    input.send(try test.frame(2.6))
    b.stop(elapsed: 1.2)
    try await waitThermal { !input.streaming }
    #expect(input.opens == 2)
    #expect(a.record?.regionNames == test.zones.map(\.name))
    #expect(b.record?.regionNames == [test.zones[1].name])
    let left = try #require(a.record)
    let right = try #require(b.record)
    #expect(try ThermalArchive(url: left.archive).entries.count == 4)
    #expect(try ThermalArchive(url: right.archive).entries.map(\.elapsedUS) == [0, 500_000, 800_000])
    #expect(a.latest == nil && b.latest == nil)
    try b.configure([])
    b.begin(in: test.root, id: UUID(), at: test.start)
    #expect(!b.hasCapture && !b.active && !input.streaming)
}
