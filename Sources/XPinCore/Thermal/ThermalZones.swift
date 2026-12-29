import Foundation

/// A named rectangle in native sensor coordinates. Its identity is independent
/// of any device, USB port, or phone sampling connection.
struct ThermalZone: Codable, Identifiable, Hashable, Sendable {
    let id: UUID
    var name: String
    var box: Selection
    let number: Int

    init(number: Int, name: String? = nil, box: Selection) {
        self.id = UUID()
        self.number = number
        self.name = name ?? "框 \(number)"
        self.box = box
    }

    static let palette: [UInt32] = [0x51e4fc, 0xffdc54, 0x80f4a5, 0xf6a9ff, 0xff956b, 0xaeb7ff, 0x77edd3, 0xffaec2]
    var color: UInt32 { Self.palette[(number - 1) % Self.palette.count] }

    static func valid(_ zones: [Self]) -> Bool {
        var ids = Set<UUID>(), numbers = Set<Int>(), names = Set<String>()
        return zones.allSatisfy { zone in
            let area = zone.box
            let key = zone.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return !key.isEmpty && !key.contains(where: { $0.isNewline || $0.asciiValue == 0 }) &&
                zone.number > 0 && zone.number < Int.max && numbers.insert(zone.number).inserted &&
                ids.insert(zone.id).inserted && names.insert(key).inserted &&
                area.x0 >= 0 && area.x1 < C200Decoder.width && area.x0 <= area.x1 &&
                area.y0 >= 0 && area.y1 < C200Decoder.height && area.y0 <= area.y1
        }
    }
}

/// Share only the reusable layout. Each recording stores its own immutable copy.
struct ThermalLayout: Sendable {
    let url: URL
    static var shared: Self {
        let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return Self(url: root.appendingPathComponent("XPinCore/C200Pro/regions-v1.json"))
    }

    func load() throws -> [ThermalZone] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        let zones = try JSONDecoder().decode([ThermalZone].self, from: Data(contentsOf: url))
        guard ThermalZone.valid(zones) else { throw Failure("测温框布局无效，请重新画框。") }
        return zones
    }

    func save(_ zones: [ThermalZone], replacing previous: [ThermalZone]) throws {
        guard ThermalZone.valid(zones) else { throw Failure("请给每个框填写不同的名称，并检查框的位置。") }
        let root = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let fd = Darwin.open(root.appendingPathComponent("regions.lock").path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw Failure("无法保存测温框布局。") }
        defer { close(fd) }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            throw Failure("测温框布局正在使用，请稍后重试。")
        }
        // A concurrently launched helper can briefly retain the open file
        // description until exec. Release the lock before closing our copy.
        defer { _ = flock(fd, LOCK_UN) }
        guard try load() == previous else {
            throw Failure("另一窗口已修改布局，请关闭后重新打开并选择测温框。")
        }
        try JSONEncoder().encode(zones).write(to: url, options: .atomic)
    }
}

struct ThermalMetadata: Codable, Equatable, Sendable {
    let startedAt: Date
    let firstFrameUS: Int64
    let zones: [ThermalZone]
}

public struct ThermalRecord: Sendable, Equatable {
    let directory: URL
    let info: ThermalMetadata
    var archive: URL { directory.appendingPathComponent("capture.xthermal") }
    var measurements: URL { directory.appendingPathComponent("regions.csv") }
    public var regionNames: [String] { info.zones.map(\.name) }

    static func folder(_ root: URL, _ id: UUID) -> URL {
        root.appendingPathComponent("Thermal", isDirectory: true).appendingPathComponent(id.uuidString, isDirectory: true)
    }

    public static func load(in root: URL, id: UUID) -> ThermalRecord? {
        load(directory: folder(root, id))
    }

    static func load(directory: URL) -> ThermalRecord? {
        guard let data = try? Data(contentsOf: directory.appendingPathComponent("layout.json")),
              let info = try? JSONDecoder().decode(ThermalMetadata.self, from: data),
              !info.zones.isEmpty, ThermalZone.valid(info.zones), info.firstFrameUS >= 0,
              info.firstFrameUS <= 315_576_000_000_000, info.startedAt.timeIntervalSince1970.isFinite else { return nil }
        let record = Self(directory: directory, info: info)
        return FileManager.default.fileExists(atPath: record.archive.path) ? record : nil
    }

    private static let components = ["capture.xthermal", "temperatures.csv", "layout.json", "regions.csv"]

