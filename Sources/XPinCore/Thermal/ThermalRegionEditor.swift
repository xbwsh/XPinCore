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

/// Inline presentations navigate within their host. Only standalone sheets
/// should ever use SwiftUI's dismiss action (which can close the main window).
struct ThermalPageContext {
    let backTitle: String
    let back: () -> Void
    var target: String?
    var canRecord = true
    var deviceName: String?
    var otherDevices: [(name: String, zones: [ThermalZone])] = []

    // A shared layout may have been renamed or redrawn since a different
    // phone was configured. Only label the rectangle it actually measures.
    func otherOwners(of zone: ThermalZone) -> [String] {
        otherDevices.compactMap { device in
            device.zones.contains { $0.id == zone.id && $0.box == zone.box } ? device.name : nil
        }
    }

    func phoneLabels(for zones: [ThermalZone], selected: [ThermalZone], checked: Set<UUID>? = nil) -> [UUID: ThermalPhoneLabel] {
        guard let deviceName else { return [:] }
        var labels: [UUID: ThermalPhoneLabel] = [:]
        for zone in zones {
            let bound = selected.contains { $0.id == zone.id && $0.box == zone.box }
            var phones = otherOwners(of: zone)
            if bound { phones.insert(deviceName, at: 0) }
            var change: ThermalPhoneLabel.Change?
            if let checked, checked.contains(zone.id) != bound {
                change = bound ? .remove(deviceName) : .add(deviceName)
            }
            labels[zone.id] = ThermalPhoneLabel(phones: phones, change: change)
        }
        return labels
    }
}

struct ThermalPhoneLabel: Equatable {
    enum Change: Equatable { case add(String), remove(String) }
    let phones: [String]
    let change: Change?

    var tag: String {
        guard let first = phones.first else {
            if case .add(let name) = change { return name }
            return "未绑定"
        }
        return phones.count == 1 ? first : "\(first) +\(phones.count - 1)"
    }

    var detail: String {
        var parts: [String] = []
        var names = phones[...]
        switch change {
        case .add(let name): parts.append("待绑定 " + name)
        case .remove(let name):
            parts.append("待解除 " + name)
            names = names.dropFirst()
        case nil: break
        }
        if !names.isEmpty { parts.append("已绑定 " + names.joined(separator: "、")) }
        return parts.isEmpty ? "未绑定" : parts.joined(separator: "  ·  ")
    }
}

struct ThermalPhoneLine: View {
    let label: ThermalPhoneLabel
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            Image(systemName: "smartphone").accessibilityHidden(true)
            Text(label.detail).fixedSize(horizontal: false, vertical: true)
        }
        .font(.system(size: 12, weight: .medium))
        .foregroundStyle(label.phones.isEmpty ? XPin.muted : XPin.brand)
        .help(label.detail)
    }
}

struct ThermalBoard<Preview: View, Controls: View>: View {
    let title: String
    let subtitle: String
    var page: ThermalPageContext?
    var busy = false
    let close: () -> Void
    @ViewBuilder var preview: () -> Preview
    @ViewBuilder var controls: () -> Controls

    var body: some View {
        VStack(spacing: 16) {
            HStack(spacing: 12) {
                if let page {
                    Button(action: page.back) { Label(page.backTitle, systemImage: "chevron.left") }
                        .buttonStyle(XPinButton()).fixedSize().keyboardShortcut(.cancelAction).disabled(busy)
                    Divider().frame(height: 32)
                } else {
                    Image(systemName: "viewfinder").font(.system(size: 22, weight: .medium)).foregroundStyle(XPin.brand)
                }
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 10) {
                        Text(title).font(.system(size: page == nil ? 19 : 22, weight: .semibold)).fixedSize()
                        if let target = page?.target {
                            Text(target).font(.system(size: 13, weight: .medium))
                                .lineLimit(1).truncationMode(.middle).help(target)
                        }
                    }
                    Text(subtitle).font(.caption).foregroundStyle(XPin.muted).lineLimit(2)
                }
                Spacer(minLength: 0)
                if page == nil {
                    Button(action: close) { Image(systemName: "xmark.circle.fill").font(.title3) }
                        .buttonStyle(.plain).foregroundStyle(XPin.muted).keyboardShortcut(.cancelAction).help("关闭")
                }
            }
            if page != nil { Divider() }
            GeometryReader { space in
                let available = max(0, space.size.width - 20)
                let side = page == nil ? 366 : min(500, max(304, available * 0.44))
                HStack(alignment: .top, spacing: 20) {
                    preview().frame(width: max(0, available - side), height: space.size.height)
                    controls().frame(width: side, height: space.size.height, alignment: .topLeading)
                }
            }
        }.padding(22).frame(width: page == nil ? 854 : nil, height: page == nil ? 628 : nil)
            .background(XPin.background)
    }
}

