import SwiftUI

private typealias HostState<Value> = SwiftUI.State<Value>

struct HostView: View {
    @HostState private var configuring = false
    @ObservedObject var model: HostModel
    private static let time: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "HH:mm:ss.SSS"
        return f
    }()

    private var modeColor: Color {
        switch model.mode {
        case .preview: return .mint
        case .recording: return .red
        case .replay: return .thermalCenter
        default: return .thermalHint
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if let value = model.reading, let image = model.image, let scale = model.scale {
                GeometryReader { proxy in
                    HStack(spacing: 26) {
                        ThermalField(image: image, value: value, scale: scale, selection: $model.selection, regions: model.zones)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                        VStack(spacing: 16) {
                            if model.zones.isEmpty { readings(value) }
                            else { zones(value) }
                            Divider()
                            probe(value).frame(height: 102, alignment: .top)
                            Divider()
                            TemperatureTrace(series: model.series, position: model.playhead, until: model.total,
                                             replay: model.archive != nil) { model.pause(); model.seek($0) }
                        }
                        .frame(width: max(336, min(520, proxy.size.width * 0.445)))
                    }
                }
                .padding(.horizontal, 24).padding(.vertical, 22)
            } else { empty }
            Divider()
            footer
        }
        .foregroundStyle(Color(hex: 0xf4f7ff))
        .background(Color(hex: 0x10151e))
        .preferredColorScheme(.dark)
        .frame(minWidth: 840, minHeight: 702)
        .sheet(isPresented: $configuring) {
            ThermalRegionEditor(layout: model.layout, layoutOnly: false, selected: model.zones,
                                frame: model.reading, disableTitle: "仅录全画面", apply: model.chooseZones)
        }
        .onChange(of: model.mode) { if $0 != .preview { configuring = false } }
        .alert("XPin Thermal", isPresented: Binding(get: { model.error != nil },
                                                    set: { if !$0 { model.error = nil } })) {
            Button("知道了", role: .cancel) { model.error = nil }
        } message: { Text(model.error ?? "") }
    }

    private var header: some View {
        HStack(spacing: 14) {
            Image(nsImage: NSApp.applicationIconImage).resizable()
                .frame(width: 36, height: 36).accessibilityHidden(true)
            Text("XPin Thermal").font(.system(size: 20, weight: .semibold, design: .rounded))
            Divider().frame(height: 19)
            HStack(spacing: 7) {
                Circle().fill(modeColor).frame(width: 7, height: 7)
                Text(model.mode.rawValue).font(.system(size: 13, weight: .medium)).foregroundStyle(modeColor)
            }
            Spacer()
            if model.canStop || model.mode == .stopping {
                if model.mode == .preview {
                    Button { configuring = true } label: {
                        Label("测温框", systemImage: "viewfinder")
                    }.help("在热像上划分区域，保存供充电和性能测试共用的布局")
                    Button("断开预览") { model.stop() }
                    Button { model.chooseRecordingFolder() } label: {
                        Label("开始录制", systemImage: "record.circle")
                    }.buttonStyle(.borderedProminent).tint(.red)
                } else {
                    Button { model.stop() } label: {
                        Label(model.mode == .recording ? "停止录制" : "停止", systemImage: "stop.fill")
                    }.disabled(!model.canStop)
                }
            } else if model.mode != .idle {
                Button { model.chooseFile() } label: { Label("打开记录", systemImage: "folder") }
                    .keyboardShortcut("o").disabled(!model.canSwitch)
                Button { model.connect() } label: { Label("连接预览", systemImage: "video") }
                    .disabled(!model.canSwitch)
                Button { model.chooseExport() } label: { Label("导出 MP4", systemImage: "square.and.arrow.up") }
                    .buttonStyle(.borderedProminent).tint(Color(hex: 0x3166d1))
                    .disabled(model.archive == nil || model.exporting != nil)
            } else {
                Text("InfiRay C200 Pro").font(.system(size: 14, weight: .medium)).foregroundStyle(Color.thermalHint)
            }
        }
        .controlSize(.large).padding(.horizontal, 24).frame(height: 68)
    }

    private var empty: some View {
        VStack(spacing: 14) {
            if model.mode == .idle {
                Image(systemName: "viewfinder.circle").font(.system(size: 52, weight: .light)).foregroundStyle(Color.thermalPeak)
                Text("热像采集与回放").font(.system(size: 24, weight: .semibold))
                Text("将 C200 Pro 设为「USB 相机」，用数据线连接 Mac。")
                    .foregroundStyle(Color.thermalHint).font(.system(size: 14))
                HStack(spacing: 12) {
                    Button { model.chooseFile() } label: {
                        Label("打开记录", systemImage: "folder").frame(width: 104, height: 24)
                    }.keyboardShortcut("o")
                    Button { model.connect() } label: {
                        Label("连接预览", systemImage: "video").frame(width: 104, height: 24)
                    }.buttonStyle(.borderedProminent).tint(Color(hex: 0x3166d1))
                }.controlSize(.large).padding(.top, 10)
            } else {
                ProgressView().controlSize(.regular)
                Text(model.message).foregroundStyle(Color.thermalHint)
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func metric(_ name: String, _ value: Double, _ icon: String, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Label(name, systemImage: icon).font(.system(size: 13, weight: .medium)).foregroundStyle(color)
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text(degrees(value)).font(.system(size: 40, weight: .semibold, design: .rounded).monospacedDigit())
                Text("°C").font(.system(size: 17, weight: .medium)).foregroundStyle(color)
            }.minimumScaleFactor(0.68).lineLimit(1)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func zones(_ value: C200Temperature) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("测温框 · ℃").fontWeight(.semibold)
                Spacer()
                if let date = model.received { Text(Self.time.string(from: date)).monospacedDigit() }
            }.foregroundStyle(Color.thermalHint)
            ScrollView {
                VStack(spacing: 10) {
                    ForEach(model.zones) { zone in
                        HStack(spacing: 7) {
                            ThermalBadge(zone: zone)
                            Text(zone.name).frame(width: 72, alignment: .leading).lineLimit(1).help(zone.name)
                            ThermalNumbers(stats: zone.box.stats(in: value))
                        }.padding(.vertical, 5)
                    }
                }
            }
        }.frame(height: 150)
    }

    private func readings(_ value: C200Temperature) -> some View {
        VStack(spacing: 19) {
            HStack {
                Text("InfiRay C200 Pro").font(.system(size: 16, weight: .semibold))
                Spacer()
                Text("192 × 256").font(.system(size: 12, design: .monospaced)).foregroundStyle(Color.thermalHint)
            }
            HStack(spacing: 18) {
                metric("全帧最高", value.maximum, "circle", .thermalPeak)
                metric("中心点", value.center, "plus", .thermalCenter)
            }
            HStack(spacing: 18) {
                ForEach([("最低", value.minimum), ("平均", value.mean)], id: \.0) { title, temp in
                    HStack(spacing: 10) {
                        Text(title).foregroundStyle(Color.thermalHint)
                        Text(degrees(temp) + " °C").fontWeight(.medium)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
            }.font(.system(size: 14).monospacedDigit())
            HStack {
                Text("热点  X \(value.hotX)   Y \(value.hotY)")
                Spacer()
                if let date = model.received { Text(Self.time.string(from: date)) }
            }.font(.system(size: 12, design: .monospaced)).foregroundStyle(Color.thermalHint)
        }
    }

    private func probe(_ frame: C200Temperature) -> some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack {
                Label(model.selection == nil ? "局部测温" : (model.selection!.isPoint ? "测温点" : "测温区域"),
                      systemImage: "scope").font(.system(size: 14, weight: .semibold))
                Spacer()
                if let selection = model.selection {
                    if model.archive != nil {
                        Button("导出 CSV") { model.chooseExport(region: selection) }
                            .disabled(model.exporting != nil)
                    }
                    Button("清除") { model.selection = nil }
                }
            }.frame(height: 24)
            if let box = model.selection {
                let sample = box.stats(in: frame)
                HStack {
                    Text(box.isPoint ? "X \(box.x0)    Y \(box.y0)" :
                            "X \(box.x0)–\(box.x1)    Y \(box.y0)–\(box.y1)")
                    Spacer()
                    if !box.isPoint { Text("\(box.width) × \(box.height) px") }
                }.font(.system(size: 12, design: .monospaced)).foregroundStyle(Color.thermalHint)
                if box.isPoint {
                    Text(degrees(sample.meanC) + " °C").font(.system(size: 22, weight: .semibold).monospacedDigit())
                } else {
                    HStack(spacing: 6) {
                        ForEach([("最高", sample.maxC), ("平均", sample.meanC), ("最低", sample.minC)], id: \.0) { name, n in
                            HStack(spacing: 4) {
                                Text(name).font(.system(size: 12)).foregroundStyle(Color.thermalHint)
                                Text(degrees(n) + "°").font(.system(size: 16, weight: .medium).monospacedDigit())
                            }.lineLimit(1).minimumScaleFactor(0.8).frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
            } else {
                Text("移动鼠标查看温度，单击固定测温点。\n拖动框选机身，查看区域最高、平均和最低温度。")
                    .font(.system(size: 13)).lineSpacing(6).foregroundStyle(Color.thermalHint)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var footer: some View {
        VStack(spacing: 11) {
            if let archive = model.archive {
                HStack(spacing: 12) {
                    Button { model.step(-1) } label: { Image(systemName: "backward.frame.fill") }
                        .keyboardShortcut(.leftArrow, modifiers: []).help("上一帧")
                    Button { model.togglePlay() } label: {
                        Image(systemName: model.playing ? "pause.fill" : "play.fill").frame(width: 23)
                    }.keyboardShortcut(.space, modifiers: []).help("播放或暂停")
                    Button { model.step(1) } label: { Image(systemName: "forward.frame.fill") }
                        .keyboardShortcut(.rightArrow, modifiers: []).help("下一帧")
                    Text(durationLabel(model.playhead))
                    Slider(value: Binding(get: { Double(model.playhead) },
                                          set: { model.pause(); model.seek(Int64($0)) }),
                           in: 0...Double(archive.durationUS))
                        .tint(Color.thermalPeak).accessibilityLabel("回放时间")
                    Text(durationLabel(archive.durationUS)).foregroundStyle(Color.thermalHint)
                }.font(.system(size: 14, weight: .medium, design: .monospaced))
                    .buttonStyle(.plain).padding(.horizontal, 1)
            }
            HStack(spacing: 12) {
                if let value = model.exporting {
                    Text("\(model.progressName)  \(Int(value * 100))%")
                    ProgressView(value: value).frame(width: 135)
                    Button("取消") { model.cancelExport() }.buttonStyle(.link)
                } else if model.mode == .idle {
                    Text("录制时保存完整热像和温度表，停止后自动导出 MP4。")
                } else {
                    Text(model.message).lineLimit(1).truncationMode(.middle)
                }
                Spacer()
                if let path = model.directory {
                    Button { NSWorkspace.shared.open(path) } label: { Label("文件夹", systemImage: "folder") }
                        .buttonStyle(.borderless).help(path.path).disabled(model.number == 0)
                }
                if let archive = model.archive {
                    Text("第 \(model.number) / \(archive.entries.count) 帧").monospacedDigit()
                } else if model.reading != nil {
                    Text("\(model.number) 帧   ·   \(durationLabel(model.playhead))").monospacedDigit()
                }
            }.foregroundStyle(Color.thermalHint).font(.system(size: 12))
        }.padding(.horizontal, 24).frame(height: model.archive == nil ? 52 : 86)
    }
}
