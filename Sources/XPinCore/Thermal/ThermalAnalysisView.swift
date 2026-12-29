import SwiftUI

/// Follow the same cursor as FPS, power and battery plots. Select an explicit
/// test when several recordings are visible. Never borrow another run's frame.
struct ThermalAnalysisView: View {
    let items: [AnalysisItem]
    let time: Double?
    @AnalysisState private var selected: URL?
    @AnalysisState private var replayAt: Int64 = 0

    private var inputs: [ThermalTimeMap] {
        var seen = Set<URL>()
        return items.compactMap { item in
            guard let data = item.run.thermal, seen.insert(data.file.directory).inserted else { return nil }
            return data
        }
    }

    var body: some View {
        let options = inputs
        if let active = options.first(where: { $0.file.directory == selected }) ?? options.first {
            Divider()
            HStack(alignment: .top, spacing: 15) {
                ThermalSnapshot(map: active, time: time, replayAt: $replayAt)
                    .id(active.file.directory)
                VStack(alignment: .trailing, spacing: 12) {
                    if options.count > 1 {
                        Picker("对应测试", selection: Binding(get: { active.file.directory }, set: { selected = $0 })) {
                            ForEach(Array(options.enumerated()), id: \.element.file.directory) { i, item in
                                Text("\(i + 1) · \(item.name)").tag(item.file.directory)
                            }
                        }.labelsHidden().frame(maxWidth: 168)
                    }
                    ThermalHistoryButton(active.file, initialUS: replayAt)
                    .help("从当前显示的热像帧开始回放")
                }
            }
        }
    }
}

private struct ThermalSnapshot: View {
    let map: ThermalTimeMap
    let time: Double?
    @Binding var replayAt: Int64
    @AnalysisState private var archive: ThermalArchive?
    @AnalysisState private var value: C200Temperature?
    @AnalysisState private var index: Int?
    @AnalysisState private var selectedTime: Double?
    @AnalysisState private var scale: ThermalScale?
    @AnalysisState private var issue: String?

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            ZStack {
                if let value, let scale {
                    Image(decorative: scale.image(value), scale: 1).resizable().interpolation(.high)
                    ForEach(map.file.info.zones) { zone in
                        let box = zone.box
                        Rectangle().stroke(Color(hex: zone.color), lineWidth: 1.5)
                            .frame(width: CGFloat(box.width) / 2, height: CGFloat(box.height) / 2)
                            .position(x: CGFloat(box.x0 + box.x1 + 1) / 4,
                                      y: CGFloat(box.y0 + box.y1 + 1) / 4)
                    }
                } else {
                    Image(systemName: "viewfinder").font(.title2).foregroundStyle(.secondary)
                }
            }.frame(width: 96, height: 128).background(XPin.line).clipShape(RoundedRectangle(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("同步热像").font(.callout.weight(.semibold))
                    if let selectedTime {
                        Text(AnalysisFormat.clock(selectedTime, precision: 2)).monospacedDigit().foregroundStyle(XPin.brand)
                    }
                }
                if let value {
                    ScrollView {
                        VStack(spacing: 7) {
                            ForEach(map.file.info.zones) { zone in
                                HStack(spacing: 6) {
                                    ThermalBadge(zone: zone)
                                    Text(zone.name).lineLimit(1).help(zone.name)
                                    Spacer()
                                    let stats = zone.box.stats(in: value)
                                    Text("最高 \(degrees(stats.maxC)) ℃").monospacedDigit()
                                    Text("平均 \(degrees(stats.meanC)) ℃").monospacedDigit().foregroundStyle(XPin.muted)
                                }.font(.caption)
                            }
                        }
                    }.frame(height: 74)
                } else {
                    Text(issue ?? (archive == nil ? "正在读取热像" : "该时刻没有有效热像"))
                        .font(.caption).foregroundStyle(XPin.muted).frame(height: 74)
                }
                Text("移动曲线上的指针，同步查看各框读数。").font(.caption).foregroundStyle(XPin.muted)
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
        .onChange(of: time) { if let t = $0 { display(t) } }
        .task(id: map.file.directory) {
            do {
                let url = map.file.archive
                let source = try await Task.detached(priority: .userInitiated) { try ThermalArchive(url: url) }.value
                try Task.checkCancellation()
                archive = source
                let first = source.entries.lazy.compactMap { entry in
                    map.project(Double(entry.elapsedUS + map.file.info.firstFrameUS) / 1e6)?.time
                }.first
                display(time ?? first ?? 0)
            } catch is CancellationError {}
            catch { issue = "无法读取原始热像文件" }
        }
    }

    private func display(_ t: Double) {
        guard let archive else { return }
        guard let i = map.frame(at: t, archive: archive) else {
            value = nil
            index = nil
            selectedTime = nil
            replayAt = 0
            issue = nil
            return
        }
        guard index != i else { return }
        do {
            let frame = try archive.read(i)
            value = frame
            index = i
            replayAt = archive.entries[i].elapsedUS
            let elapsed = Double(replayAt + map.file.info.firstFrameUS) / 1e6
            selectedTime = map.project(elapsed)?.time
            if scale == nil || frame.minimum < scale!.low || frame.maximum > scale!.high {
                scale = ThermalScale(minimum: min(frame.minimum, scale.map { $0.low + 1 } ?? .infinity),
                                     maximum: max(frame.maximum, scale.map { $0.high - 1 } ?? -.infinity))
            }
        } catch {
            issue = error.localizedDescription
            selectedTime = nil
            value = nil
            index = nil
        }
    }
}
