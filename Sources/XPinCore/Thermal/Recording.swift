import Foundation
import zlib

struct Failure: LocalizedError, Sendable {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

struct CameraFrame: Sendable {
    let time: ContinuousClock.Instant
    let received: Date
    let reading: C200Temperature

    static let header = "received_unix_ms,center_c,max_c,min_c,mean_c,hot_x,hot_y"
    var unixMS: Int64 { Int64(received.timeIntervalSince1970 * 1000) }
    var csv: String {
        String(format: "%lld,%.2f,%.2f,%.2f,%.2f,%d,%d", unixMS, reading.center, reading.maximum,
               reading.minimum, reading.mean, reading.hotX, reading.hotY)
    }

    static func microseconds(_ duration: Duration) -> Int64 {
        let parts = duration.components
        return parts.seconds * 1_000_000 + parts.attoseconds / 1_000_000_000_000
    }
}

private let signature = Data("XPIN-C200/1 192x256 LE16 dK zlib\n".utf8)
private let maxBlock = Int(compressBound(uLong(C200Decoder.payloadBytes)))

private extension Data {
    mutating func writeLE<N: FixedWidthInteger>(_ number: N) {
        var value = number.littleEndian
        Swift.withUnsafeBytes(of: &value) { append(contentsOf: $0) }
    }

    func integer<N: FixedWidthInteger>(at offset: Int) -> N {
        withUnsafeBytes { N(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: N.self)) }
    }
}

/// Append each matrix independently so an interrupted recording remains readable.
final class ThermalRecording {
    let directory: URL
    var archive: URL { directory.appendingPathComponent("capture.xthermal") }
    private let stream: FileHandle
    private let table: FileHandle
    private var start: ContinuousClock.Instant?
    private(set) var count = 0
    private(set) var elapsedUS: Int64 = -1
    private var closed = false

    init(directory: URL) throws {
        self.directory = directory
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        let binary = directory.appendingPathComponent("capture.xthermal")
        let csv = directory.appendingPathComponent("temperatures.csv")
        try signature.write(to: binary, options: .withoutOverwriting)
        try Data((CameraFrame.header + ",elapsed_us,frame\n").utf8).write(to: csv, options: .withoutOverwriting)
        stream = try FileHandle(forWritingTo: binary)
        table = try FileHandle(forWritingTo: csv)
        try stream.seekToEnd()
        try table.seekToEnd()
    }

    func append(_ frame: CameraFrame, elapsedUS projected: Int64? = nil) throws {
        if start == nil { start = frame.time }
        let elapsed = projected ?? CameraFrame.microseconds(frame.time - start!)
        guard !closed, elapsed > elapsedUS else { throw Failure("录制时间异常或文件已关闭。") }
        var packed = Data(count: maxBlock)
        var length = uLongf(maxBlock)
        let pixels = frame.reading.pixels
        let result = packed.withUnsafeMutableBytes { dst in
            pixels.withUnsafeBytes { src in
                compress2(dst.bindMemory(to: UInt8.self).baseAddress, &length,
                          src.bindMemory(to: UInt8.self).baseAddress, uLong(src.count), Z_BEST_SPEED)
            }
        }
        guard result == Z_OK else { throw Failure("无法压缩温度矩阵。") }
        var record = Data(capacity: 20 + Int(length))
        record.writeLE(elapsed)
        record.writeLE(frame.unixMS)
        record.writeLE(UInt32(length))
        record.append(packed.prefix(Int(length)))
        try stream.write(contentsOf: record)
        try table.write(contentsOf: Data("\(frame.csv),\(elapsed),\(count)\n".utf8))
        count += 1
        elapsedUS = elapsed
    }

    func finish(at end: ContinuousClock.Instant = .now, durationUS: Int64? = nil) throws {
        guard !closed else { return }
        closed = true
        if let start, count > 0 {
            // Bound the final hold if the device disappeared while recording.
            let endUS = min(elapsedUS + 1_000_000, max(elapsedUS + 1_000, durationUS ?? CameraFrame.microseconds(end - start)))
            var tail = Data()
            tail.writeLE(endUS)
            tail.writeLE(Int64(0))
            tail.writeLE(UInt32(0))
            try stream.write(contentsOf: tail)
        }
        try stream.synchronize()
        try table.synchronize()
        try stream.close()
        try table.close()
    }
}

/// Index only the small headers. Seeking never loads an entire long session.
final class ThermalArchive {
    struct Entry {
        let elapsedUS, unixMS: Int64
        fileprivate let offset: UInt64
        fileprivate let length: Int
    }
    let url: URL
    let entries: [Entry]
    let durationUS: Int64
    let interrupted: Bool
    private let stream: FileHandle

    init(url: URL) throws {
        self.url = url
        stream = try FileHandle(forReadingFrom: url)
        let size = try stream.seekToEnd()
        try stream.seek(toOffset: 0)
        guard try stream.read(upToCount: signature.count) == signature else {
            throw Failure("文件不是支持的 XPin C200 Pro 热像记录。")
        }
        var cursor = UInt64(signature.count)
        var index = [Entry]()
        var end: Int64?
        while cursor + 20 <= size {
            try stream.seek(toOffset: cursor)
            guard let header = try stream.read(upToCount: 20), header.count == 20 else { break }
            cursor += 20
            let us: Int64 = header.integer(at: 0)
            let ms: Int64 = header.integer(at: 8)
            let length = Int(header.integer(at: 16) as UInt32)
            guard us >= 0, us <= Int64.max / 1000, us > (index.last?.elapsedUS ?? -1),
                  !index.isEmpty || us == 0, length <= maxBlock else {
                throw Failure("第 \(index.count + 1) 帧的时间或长度无效。")
            }
            if length == 0 {
                guard cursor == size, ms == 0 else { throw Failure("热像记录结束标记异常。") }
                end = us
                break
            }
            guard cursor + UInt64(length) <= size else { break }
            index.append(Entry(elapsedUS: us, unixMS: ms, offset: cursor, length: length))
            cursor += UInt64(length)
        }
        guard let last = index.last else { throw Failure("记录中没有完整的热像帧。") }
        entries = index
        interrupted = end == nil
        durationUS = end ?? (last.elapsedUS + 1_000)
    }

    /// Return the last measured frame at or before this time. Never interpolate temperatures.
    func index(at timeUS: Int64) -> Int {
        var lo = 0, hi = entries.count
        while lo < hi {
            let mid = lo + (hi - lo) / 2
            if entries[mid].elapsedUS <= timeUS { lo = mid + 1 } else { hi = mid }
        }
        return max(0, lo - 1)
    }

    func read(_ index: Int) throws -> C200Temperature {
        guard entries.indices.contains(index) else { throw Failure("帧号超出记录范围。") }
        let entry = entries[index]
        try stream.seek(toOffset: entry.offset)
        guard let packed = try stream.read(upToCount: entry.length), packed.count == entry.length else {
            throw Failure("第 \(index + 1) 帧数据不完整。")
        }
        var payload = Data(count: C200Decoder.payloadBytes)
        var bytes = uLongf(payload.count)
        let result = payload.withUnsafeMutableBytes { dst in
            packed.withUnsafeBytes { src in
                uncompress(dst.bindMemory(to: UInt8.self).baseAddress, &bytes,
                           src.bindMemory(to: UInt8.self).baseAddress, uLong(src.count))
            }
        }
        guard result == Z_OK, bytes == C200Decoder.payloadBytes,
              let reading = C200Decoder.decode(payload) else {
            throw Failure("第 \(index + 1) 帧解压或温度校验失败。")
        }
        return reading
    }
}
