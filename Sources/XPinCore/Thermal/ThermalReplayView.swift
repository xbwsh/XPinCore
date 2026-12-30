import AppKit
import SwiftUI
import UniformTypeIdentifiers

private typealias ReplayState<Value> = SwiftUI.State<Value>

private struct ZoneReadings: View {
    let zones: [ThermalZone]
    let frame: C200Temperature?
    let phoneLabels: [UUID: ThermalPhoneLabel]
    @Binding var selected: UUID?
    @Binding var spot: Selection?
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("框内温度").font(.headline)
                Spacer()
                Text("\(zones.count) 个框 · ℃").font(.caption).foregroundStyle(XPin.muted)
            }
            ScrollView {
                VStack(spacing: 8) {
                    ForEach(zones) { zone in
                        Button { selected = selected == zone.id ? nil : zone.id } label: {
                            VStack(alignment: .leading, spacing: 9) {
                                let reading = frame.map { zone.box.stats(in: $0) }
                                HStack {
                                    ThermalBadge(zone: zone)
                                    Text(zone.name).fontWeight(.medium).lineLimit(1).help(zone.name)
                                    Spacer()
                                    if let p = reading?.hottest {
                                        Text("热点  \(p.x), \(p.y)").font(.caption.monospacedDigit()).foregroundStyle(XPin.muted)
                                    }
                                }
                                if let phone = phoneLabels[zone.id] { ThermalPhoneLine(label: phone) }
                                if let reading { ThermalNumbers(stats: reading) }
                            }.padding(12).background(XPin.surface, in: RoundedRectangle(cornerRadius: 10))
                                .overlay(RoundedRectangle(cornerRadius: 10).stroke(zone.id == selected ? XPin.brand : XPin.line))
                        }.buttonStyle(.plain)
                    }
                }.padding(2)
            }
            if let frame {
                Divider()
                if let box = spot {
                    HStack {
                        Text(box.isPoint ? "临时测温点" : "临时选区").fontWeight(.medium)
                        Spacer()
                        Text("\(box.width) × \(box.height) px").font(.caption).monospacedDigit()
                        Button("清除") { spot = nil }.buttonStyle(.link)
                    }
                    ThermalNumbers(stats: box.stats(in: frame))
                } else {
                    HStack {
                        Text("中心 \(degrees(frame.center)) ℃")
                        Spacer()
                        Text("全帧最高 \(degrees(frame.maximum)) ℃")
                    }.font(.callout.monospacedDigit())
                    Text("单击测温，拖动可临时框选。原测温框保持不变。").font(.caption).foregroundStyle(XPin.muted)
                }
            }
        }
    }
}

