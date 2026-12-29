import SwiftUI
import UniformTypeIdentifiers

/// The camera callback owns all writes. UI requests cross this boundary under
/// a lock, so a slow chart or a modal panel never holds the USB capture queue.
private final class CameraRun: @unchecked Sendable {
    private let lock = NSLock()
    private let stop = DispatchSemaphore(value: 0)
    private var target: (URL, [ThermalZone])?
    private var end: ContinuousClock.Instant?
    private var latest: Update?

    struct Update {
        let frame: CameraFrame
        let elapsedUS: Int64
        let number: Int
        let recorded: Bool
    }

    func record(in folder: URL, zones: [ThermalZone]) { lock.withLock { target = (folder, zones) } }

    func cancel() {
        lock.withLock { if end == nil { end = .now } }
        stop.signal()
    }

    /// Keep at most one pending preview. Recording never depends on the preview.
    func takeLatest() -> Update? {
        lock.withLock {
            defer { latest = nil }
            return latest
        }
    }

    func run(notify: @escaping () -> Void) -> (file: URL?, issue: String?) {
        var recording: ThermalRecording?
        var track: ThermalTrack?
        var started: ContinuousClock.Instant?
        var origin: ContinuousClock.Instant?
        var count = 0
        var issue: String?
        do {
            try capture(stop: stop) { [self] frame in
                let (request, ended) = lock.withLock { (target, end != nil) }
                guard !ended else { return }
                if let (folder, zones) = request, started == nil {
                    started = frame.time
                    if zones.isEmpty { recording = try ThermalRecording(directory: folder) }
                    else { track = ThermalTrack(directory: folder, start: frame.received, zones: zones) }
                }
                if origin == nil { origin = frame.time }
                count += 1
                if let track {
                    let stats = track.zones.map { $0.box.stats(in: frame.reading) }
                    guard try track.append(frame, stats: stats) else { return }
                } else { try recording?.append(frame) }
                let update = Update(frame: frame,
                                    elapsedUS: track?.lastUS ?? recording?.elapsedUS ?? CameraFrame.microseconds(frame.time - origin!),
                                    number: track?.count ?? recording?.count ?? count, recorded: started != nil)
                let needsDisplay = lock.withLock {
                    defer { latest = update }
                    return latest == nil
                }
                if needsDisplay { notify() }
            }
        } catch { issue = error.localizedDescription }
        do {
            let until = lock.withLock { end ?? .now }
            if let started, let track { try track.finish(elapsed: Double(CameraFrame.microseconds(until - started)) / 1e6) }
            try recording?.finish(at: until)
        }
        catch { issue = "保存时出错，可尝试打开已经写入的部分。\(error.localizedDescription)" }
        if let track, track.count > 0 { return (track.record?.archive, issue) }
        return ((recording?.count ?? 0) > 0 ? recording?.archive : nil, issue)
    }
}

@MainActor
final class HostModel: ObservableObject {
    enum Mode: String {
        case idle = "未连接", connecting = "正在连接", preview = "实时预览"
        case recording = "录制中", stopping = "正在停止", loading = "正在读取", replay = "回放"
    }

    @Published private(set) var mode = Mode.idle
    @Published private(set) var reading: C200Temperature?
    @Published private(set) var image: CGImage?
    @Published private(set) var scale: ThermalScale?
    @Published private(set) var received: Date?
    @Published private(set) var series = [TracePoint]()
    @Published private(set) var number = 0
    @Published private(set) var playhead: Int64 = 0
    @Published private(set) var playing = false
    @Published private(set) var archive: ThermalArchive?
    @Published private(set) var directory: URL?
    @Published private(set) var exporting: Double?
    @Published private(set) var progressName = ""
    @Published private(set) var message = ""
    @Published var selection: Selection?
    @Published private(set) var zones: [ThermalZone] = []
    private var offsetUS: Int64 = 0
    let layout: ThermalLayout

    init(layout: ThermalLayout = .shared) { self.layout = layout }

    func chooseZones(_ boxes: [ThermalZone]) throws {
        guard mode == .preview, ThermalZone.valid(boxes) else { throw Failure("请先连接预览，再设置测温框。") }
        zones = boxes
    }
    @Published var error: String?
    private var camera: CameraRun?
    private var loadTask: Task<Void, Never>?
    private var exportTask: Task<Void, Never>?
    private var playTask: Task<Void, Never>?
    private var quitting = false
    private var loadedID = UUID()
    var canSwitch: Bool { camera == nil && exportTask == nil && mode != .loading }
    var total: Int64 { archive?.durationUS ?? playhead }
    var canStop: Bool { camera != nil && mode != .stopping }

