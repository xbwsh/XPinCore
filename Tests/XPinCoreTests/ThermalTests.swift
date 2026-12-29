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
    a.begin(in: test.root, id: test.id, at: test.start)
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
    #expect(throws: Failure.self) { try b.configure(test.zones) }
    b.pause(elapsed: 0.4)
    #expect(b.state == .paused && b.latest == nil)
    input.send(try test.frame(1.5))
    b.resume(at: test.start.addingTimeInterval(2), elapsed: 0.4)
    input.send(try test.frame(2.3))
    // Stop before the main actor has had a chance to consume the previous frame.
    a.stop(elapsed: 2.4)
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
