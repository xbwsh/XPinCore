import Foundation

private func status(_ text: String) {
    FileHandle.standardError.write(Data((text + "\n").utf8))
}

@main
private struct Probe {
    static let usage = """
    read.command [--seconds 正整数] [--csv] [--record 新目录]
    read.command --export 记录.xthermal 视频.mp4
    默认为连续测温，Ctrl+C 停止。使用 --record 时保存热像、读数表和 MP4。
    """


    static func run() throws {
        var args = CommandLine.arguments.dropFirst()
        if args.first == "--export" {
            guard args.count == 3, let destination = args.last, destination.lowercased().hasSuffix(".mp4") else {
                status(usage); exit(2)
            }
            let file = URL(fileURLWithPath: args[args.startIndex + 1])
            let info = file.lastPathComponent == "capture.xthermal"
                ? ThermalRecord.load(directory: file.deletingLastPathComponent())?.info : nil
            try ThermalMovie.export(from: file, to: URL(fileURLWithPath: destination),
                                    regions: info?.zones ?? [], firstFrameUS: info?.firstFrameUS ?? 0)
            status("已导出 \(destination)")
            return
        }
        var seconds: Int?
        var directory: URL?
        var csv = false
        while let flag = args.popFirst() {
            switch flag {
            case "--seconds":
                guard let text = args.popFirst(), let n = Int32(text), n > 0 else { status(usage); exit(2) }
                seconds = Int(n)
            case "--record":
                guard let path = args.popFirst(), !path.isEmpty, !path.hasPrefix("--"), directory == nil else {
                    status(usage); exit(2)
                }
                directory = URL(fileURLWithPath: path, isDirectory: true)
            case "--csv": csv = true
            case "--help": print(usage); return
            default: status(usage); exit(2)
            }
        }
        let stop = DispatchSemaphore(value: 0)
        let signals = [SIGINT, SIGTERM].map { code -> DispatchSourceSignal in
            signal(code, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: code, queue: .global())
            source.setEventHandler { stop.signal() }
            source.resume()
            return source
        }
        defer { signals.forEach { $0.cancel() } }
        let time = DateFormatter()
        time.locale = Locale(identifier: "en_US_POSIX")
        time.dateFormat = "HH:mm:ss.SSS"
        var recording: ThermalRecording?
        var hasHeader = false
        if let directory, FileManager.default.fileExists(atPath: directory.path) {
            throw Failure("目标目录已存在，请指定新目录。")
        }
        status("InfiRay C200 Pro · 等待温度数据，按 Ctrl+C 停止。")
        do {
            let result = try capture(stop: stop, seconds: seconds) { frame in
                if let directory {
                    if recording == nil { recording = try ThermalRecording(directory: directory) }
                    try recording?.append(frame)
                }
                if csv {
                    if !hasHeader { print(CameraFrame.header); hasHeader = true }
                    print(frame.csv)
                } else {
                    let row = frame.reading
                    print(time.string(from: frame.received), String(format:
                        "中心 %.1f ℃   全帧最高 %.1f ℃ (%d, %d)   最低 %.1f ℃   平均 %.1f ℃",
                        row.center, row.maximum, row.hotX, row.hotY, row.minimum, row.mean))
                }
                fflush(stdout)
            }
            status("收到 \(result.delivered) 帧，输出 \(result.count) 条有效温度记录。")
        } catch {
            try recording?.finish()
            throw error
        }
        if let recording {
            try recording.finish()
            status("已保存 \(recording.archive.path)")
            let movie = recording.directory.appendingPathComponent("thermal.mp4")
            try ThermalMovie.export(from: recording.archive, to: movie)
            status("已导出 \(movie.path)")
        }
    }

    static func main() {
        DispatchQueue.global().async {
            do { try run(); exit(0) }
            catch { status(error.localizedDescription); exit(1) }
        }
        dispatchMain()
    }
}