struct ThermalLiveView: View {
    @ObservedObject var session: ThermalSession
    var page: ThermalPageContext?
    @Environment(\.dismiss) private var dismiss
    @ReplayState private var spot: Selection?
    @ReplayState private var selected: UUID?
    var body: some View {
        let update = session.latest
        let labels = page?.phoneLabels(for: session.boxes, selected: session.boxes) ?? [:]
        let title = page == nil ? (session.state == .paused ? "热像已暂停" : "热像采集") : "温枪采集"
        let detail = update.map { "C200 Pro  ·  \($0.count) 帧  ·  " + durationLabel($0.elapsed) } ?? "C200 Pro"
        ThermalBoard(title: title, subtitle: page == nil ? detail : "\(status)  ·  \(detail)", page: page, close: { dismiss() }) {
            ThermalPreviewSurface(value: update?.frame.reading, zones: session.boxes, phoneLabels: labels,
                                  highlight: selected, selection: $spot,
                                  placeholder: session.state == .paused ? "测试暂停期间不会录制" : session.problem ?? "等待热像仪")
        } controls: {
            VStack {
                ZoneReadings(zones: session.boxes, frame: update?.frame.reading, phoneLabels: labels, selected: $selected, spot: $spot)
                if session.state == .unavailable {
                    Button("重试热像连接", action: session.retry).buttonStyle(XPinButton(fill: XPin.brand))
                }
                if page != nil, session.recording {
                    Text("每秒记录各框最高温。请返回性能页点「停止采集」结束本次测试。")
                        .font(.callout).foregroundStyle(XPin.muted).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private var status: String {
        if session.problem != nil { return "温枪异常" }
        if session.state == .paused { return "已暂停" }
        return session.latest == nil ? "正在连接" : "同步采集中"
    }
}

@MainActor
private final class Playback: ObservableObject {
    @Published var value: C200Temperature?
    @Published var archive: ThermalArchive?
    @Published var range: ThermalScale?
    @Published var position: Int64 = 0
    @Published var index = 0
    @Published var playing = false
    @Published var issue: String?
    @Published var result: String?
    @Published var progress: Double?
    private var player: Task<Void, Never>?
    private var job: Task<Void, Never>?

    func load(_ file: ThermalRecord, at initialUS: Int64) async {
        do {
            let read = Task.detached(priority: .userInitiated) { try ThermalArchive(url: file.archive) }
            let data = try await read.value
            try Task.checkCancellation()
            archive = data
            seek(to: initialUS)
            // Scan on a separate handle so scrubbing can start immediately.
            let scan = Task.detached(priority: .utility) {
                try ThermalArchive(url: file.archive).scan { _, _ in try Task.checkCancellation() }
            }
            range = try await withTaskCancellationHandler(operation: { try await scan.value },
                                                          onCancel: { scan.cancel() })
            if data.interrupted { issue = "录制中断，已恢复 \(data.entries.count) 个完整帧。" }
        } catch is CancellationError {}
        catch { issue = error.localizedDescription }
    }

    private func seek(to us: Int64) {
        guard let archive else { return }
        position = max(0, min(us, archive.durationUS))
        let i = archive.index(at: position)
        guard i != index || value == nil else { return }
        index = i
        do { value = try archive.read(i) }
        catch { value = nil; issue = error.localizedDescription; stop() }
    }

    func jump(_ us: Int64) { stop(); seek(to: us) }
    func step(_ by: Int) {
        guard let archive else { return }
        let i = max(0, min(archive.entries.count - 1, index + by))
        jump(archive.entries[i].elapsedUS)
    }

    func toggle() {
        guard let archive else { return }
        if playing { stop(); return }
        if position >= archive.durationUS { seek(to: 0) }
        let offset = position, start = ContinuousClock.now
        playing = true
        player = Task { [weak self] in
            while let self, !Task.isCancelled {
                self.seek(to: offset + CameraFrame.microseconds(.now - start))
                if self.position >= archive.durationUS { self.stop(); return }
                try? await Task.sleep(for: .milliseconds(40))
            }
        }
    }

    func stop() {
        playing = false
        player?.cancel()
        player = nil
    }

    enum Export { case movie, measurements, original, folder, box(Selection) }

    func export(_ file: ThermalRecord, as format: Export) {
        guard job == nil else { return }
        stop()
        let panel = NSSavePanel()
        let name: String
        switch format {
        case .movie: name = "热像.mp4"
        case .measurements: name = "测温框.csv"
        case .original: name = "原始热像.xthermal"
        case .folder:
            name = "完整热像"
            panel.message = "将新建文件夹，保存完整热像、测温框布局和两张温度表。用 XPin Thermal 打开其中的 capture.xthermal 即可回放。"
        case .box: name = "临时选区.csv"
        }
        let date = DateFormatter()
        date.dateFormat = "yyyyMMdd-HHmmss"
        panel.nameFieldStringValue = "C200Pro-" + date.string(from: file.info.startedAt) + "-" + name
        if let type = UTType(filenameExtension: (name as NSString).pathExtension) { panel.allowedContentTypes = [type] }
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard !FileManager.default.fileExists(atPath: url.path) else { issue = "请选择新的文件名，已有文件保持不变。"; return }
        result = nil
        issue = nil
        progress = 0
        job = Task.detached(priority: .userInitiated) { [weak self] in
            var last = -1
            func report(_ fraction: Double) throws {
                try Task.checkCancellation()
                let percent = Int(fraction * 100)
                guard percent != last else { return }
                last = percent
                Task { @MainActor [weak self] in
                    if let self, self.progress != nil { self.progress = max(self.progress ?? 0, fraction) }
                }
            }
            do {
                switch format {
                case .movie: try ThermalMovie.export(from: file.archive, to: url, regions: file.info.zones,
                                                     firstFrameUS: file.info.firstFrameUS, progress: report)
                case .box(let box): try box.export(from: file.archive, to: url, progress: report)
                case .measurements: try FileManager.default.copyItem(at: file.measurements, to: url)
                case .original: try FileManager.default.copyItem(at: file.archive, to: url)
                case .folder: try file.export(to: url, progress: report)
                }
                await self?.done(url.lastPathComponent, nil)
            } catch is CancellationError { await self?.done(nil, nil) }
            catch { await self?.done(nil, error.localizedDescription) }
        }
    }

    private func done(_ name: String?, _ error: String?) {
        issue = error
        result = name.map { "已导出 " + $0 }
        progress = nil
        job = nil
    }
    func cancel() { job?.cancel() }
}

/// Inline hosts also need to guard navigation while the user is exporting.
public struct ThermalReplayExporting: PreferenceKey {
    public static let defaultValue = false
    public static func reduce(value: inout Bool, nextValue: () -> Bool) {
        value = value || nextValue()
    }
}

struct ThermalReplayView: View {
    let file: ThermalRecord
    let initialUS: Int64
    var page: ThermalPageContext?
    @Environment(\.dismiss) private var dismiss
    @StateObject private var model = Playback()
    @ReplayState private var spot: Selection?
    @ReplayState private var selected: UUID?

    private var missing: Bool {
        guard let archive = model.archive else { return false }
        return model.position - archive.entries[model.index].elapsedUS > 1_000_000
    }

    private var caption: String {
        let date = file.info.startedAt.formatted(date: .abbreviated, time: .standard)
        let time = durationLabel(file.info.firstFrameUS + model.position)
        return "\(date)  ·  测试用时 \(time)  ·  原始记录"
    }

    var body: some View {
        let labels = page?.phoneLabels(for: file.info.zones, selected: file.info.zones) ?? [:]
        ThermalBoard(title: page == nil ? "热像回放" : "温枪回放", subtitle: caption, page: page, busy: model.progress != nil, close: {
            if model.progress == nil { dismiss() }
        }) {
            ThermalPreviewSurface(value: missing ? nil : model.value, zones: file.info.zones, phoneLabels: labels, highlight: selected,
                                  lockedScale: model.range, selection: $spot, placeholder: missing ? "该时段没有新的热像帧" : model.issue ?? "读取记录…")
        } controls: {
            VStack(alignment: .leading, spacing: 14) {
                ZoneReadings(zones: file.info.zones, frame: missing ? nil : model.value, phoneLabels: labels,
                             selected: $selected, spot: $spot)
                Divider()
                if let archive = model.archive {
                    transport(archive)
                    exports
                }
                if let text = model.issue ?? model.result {
                    Text(text).font(.caption).lineLimit(2).help(text).foregroundStyle(model.issue == nil ? XPin.muted : XPin.warning)
                }
            }
        }
        .task(id: file.directory) { await model.load(file, at: initialUS) }
        .preference(key: ThermalReplayExporting.self, value: page != nil && model.progress != nil)
        .interactiveDismissDisabled(model.progress != nil)
        .onDisappear { model.stop(); model.cancel() }
    }

    private func transport(_ archive: ThermalArchive) -> some View {
        VStack(spacing: 7) {
            Slider(value: Binding(get: { Double(model.position) }, set: { model.jump(Int64($0)) }),
                   in: 0...Double(archive.durationUS)).accessibilityLabel("热像回放时间")
            HStack(spacing: 14) {
                Button { model.step(-1) } label: { Image(systemName: "backward.frame.fill") }
                    .keyboardShortcut(.leftArrow, modifiers: []).help("上一帧")
                Button(action: model.toggle) { Image(systemName: model.playing ? "pause.fill" : "play.fill") }
                    .keyboardShortcut(.space, modifiers: []).help("播放或暂停")
                Button { model.step(1) } label: { Image(systemName: "forward.frame.fill") }
                    .keyboardShortcut(.rightArrow, modifiers: []).help("下一帧")
                Spacer()
                Text("第 \(model.index + 1) / \(archive.entries.count) 帧").font(.caption).monospacedDigit()
            }.buttonStyle(.plain)
        }
    }

    @ViewBuilder private var exports: some View {
        if let fraction = model.progress {
            HStack {
                ProgressView(value: fraction)
                Text("\(Int(fraction * 100))%").monospacedDigit()
                Button("取消", action: model.cancel).buttonStyle(.link)
            }
        } else {
            HStack {
                Menu("导出数据") {
                    Button("全部测温框 CSV") { model.export(file, as: .measurements) }
                    if let spot { Button("临时选区 CSV") { model.export(file, as: .box(spot)) } }
                    Divider()
                    Button("完整热像文件夹（含布局）") { model.export(file, as: .folder) }
                    Button("原始热像矩阵 .xthermal") { model.export(file, as: .original) }
                }.fixedSize()
                Spacer()
                Button { model.export(file, as: .movie) } label: {
                    Label("导出 MP4", systemImage: "square.and.arrow.up")
                }.buttonStyle(XPinButton(fill: XPin.brand))
            }
        }
    }
}