struct ThermalPreviewSurface: View {
    let value: C200Temperature?
    let zones: [ThermalZone]
    var phoneLabels: [UUID: ThermalPhoneLabel] = [:]
    var highlight: UUID?
    var lockedScale: ThermalScale?
    @Binding var selection: Selection?
    var onDraw: ((Selection) -> Void)?
    var placeholder = "等待热像仪"
    @EditorState private var liveScale: ThermalScale?
    var body: some View {
        ZStack {
            if let value {
                // Draw the first frame immediately. The range may stay constant
                // for the entire preview and never trigger another update.
                let scale = lockedScale ?? liveScale ?? ThermalScale(minimum: value.minimum, maximum: value.maximum)
                ThermalField(image: scale.image(value), value: value, scale: scale, selection: $selection,
                             regions: zones, phoneLabels: phoneLabels, highlight: highlight, onDraw: onDraw)
            } else {
                VStack(spacing: 14) {
                    Image(systemName: "viewfinder").font(.system(size: 44, weight: .thin)).foregroundStyle(.secondary)
                    Text(placeholder).multilineTextAlignment(.center).font(.callout).lineLimit(6).padding(.horizontal, 20)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .foregroundStyle(.white).frame(maxWidth: .infinity, maxHeight: .infinity)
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
    var page: ThermalPageContext?
    let apply: ([ThermalZone]) throws -> Void
    @Environment(\.dismiss) private var dismiss
    @EditorState private var original: [ThermalZone] = []
    @EditorState private var zones: [ThermalZone] = []
    @EditorState private var checked: Set<UUID> = []
    @EditorState private var redraw: UUID?
    @EditorState private var selection: Selection?
    @EditorState private var issue: String?

    var body: some View {
        let labels = page?.phoneLabels(for: zones, selected: selected, checked: checked) ?? [:]
        ThermalBoard(title: page == nil ? "测温框设置" : "温枪采集",
                     subtitle: "C200 Pro  ·  192 × 256     在热像上拖动画框，按框记录温度。", page: page, close: close) {
            ThermalPreviewSurface(value: frame, zones: zones, phoneLabels: labels, highlight: redraw,
                                  selection: $selection, onDraw: draw, placeholder: problem ?? "正在连接 C200 Pro…")
        } controls: {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text(layoutOnly ? "共享布局" : page == nil ? "本次录制的测温框" : "绑定到当前设备").font(.headline)
                    Spacer()
                    if page != nil, !layoutOnly, !selected.isEmpty {
                        Button("解除绑定", action: disable).buttonStyle(.link).help("下次测试只采集性能，保留测温框布局")
                    }
                    if !layoutOnly, !zones.isEmpty {
                        Button(checked.count == zones.count ? "全不选" : "全选") {
                            checked = checked.count == zones.count ? [] : Set(zones.map(\.id))
                        }.buttonStyle(.link)
                    }
                }
                Text(instructions)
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
                                    zoneCard($zone, phone: labels[zone.id]).id(zone.id)
                                }
                            }.padding(2)
                        }.onChange(of: zones.count) { n in
                            if let last = zones.last, n > 0 { scroll.scrollTo(last.id, anchor: .bottom) }
                        }
                    }
                }
                if let issue { Text(issue).foregroundStyle(XPin.warning).font(.callout).fixedSize(horizontal: false, vertical: true) }
                actions
            }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .onAppear {
            do {
                original = try layout.load()
                zones = original
                let current = Set(selected.map(\.id))
                // A second phone should not silently select the first phone's
                // boxes. Explicitly ticking one still allows sharing it.
                let available = zones.filter { page?.otherOwners(of: $0).isEmpty ?? true }
                checked = current.isEmpty ? Set(available.map(\.id)) : current.intersection(zones.map(\.id))
            } catch { issue = error.localizedDescription }
        }
    }

    private var instructions: String {
        if layoutOnly {
            return page == nil ? "两款应用都可使用保存的布局。开始测试前，在「热像」中勾选需要的框。" :
                "这里可以预览和保存布局。连接手机后，在目标设备的「温枪采集」里勾选并绑定测温框。"
        }
        return page == nil ? "布局在性能和充电之间共用。勾选的框随测试启停，整幅热像只录一份。" :
            "勾选测温框并绑定，回到性能页点「开始采集」或「停止采集」。每个框的最高温每秒记录一次，放在 Excel 最右侧。"
    }

    @ViewBuilder private var actions: some View {
        if page?.canRecord == false {
            Text("本地记录目录不可用，暂时无法绑定温枪。").font(.callout).foregroundStyle(XPin.warning)
        }
        HStack(spacing: 9) {
            if !layoutOnly, page == nil {
                Button(disableTitle, action: disable).buttonStyle(XPinButton())
            }
            Spacer(minLength: 0)
            Button(saveTitle, action: save)
                .buttonStyle(XPinButton(fill: XPin.brand))
                .disabled((zones.isEmpty && original.isEmpty) || (page?.canRecord == false && !checked.isEmpty))
        }
    }

    private var saveTitle: String {
        if layoutOnly { return "保存布局" }
        if checked.isEmpty {
            if page == nil { return "保存并关闭" }
            if zones.isEmpty && original.isEmpty { return "绑定测温框并返回" }
            return selected.isEmpty ? "仅保存布局并返回" : "解除绑定并返回"
        }
        return page == nil ? "启用 \(checked.count) 个框" : "绑定 \(checked.count) 个框并返回"
    }

    private func close() {
        if let page { page.back() } else { dismiss() }
    }

    private func disable() {
        do { try apply([]); close() }
        catch { issue = error.localizedDescription }
    }

    private func zoneCard(_ binding: Binding<ThermalZone>, phone: ThermalPhoneLabel?) -> some View {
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
            if let phone { ThermalPhoneLine(label: phone) }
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
            original = zones
            try apply(layoutOnly ? zones : zones.filter { checked.contains($0.id) })
            close()
        } catch { issue = error.localizedDescription }
    }
}
