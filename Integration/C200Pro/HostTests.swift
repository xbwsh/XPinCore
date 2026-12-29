import Foundation
import AVFoundation

// The host test replaces Reader.swift at compile time. No USB or camera access.
func capture(stop: DispatchSemaphore, onFrame: @escaping (CameraFrame) throws -> Void) throws {
    var raw = [UInt16](repeating: 3000, count: 192 * 256)
    for i in 0..<200 {
        if stop.wait(timeout: .now() + 0.06) == .success { return }
        raw[128 * 192 + 96] = UInt16(3060 + i)
        raw[120 * 192 + 121] = UInt16(3300 + i)
        let data = raw.withUnsafeBytes { Data($0) }
        let frame = CameraFrame(time: .now, received: Date(), reading: C200Decoder.decode(data)!)
        try onFrame(frame)
    }
    throw Failure("模拟采集未能按时结束。")
}

@main
struct HostTests {
    @MainActor
    static func wait(for model: HostModel, _ condition: () -> Bool) async throws {
        let until = ContinuousClock.now + .seconds(25)
        while !condition() {
            if let error = model.error { throw Failure(error) }
            if .now >= until { throw Failure("等待测试状态超时。当前状态为 \(model.mode.rawValue)") }
            try await Task.sleep(for: .milliseconds(15))
        }
        if let error = model.error { throw Failure(error) }
    }

    @MainActor
    static func main() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let layout = ThermalLayout(url: folder.appendingPathExtension("json"))
        let host = HostModel(layout: layout)
        host.connect()
        try await wait(for: host) { host.mode == .preview && host.number >= 2 }
        precondition(host.image != nil && host.directory == nil && host.archive == nil)
        let box = Selection(from: ThermalPoint(x: 123, y: 123), to: ThermalPoint(x: 110, y: 110))
        host.selection = box
        let zones = [ThermalZone(number: 1, name: "热点", box: box),
                     ThermalZone(number: 2, name: "中心", box: Selection(from: .init(x: 94, y: 126), to: .init(x: 98, y: 130)))]
        try host.chooseZones(zones)
        host.record(in: folder)
        try await wait(for: host) { host.mode == .recording && host.number >= 9 }
        host.stop()
        try await wait(for: host) { host.mode == .replay && !host.series.isEmpty && host.exporting == nil }
        guard let archive = host.archive else { throw Failure("缺少测试记录") }
        let count = archive.entries.count
        precondition(count >= 9 && !archive.interrupted && host.selection == box)
        guard let record = ThermalRecord.load(directory: folder) else { throw Failure("缺少录制的测温框布局") }
        let rows = try String(contentsOf: record.measurements, encoding: .utf8).split(separator: "\n")
        precondition(host.zones == zones && rows.count == count + 1 && rows[1].hasSuffix(",96,128"))
        precondition(host.series.count == count && host.number == 1 && host.playhead == 0)
        host.step(1)
        precondition(host.number == 2 && host.playhead == archive.entries[1].elapsedUS)
        host.seek(archive.durationUS + 1)
        precondition(host.number == count && host.playhead == archive.durationUS)
        host.togglePlay()
        try await wait(for: host) { host.playing && host.number >= 2 }
        host.pause()
        precondition(!host.playing)
        host.step(-1)
        let i = host.number - 1
        let value = try archive.read(i)
        precondition(host.reading?.pixels == value.pixels && host.series[i].max == value.maximum)
        let mp4 = folder.appendingPathComponent("thermal.mp4")
        try await verifyMovie(mp4, archive: archive)
        let csv = folder.appendingPathComponent("roi.csv")
        host.export(to: csv, region: box)
        try await wait(for: host) { host.exporting == nil }
        let table = try String(contentsOf: csv, encoding: .utf8).split(separator: "\n")
        precondition(table.count == count + 1 && table.last!.hasSuffix(",121,120"))
        print("PASS 模拟预览、开始和停止录制、自动导出、逐帧定位、播放暂停及选区 CSV")
        if let path = CommandLine.arguments.dropFirst().first {
            let url = URL(fileURLWithPath: path)
            host.open(url)
            try await wait(for: host) { host.mode == .replay && !host.series.isEmpty }
            guard let file = host.archive else { throw Failure("实录未载入") }
            let reference = try ThermalArchive(url: url)
            for i in file.entries.indices.reversed() {
                host.seek(file.entries[i].elapsedUS)
                let correct = try reference.read(i)
                precondition(host.number == i + 1 && host.reading?.pixels == correct.pixels)
                precondition(host.series[i].max == correct.maximum && host.series[i].center == correct.center)
            }
            try await verifyMovie(url.deletingLastPathComponent().appendingPathComponent("thermal.mp4"), archive: file)
            print("PASS 读取 \(file.entries.count) 帧实录，反向逐帧定位与全部温度一致")
        }
    }

    static func verifyMovie(_ url: URL, archive: ThermalArchive) async throws {
        let asset = AVURLAsset(url: url)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        let duration = try await asset.load(.duration)
        precondition(tracks.count == 1 && abs(duration.seconds * 1_000_000 - Double(archive.durationUS)) < 1)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: tracks[0], outputSettings: nil)
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? Failure("无法打开 MP4") }
        var count = 0
        // Passthrough emits zero-sample edit markers as well as coded frames.
        while let buffer = output.copyNextSampleBuffer() {
            for i in 0..<buffer.numSamples {
                var timing = CMSampleTimingInfo()
                let status = CMSampleBufferGetSampleTimingInfo(buffer, at: i, timingInfoOut: &timing)
                precondition(status == noErr && count < archive.entries.count)
                let time = CMTimeConvertScale(timing.presentationTimeStamp, timescale: 1_000_000, method: .default)
                precondition(time.value == archive.entries[count].elapsedUS)
                count += 1
            }
        }
        precondition(reader.status == .completed && count == archive.entries.count)
        print("PASS MP4 帧数、时长与全部 \(count) 帧时间戳")
    }
}