    func connect() {
        guard canSwitch else { return }
        reset()
        do { zones = try layout.load() }
        catch { self.error = error.localizedDescription }
        mode = .connecting
        message = "等待 C200 Pro 的首帧温度数据"
        let run = CameraRun()
        camera = run
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = run.run { [weak self] in
                DispatchQueue.main.async { [weak self] in self?.update(run) }
            }
            DispatchQueue.main.async { [weak self] in self?.finishCamera(result.file, issue: result.issue) }
        }
    }

    private func update(_ run: CameraRun) {
        guard camera === run, let update = run.takeLatest(), mode != .stopping else { return }
        if mode == .recording && !update.recorded { return }
        if mode == .connecting {
            mode = .preview
            message = "预览不会保存文件"
        }
        let frame = update.frame
        if scale == nil || frame.reading.minimum < scale!.low || frame.reading.maximum > scale!.high {
            scale = ThermalScale(minimum: min(scale.map { $0.low + 1 } ?? .infinity, frame.reading.minimum),
                                 maximum: max(scale.map { $0.high - 1 } ?? -.infinity, frame.reading.maximum))
        }
        show(frame.reading, date: frame.received, number: update.number)
        playhead = update.elapsedUS
        series.append(TracePoint(playhead, frame.reading))
        if let first = series.first, first.timeUS < playhead - 60_000_000 {
            series.removeAll { $0.timeUS < playhead - 60_000_000 }
        }
    }

    func chooseRecordingFolder() {
        guard mode == .preview else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "在此录制"
        panel.message = "将新建独立文件夹，保存热像记录、温度 CSV 和 MP4。"
        panel.directoryURL = FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask).first
        if panel.runModal() == .OK, let parent = panel.url, mode == .preview {
            let format = DateFormatter()
            format.locale = Locale(identifier: "en_US_POSIX")
            format.dateFormat = "yyyyMMdd-HHmmss"
            record(in: parent.appendingPathComponent("C200Pro-" + format.string(from: Date()), isDirectory: true))
        }
    }

    func record(in folder: URL) {
        guard mode == .preview, let camera else { return }
        guard !FileManager.default.fileExists(atPath: folder.path) else {
            error = "录制文件夹已存在，请重新选择保存位置。"; return
        }
        directory = folder
        camera.record(in: folder, zones: zones)
        series = []
        number = 0
        playhead = 0
        mode = .recording
        message = "正在保存到 " + folder.lastPathComponent
    }

    func stop() {
        guard let camera, mode != .stopping else { return }
        camera.cancel()
        mode = .stopping
    }

    private func finishCamera(_ url: URL?, issue: String?) {
        camera = nil
        if quitting { finishQuit(); return }
        if let url {
            open(url, recorded: true)
        } else {
            reset()
            mode = .idle
        }
        if let issue { error = issue }
    }

    private func reset(keepSelection: Bool = false) {
        pause()
        loadedID = UUID()
        loadTask?.cancel()
        loadTask = nil
        series = []
        archive = nil
        reading = nil
        image = nil
        directory = nil
        scale = nil
        playhead = 0
        number = 0
        received = nil
        message = ""
        zones = []
        offsetUS = 0
        if !keepSelection { selection = nil }
    }

    private func show(_ value: C200Temperature, date: Date, number: Int) {
        if scale == nil { scale = ThermalScale(minimum: value.minimum, maximum: value.maximum) }
        reading = value
        image = scale?.image(value)
        received = date
        self.number = number
    }

    func chooseFile() {
        guard canSwitch else { return }
        pause()
        let panel = NSOpenPanel()
        panel.title = "打开热像记录"
        panel.allowedContentTypes = [UTType(filenameExtension: "xthermal") ?? .data]
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url { open(url) }
    }

    func open(_ url: URL, recorded: Bool = false) {
        guard canSwitch else { error = "请先结束当前采集或导出任务。"; return }
        reset(keepSelection: recorded)
        mode = .loading
        message = "读取热像记录"
        let id = loadedID
        loadTask = Task.detached(priority: .userInitiated) { [weak self] in
            do {
                let file = try ThermalArchive(url: url)
                let first = try file.read(0)
                try Task.checkCancellation()
                await self?.present(file, first: first, id: id)
                // Indexing and scrubbing use separate handles.
                let scan = try ThermalArchive(url: url)
                var points = [TracePoint]()
                let range = try scan.scan { i, value in
                    try Task.checkCancellation()
                    points.append(TracePoint(scan.entries[i].elapsedUS, value))
                }
                await self?.loaded(points, scale: range, id: id, recorded: recorded)
            } catch is CancellationError { return }
            catch { await self?.failed(error.localizedDescription, id: id) }
        }
    }

    private func present(_ file: ThermalArchive, first: C200Temperature, id: UUID) {
        guard loadedID == id, !quitting else { return }
        archive = file
        directory = file.url.deletingLastPathComponent()
        if file.url.lastPathComponent == "capture.xthermal", let directory,
           let record = ThermalRecord.load(directory: directory) {
            zones = record.info.zones
            offsetUS = record.info.firstFrameUS
        }
        show(first, date: Date(timeIntervalSince1970: Double(file.entries[0].unixMS) / 1000), number: 1)
        mode = .replay
        message = "正在读取温度曲线"
    }

    private func loaded(_ points: [TracePoint], scale: ThermalScale, id: UUID, recorded: Bool) {
        guard loadedID == id, !quitting, let archive else { return }
        self.scale = scale
        if let reading { image = scale.image(reading) }
        series = points
        loadTask = nil
        message = archive.interrupted ? "记录中断，已恢复 \(points.count) 个完整帧" : archive.url.deletingLastPathComponent().lastPathComponent
        if recorded { export(to: archive.url.deletingLastPathComponent().appendingPathComponent("thermal.mp4")) }
    }

    private func failed(_ issue: String, id: UUID) {
        guard loadedID == id else { return }
        if archive == nil { reset(); mode = .idle }
        else { message = "记录有损坏，仅播放可读取的帧" }
        error = issue
    }

    func seek(_ timestamp: Int64) {
        guard let archive else { return }
        let us = min(archive.durationUS, max(0, timestamp))
        let index = archive.index(at: us)
        if number != index + 1 {
            do {
                let value = try archive.read(index)
                let date = Date(timeIntervalSince1970: Double(archive.entries[index].unixMS) / 1000)
                show(value, date: date, number: index + 1)
            } catch {
                pause()
                self.error = error.localizedDescription
                return
            }
        }
        playhead = us
    }

    func step(_ by: Int) {
        guard let archive else { return }
        pause()
        let i = max(0, min(archive.entries.count - 1, number - 1 + by))
        seek(archive.entries[i].elapsedUS)
    }

    func togglePlay() {
        guard let archive else { return }
        if playing { pause(); return }
        if playhead >= archive.durationUS { seek(0) }
        playing = true
        let start = ContinuousClock.now, offset = playhead
        playTask = Task { [weak self] in
            while !Task.isCancelled, let self, self.playing {
                let us = offset + CameraFrame.microseconds(.now - start)
                self.seek(us)
                if us >= archive.durationUS { self.pause(); return }
                try? await Task.sleep(for: .milliseconds(25))
            }
        }
    }

    func pause() {
        playing = false
        playTask?.cancel()
        playTask = nil
    }

    func chooseExport(region: Selection? = nil) {
        guard let archive, exportTask == nil else { return }
        pause()
        let panel = NSSavePanel()
        panel.directoryURL = archive.url.deletingLastPathComponent()
        panel.allowedContentTypes = [region == nil ? .mpeg4Movie : .commaSeparatedText]
        panel.nameFieldStringValue = region == nil ? "C200Pro.mp4" : "C200Pro-选区.csv"
        panel.prompt = "导出"
        if panel.runModal() == .OK, let url = panel.url { export(to: url, region: region) }
    }

    func export(to destination: URL, region: Selection? = nil) {
        guard let file = archive?.url, exportTask == nil else { return }
        guard !FileManager.default.fileExists(atPath: destination.path) else {
            error = "为保留已有文件，请选择新的文件名。"; return
        }
        progressName = region == nil ? "导出 MP4" : "导出选区"
        exporting = 0
        let boxes = zones, offset = offsetUS
        exportTask = Task.detached(priority: .userInitiated) { [weak self] in
            do {
                var last = -1
                func progress(_ value: Double) throws {
                    try Task.checkCancellation()
                    let percent = Int(value * 100)
                    if percent != last {
                        last = percent
                        Task { @MainActor [weak self] in self?.updateProgress(value) }
                    }
                }
                if let region { try region.export(from: file, to: destination, progress: progress) }
                else { try ThermalMovie.export(from: file, to: destination, regions: boxes,
                                               firstFrameUS: offset, progress: progress) }
                await self?.exported(destination, issue: nil)
            } catch is CancellationError {
                await self?.exported(nil, issue: nil)
            } catch { await self?.exported(nil, issue: error.localizedDescription) }
        }
    }

    private func updateProgress(_ value: Double) {
        if exportTask != nil { exporting = max(exporting ?? 0, value) }
    }

    func cancelExport() { exportTask?.cancel() }

    private func exported(_ destination: URL?, issue: String?) {
        exporting = nil
        exportTask = nil
        if quitting { finishQuit(); return }
        if let issue { error = issue }
        if let destination {
            directory = destination.deletingLastPathComponent()
            message = "已导出 " + destination.lastPathComponent
        } else {
            message = "保留原始热像记录"
        }
    }

    func requestQuit() -> NSApplication.TerminateReply {
        quitting = true
        pause()
        loadTask?.cancel()
        guard camera != nil || exportTask != nil else { return .terminateNow }
        stop()
        cancelExport()
        return .terminateLater
    }

    private func finishQuit() {
        if camera == nil && exportTask == nil { NSApp.reply(toApplicationShouldTerminate: true) }
    }
}
