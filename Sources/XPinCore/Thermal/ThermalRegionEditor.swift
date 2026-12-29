import SwiftUI

private typealias EditorState<Value> = SwiftUI.State<Value>

struct ThermalBadge: View {
    let zone: ThermalZone
    var body: some View {
        Text("\(zone.number)").font(.system(size: 11, weight: .bold).monospacedDigit())
            .foregroundStyle(.black).padding(.horizontal, 5).frame(minWidth: 19, minHeight: 19)
            .background(Color(hex: zone.color), in: RoundedRectangle(cornerRadius: 5))
    }
}

struct ThermalBoard<Body: View>: View {
    let title: String
    let subtitle: String
    let close: () -> Void
    @ViewBuilder var content: () -> Body
    var body: some View {
        VStack(spacing: 16) {
            HStack(spacing: 12) {
                Image(systemName: "viewfinder").font(.system(size: 22, weight: .medium)).foregroundStyle(XPin.brand)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.system(size: 19, weight: .semibold))
                    Text(subtitle).font(.caption).foregroundStyle(XPin.muted).lineLimit(2)
                }
                Spacer()
                Button(action: close) { Image(systemName: "xmark.circle.fill").font(.title3) }
                    .buttonStyle(.plain).foregroundStyle(XPin.muted).keyboardShortcut(.cancelAction).help("关闭")
            }
            content()
        }.padding(22).frame(width: 854, height: 628)
            .background(XPin.background)
    }
}