    /// Keep the immutable region metadata with the matrices for offline replay.
    func export(to target: URL, progress: (Double) throws -> Void = { _ in }) throws {
        let fm = FileManager.default
        guard !fm.fileExists(atPath: target.path) else { throw Failure("请使用新的文件夹名称。") }
        let temp = target.deletingLastPathComponent().appendingPathComponent(".xpin-" + UUID().uuidString)
        try fm.createDirectory(at: temp, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: temp) }
        for (i, name) in Self.components.enumerated() {
            try progress(Double(i) / Double(Self.components.count))
            let file = directory.appendingPathComponent(name)
            let properties = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard properties.isRegularFile == true, properties.isSymbolicLink != true else {
                throw Failure("无法导出热像文件 " + name)
            }
            try fm.copyItem(at: file, to: temp.appendingPathComponent(name))
        }
        try progress(1)
        try fm.moveItem(at: temp, to: target)
    }

    /// Delete only private capture outputs. User exports, even if saved beside
    /// the original by hand, are not part of the test's deletion.
    public static func remove(in root: URL, id: UUID) throws {
        let folder = folder(root, id)
        let fm = FileManager.default
        guard fm.fileExists(atPath: folder.path) else { return }
        for path in [folder.deletingLastPathComponent(), folder] {
            guard try path.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else {
                throw Failure("热像目录指向了其他位置，未清理文件。")
            }
        }
        for name in components {
            let file = folder.appendingPathComponent(name)
            guard fm.fileExists(atPath: file.path) else { continue }
            guard try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
                throw Failure("热像文件类型异常，未清理 \(name)。")
            }
            try fm.removeItem(at: file)
        }
        _ = Darwin.rmdir(folder.path)
    }
}

/// The only writer for one phone test or one multi-phone charging test.
/// File I/O and per-region statistics run on the thermal delivery queue.
final class ThermalTrack {
    private let directory: URL
    private let start: Date
    let zones: [ThermalZone]
    private var writer: ThermalRecording?
    private var csv: FileHandle?
    private(set) var record: ThermalRecord?
    private(set) var segment = 0
    private var segmentStart: Date
    private var accumulated: Double = 0
    private(set) var lastUS: Int64 = -1
    private(set) var count = 0

    convenience init(root: URL, id: UUID, start: Date, zones: [ThermalZone]) {
        self.init(directory: ThermalRecord.folder(root, id), start: start, zones: zones)
    }

    init(directory: URL, start: Date, zones: [ThermalZone]) {
        self.directory = directory
        self.start = start
        segmentStart = start
        self.zones = zones
    }

    func resume(at date: Date, elapsed: Double) {
        segmentStart = date
        accumulated = elapsed
        segment += 1
    }

    private func prepare(first: Int64) throws {
        guard !zones.isEmpty && ThermalZone.valid(zones) else { throw Failure("请先选择至少一个测温框。") }
        try FileManager.default.createDirectory(at: directory.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let writer = try ThermalRecording(directory: directory)
        let info = ThermalMetadata(startedAt: start, firstFrameUS: first, zones: zones)
        let file = ThermalRecord(directory: directory, info: info)
        try JSONEncoder().encode(info).write(to: directory.appendingPathComponent("layout.json"), options: .atomic)
        var fields = ["接收时间_unix_ms", "测试用时_s", "帧序号", "采样段"]
        for zone in zones {
            // The numeric prefix keeps user-entered labels as ordinary spreadsheet text.
            let name = "框\(zone.number) " + zone.name.replacingOccurrences(of: "\"", with: "\"\"")
            for title in ["最高_℃", "平均_℃", "最低_℃", "热点X", "热点Y"] {
                fields.append("\"\(name) \(title)\"")
            }
        }
        try Data(("\u{feff}" + fields.joined(separator: ",") + "\n").utf8)
            .write(to: file.measurements, options: .withoutOverwriting)
        let table = try FileHandle(forWritingTo: file.measurements)
        try table.seekToEnd()
        self.writer = writer
        self.csv = table
        record = file
    }

    func append(_ frame: CameraFrame, stats: [RegionStats]) throws -> Bool {
        let time = accumulated + frame.received.timeIntervalSince(segmentStart)
        guard frame.received >= segmentStart, time >= 0, time < 315_576_000 else { return false }
        let us = Int64((time * 1_000_000).rounded())
        guard us > lastUS else { return false }
        if writer == nil { try prepare(first: us) }
        guard let record, let writer, let csv, stats.count == zones.count else { throw Failure("无法保存测温框数据。") }
        let index = writer.count
        try writer.append(frame, elapsedUS: us - record.info.firstFrameUS)
        var row = String(format: "%lld,%.6f,%d,%d", frame.unixMS, Double(us) / 1e6, index, segment)
        for stat in stats {
            row += String(format: ",%.2f,%.3f,%.2f,%d,%d", stat.maxC, stat.meanC, stat.minC,
                          stat.hottest.x, stat.hottest.y)
        }
        try csv.write(contentsOf: Data((row + "\n").utf8))
        lastUS = us
        count = writer.count
        return true
    }

    func finish(elapsed: Double) throws {
        guard let writer, let record, let csv else { return }
        defer { self.writer = nil; self.csv = nil }
        let end = (0...315_576_000).contains(elapsed) ? Int64((elapsed * 1e6).rounded()) : lastUS
        try writer.finish(durationUS: end - record.info.firstFrameUS)
        try csv.synchronize()
        try csv.close()
    }
}