struct ThermalPreviewSurface: View {
    let value: C200Temperature?
    let zones: [ThermalZone]
    var highlight: UUID?
    var lockedScale: ThermalScale?
    @Binding var selection: Selection?
    var onDraw: ((Selection) -> Void)?
    var placeholder = "等待热像仪"
    @EditorState private var liveScale: ThermalScale?
    var body: some View {
        Group {
            if let value, let scale = lockedScale ?? liveScale {
                ThermalField(image: scale.image(value), value: value, scale: scale, selection: $selection,
                             regions: zones, highlight: highlight, onDraw: onDraw)
            } else {
                VStack(spacing: 14) {
                    Image(systemName: "viewfinder").font(.system(size: 44, weight: .thin)).foregroundStyle(.secondary)
                    Text(placeholder).multilineTextAlignment(.center).font(.callout).lineLimit(6).padding(.horizontal, 20)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .foregroundStyle(.white).frame(width: 402).frame(maxHeight: .infinity)
        .padding(11).background(Color(hex: 0x10151e), in: RoundedRectangle(cornerRadius: 13))
        .onAppear { updateScale() }
        .onChange(of: value?.minimum) { _ in updateScale() }
        .onChange(of: value?.maximum) { _ in updateScale() }
    }

    private func updateScale() {
        guard lockedScale == nil, let value else { return }
        if let current = liveScale {
            guard current.low > value.minimum || current.high < value.maximum else { return }
            liveScale = ThermalScale(minimum: min(current.low + 1, value.minimum),
                                     maximum: max(current.high - 1, value.maximum))
        } else { liveScale = ThermalScale(minimum: value.minimum, maximum: value.maximum) }
    }
}

struct ThermalNumbers: View {
    let stats: RegionStats
    var body: some View {
        HStack(spacing: 7) {
            ForEach([("最高", stats.maxC), ("平均", stats.meanC), ("最低", stats.minC)], id: \.0) { key, value in
                HStack(spacing: 4) {
                    Text(key).foregroundStyle(XPin.muted)
                    Text(degrees(value) + "°").fontWeight(.medium).monospacedDigit()
                }.lineLimit(1).minimumScaleFactor(0.8).frame(maxWidth: .infinity, alignment: .leading)
            }
        }.font(.system(size: 12))
    }
}

/// The standalone viewer supplies its live frame here, without opening the
/// camera again. Both testing apps use the exact same editor and layout file.
struct ThermalRegionEditor: View {
    let layout: ThermalLayout
    let layoutOnly: Bool
    let selected: [ThermalZone]
    let frame: C200Temperature?
    var problem: String?
    var retry: (() -> Void)?
    var disableTitle = "关闭热像"
    let apply: ([ThermalZone]) throws -> Void
    @Environment(\.dismiss) private var dismiss
    @EditorState private var original: [ThermalZone] = []
    @EditorState private var zones: [ThermalZone] = []
    @EditorState private var checked: Set<UUID> = []
    @EditorState private var redraw: UUID?
    @EditorState private var selection: Selection?
    @EditorState private var issue: String?

    var body: some View {
        ThermalBoard(title: "测温框设置", subtitle: "C200 Pro  ·  192 × 256     在热像上拖动画框，按框记录温度。", close: { dismiss() }) {
            HStack(alignment: .top, spacing: 20) {
                ThermalPreviewSurface(value: frame, zones: zones, highlight: redraw,
                                      selection: $selection, onDraw: draw, placeholder: problem ?? "正在连接 C200 Pro…")
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text(layoutOnly ? "共享布局" : "本次录制的测温框").font(.headline)
                        Spacer()
                        if !layoutOnly, !zones.isEmpty {
                            Button(checked.count == zones.count ? "全不选" : "全选") {
                                checked = checked.count == zones.count ? [] : Set(zones.map(\.id))
                            }.buttonStyle(.link)
                        }
                    }
                    Text(layoutOnly ? "两款应用都可使用保存的布局。开始测试前，在「热像」中勾选需要的框。" :
                            "布局在性能和充电之间共用。勾选的框随测试启停，整幅热像只录一份。")
                        .foregroundStyle(XPin.muted).font(.callout).fixedSize(horizontal: false, vertical: true)
                    if problem != nil {
                        HStack {
                            Label("预览不可用", systemImage: "exclamationmark.triangle").foregroundStyle(XPin.warning)
                            if let retry { Button("重新连接", action: retry).buttonStyle(.link) }
                        }.font(.callout)
                    }
                    if let redraw, let box = zones.first(where: { $0.id == redraw }) {
                        HStack {
                            Text("在画面上重画「\(box.name)」").lineLimit(1).foregroundStyle(XPin.brand)
                            Spacer()
                            Button("取消重画") { self.redraw = nil }.buttonStyle(.link)
                        }.font(.callout)
                    }
                    if zones.isEmpty {
                        VStack(spacing: 10) {
                            Image(systemName: "rectangle.dashed").font(.largeTitle)
                            Text("在左侧画面中拖出第一个测温框").font(.callout)
                            if frame != nil {
                                Button("使用全画面") {
                                    draw(Selection(from: ThermalPoint(x: 0, y: 0), to: ThermalPoint(x: 191, y: 255)))
                                }.buttonStyle(.link)
                            }
                        }.foregroundStyle(XPin.muted).frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        ScrollViewReader { scroll in
                            ScrollView {
                                VStack(spacing: 9) {
                                    ForEach($zones) { $zone in
                                        zoneCard($zone).id(zone.id)
                                    }
                                }.padding(2)
                            }.onChange(of: zones.count) { n in
                                if let last = zones.last, n > 0 { scroll.scrollTo(last.id, anchor: .bottom) }
                            }
                        }
                    }
                    if let issue { Text(issue).foregroundStyle(XPin.warning).font(.callout).fixedSize(horizontal: false, vertical: true) }
                    HStack(spacing: 9) {
                        if !layoutOnly {
                            Button(disableTitle) {
                                do { try apply([]); dismiss() }
                                catch { issue = error.localizedDescription }
                            }.buttonStyle(XPinButton())
                        }
                        Spacer()
                        Button(layoutOnly ? "保存布局" : checked.isEmpty ? "保存并关闭" : "启用 \(checked.count) 个框") {
                            save()
                        }.buttonStyle(XPinButton(fill: XPin.brand)).disabled(zones.isEmpty && original.isEmpty)
                    }
                }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
        .onAppear {
            do {
                original = try layout.load()
                zones = original
                let current = Set(selected.map(\.id))
                checked = current.isEmpty ? Set(zones.map(\.id)) : current.intersection(zones.map(\.id))
            } catch { issue = error.localizedDescription }
        }
    }

    private func zoneCard(_ binding: Binding<ThermalZone>) -> some View {
        let zone = binding.wrappedValue
        let selected = checked.contains(zone.id)
        return VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 8) {
                if !layoutOnly {
                    Toggle(zone.name, isOn: Binding(get: { checked.contains(zone.id) }, set: { on in
                        if on { checked.insert(zone.id) } else { checked.remove(zone.id) }
                    })).labelsHidden().toggleStyle(.checkbox)
                }
                ThermalBadge(zone: zone)
                TextField("测温框名称", text: binding.name).textFieldStyle(.plain)
                    .font(.system(size: 13, weight: .semibold)).lineLimit(1)
                Button { redraw = redraw == zone.id ? nil : zone.id } label: {
                    Image(systemName: "pencil.and.outline").foregroundStyle(redraw == zone.id ? XPin.brand : XPin.muted)
                }.buttonStyle(.plain).help("重画这个框")
                Button {
                    checked.remove(zone.id)
                    if redraw == zone.id { redraw = nil }
                    zones.removeAll { $0.id == zone.id }
                } label: { Image(systemName: "trash").foregroundStyle(XPin.muted) }
                    .buttonStyle(.plain).help("从布局移除，历史记录不受影响")
            }
            if let frame { ThermalNumbers(stats: zone.box.stats(in: frame)) }
            else {
                Text("X \(zone.box.x0)–\(zone.box.x1)    Y \(zone.box.y0)–\(zone.box.y1)")
                    .font(.caption.monospacedDigit()).foregroundStyle(XPin.muted)
            }
        }
        .padding(12).background(XPin.surface, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(selected && !layoutOnly ? XPin.brand.opacity(0.6) : XPin.line))
    }

    private func draw(_ area: Selection) {
        guard !area.isPoint else { return }
        if let redraw, let index = zones.firstIndex(where: { $0.id == redraw }) {
            zones[index].box = area
            self.redraw = nil
        } else {
            let used = Set(zones.map(\.number))
            let number = (1...(zones.count + 1)).first { !used.contains($0) } ?? (zones.count + 1)
            let zone = ThermalZone(number: number, box: area)
            zones.append(zone)
            checked.insert(zone.id)
        }
        issue = nil
    }

    private func save() {
        do {
            for i in zones.indices { zones[i].name = zones[i].name.trimmingCharacters(in: .whitespacesAndNewlines) }
            try layout.save(zones, replacing: original)
            try apply(layoutOnly ? zones : zones.filter { checked.contains($0.id) })
            dismiss()
        } catch { issue = error.localizedDescription }
    }
}
