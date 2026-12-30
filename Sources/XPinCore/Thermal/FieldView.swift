import SwiftUI

private typealias FieldState<Value> = SwiftUI.State<Value>

extension Color {
    init(hex: UInt32) {
        self.init(.sRGB, red: Double(hex >> 16 & 255) / 255, green: Double(hex >> 8 & 255) / 255,
                  blue: Double(hex & 255) / 255, opacity: 1)
    }
    static let thermalPeak = Color(hex: 0xff9965)
    static let thermalCenter = Color(hex: 0x63dfec)
    static let thermalHint = Color(hex: 0xa2b1c4)
    static let thermalLine = Color(hex: 0x303846)
}

func degrees(_ n: Double) -> String { String(format: "%.1f", n) }

private struct Target: View {
    let hot: Bool
    var body: some View {
        ZStack {
            if hot {
                Circle().stroke(.black.opacity(0.8), lineWidth: 4)
                Circle().stroke(Color.thermalPeak, lineWidth: 2)
            } else {
                ForEach([0, 90], id: \.self) { a in
                    HStack(spacing: 5) {
                        ForEach(0..<2, id: \.self) { _ in
                            Capsule().fill(Color.thermalCenter).frame(width: 6, height: 2)
                                .background(Capsule().fill(.black).padding(-1))
                        }
                    }.rotationEffect(.degrees(Double(a)))
                }
            }
        }.frame(width: 13, height: 13)
    }
}

struct ThermalField: View {
    let image: CGImage
    let value: C200Temperature
    let scale: ThermalScale
    @Binding var selection: Selection?
    var regions: [ThermalZone] = []
    var phoneLabels: [UUID: ThermalPhoneLabel] = [:]
    var highlight: UUID?
    var onDraw: ((Selection) -> Void)?
    @FieldState private var hovered: ThermalPoint?
    @FieldState private var dragging = false

    var body: some View {
        HStack(spacing: 12) {
            GeometryReader { proxy in
                let size = proxy.size
                let dx = size.width / CGFloat(C200Decoder.width)
                let dy = size.height / CGFloat(C200Decoder.height)
                ZStack(alignment: .topLeading) {
                    Image(decorative: image, scale: 1)
                        .resizable().interpolation(.high).frame(width: size.width, height: size.height)
                    Target(hot: false).position(x: 96.5 * dx, y: 128.5 * dy)
                    Target(hot: true).position(x: (CGFloat(value.hotX) + 0.5) * dx,
                                               y: (CGFloat(value.hotY) + 0.5) * dy)
                    ForEach(regions) { zone in
                        RegionOutline(zone: zone, regions: regions, phone: phoneLabels[zone.id], size: size, highlighted: zone.id == highlight,
                                      hot: zone.box.stats(in: value).hottest)
                    }
                    if let box = selection {
                        let w = max(box.isPoint ? 8 : 2, CGFloat(box.width) * dx)
                        let h = max(box.isPoint ? 8 : 2, CGFloat(box.height) * dy)
                        RoundedRectangle(cornerRadius: box.isPoint ? 4 : 1)
                            .stroke(.white, lineWidth: 1.5).shadow(color: .black, radius: 1)
                            .frame(width: w, height: h)
                            .position(x: (CGFloat(box.x0) + CGFloat(box.width) / 2) * dx,
                                      y: (CGFloat(box.y0) + CGFloat(box.height) / 2) * dy)
                    }
                    if let p = hovered, !dragging, let temperature = value.temperature(x: p.x, y: p.y) {
                        let px = (CGFloat(p.x) + 0.5) * dx, py = (CGFloat(p.y) + 0.5) * dy
                        Text("\(degrees(temperature)) °C   ·   \(p.x), \(p.y)")
                            .font(.system(size: 12, weight: .medium, design: .monospaced))
                            .fixedSize().padding(.horizontal, 10).padding(.vertical, 7)
                            .background(.black.opacity(0.82), in: RoundedRectangle(cornerRadius: 7))
                            .position(x: min(max(px, 92), size.width - 92), y: py < 54 ? py + 38 : py - 32)
                    }
                }
                .frame(width: size.width, height: size.height)
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .contentShape(Rectangle())
                .onContinuousHover { phase in
                    if case .active(let point) = phase { hovered = ThermalPoint(location: point, in: size) }
                    else { hovered = nil }
                }
                .gesture(DragGesture(minimumDistance: 0).onChanged { gesture in
                    dragging = true
                    selection = Selection(from: ThermalPoint(location: gesture.startLocation, in: size),
                                          to: ThermalPoint(location: gesture.location, in: size))
                }.onEnded { _ in
                    dragging = false
                    if let onDraw, let selection {
                        onDraw(selection)
                        self.selection = nil
                    }
                })
                .accessibilityLabel("热像测温区，中心 \(degrees(value.center)) 摄氏度，最高 \(degrees(value.maximum)) 摄氏度")
            }.aspectRatio(3 / 4, contentMode: .fit)
            VStack(spacing: 8) {
                Text(String(format: "%.0f°", scale.high))
                LinearGradient(colors: ThermalScale.stops.map { Color(hex: $0) },
                               startPoint: .bottom, endPoint: .top)
                    .frame(width: 11).clipShape(Capsule())
                    .overlay(Capsule().stroke(.white.opacity(0.12)))
                Text(String(format: "%.0f°", scale.low))
            }.font(.system(size: 12, weight: .medium).monospacedDigit()).frame(width: 33)
        }
    }
}

private struct RegionOutline: View {
    let zone: ThermalZone
    let regions: [ThermalZone]
    let phone: ThermalPhoneLabel?
    let size: CGSize
    let highlighted: Bool
    let hot: ThermalPoint

    var body: some View {
        let box = zone.box
        let dx = size.width / CGFloat(C200Decoder.width)
        let dy = size.height / CGFloat(C200Decoder.height)
        let x = CGFloat(box.x0) * dx, y = CGFloat(box.y0) * dy
        let w = CGFloat(box.width) * dx, h = CGFloat(box.height) * dy
        let tint = Color(hex: zone.color)
        ZStack(alignment: .topLeading) {
            Rectangle().stroke(.black.opacity(0.6), lineWidth: highlighted ? 5 : 3)
            Rectangle().stroke(tint, lineWidth: highlighted ? 3 : 1.5)
        }
        .frame(width: max(w, 1), height: max(h, 1))
        .position(x: x + w / 2, y: y + h / 2)
        Circle().stroke(.black.opacity(0.75), lineWidth: 3.5)
            .overlay(Circle().stroke(tint, lineWidth: 1.5))
            .frame(width: 8, height: 8)
            .position(x: (CGFloat(hot.x) + 0.5) * dx, y: (CGFloat(hot.y) + 0.5) * dy)
        let tag = tagFrame(dx: dx, dy: dy)
        HStack(spacing: 0) {
            Text(String(zone.number)).font(.system(size: 12, weight: .bold).monospacedDigit())
                .padding(.horizontal, 5).frame(minWidth: 20, minHeight: 20).fixedSize()
            if let phone, tag.width >= 52 {
                if phone.phones.isEmpty, phone.change != nil {
                    Image(systemName: "clock").font(.system(size: 10, weight: .medium)).padding(.trailing, 3)
                }
                Text(phone.tag).font(.system(size: 11, weight: .semibold))
                    .lineLimit(1).minimumScaleFactor(0.85).truncationMode(.middle).padding(.trailing, 6)
            }
        }
        .foregroundColor(.black).background(tint, in: RoundedRectangle(cornerRadius: 5))
        .frame(width: tag.width, alignment: tag.minX < x - 5 ? .trailing : .leading)
        .position(x: tag.midX, y: tag.midY)
        .allowsHitTesting(false)
    }

    // Neighbouring phones often share a top edge. Split the available space
    // between their centres so long model names don't cover the next number.
    private func tagFrame(dx: CGFloat, dy: CGFloat) -> CGRect {
        func top(_ box: Selection) -> CGFloat {
            let y = CGFloat(box.y0) * dy
            return y >= 21 ? y - 20 : y
        }
        func middle(_ box: Selection) -> CGFloat { CGFloat(box.x0 + box.x1 + 1) * dx / 2 }
        let x = CGFloat(zone.box.x0) * dx, y = top(zone.box)
        let center = middle(zone.box)
        var left: CGFloat = 3, right = size.width - 3
        if phone != nil {
            for other in regions where other.id != zone.id && abs(top(other.box) - y) < 21 {
                let peer = middle(other.box)
                let split = (center + peer) / 2
                if peer < center { left = max(left, split + 2) }
                if peer > center { right = min(right, split - 2) }
            }
        }
        let limit: CGFloat = phone == nil ? 20 : 180
        let start = max(x, left), end = min(right, CGFloat(zone.box.x1 + 1) * dx)
        if right - start < limit, end - left > right - start {
            let width = min(limit, max(20, end - left))
            return CGRect(x: end - width, y: y, width: width, height: 20)
        }
        return CGRect(x: min(start, right - 20), y: y, width: min(limit, max(20, right - start)), height: 20)
    }
}

struct TemperatureTrace: View {
    let series: [TracePoint]
    let position: Int64
    let until: Int64
    let replay: Bool
    let seek: (Int64) -> Void
    @FieldState private var peak = true

    var body: some View {
        let color: Color = peak ? .thermalPeak : .thermalCenter
        let begin = replay ? 0 : max(0, until - 60_000_000)
        let span = Double(max(1, until - begin))
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(replay ? "温度曲线" : "最近 60 秒").font(.system(size: 14, weight: .semibold))
                Spacer()
                Picker("温度曲线", selection: $peak) {
                    Text("最高温").tag(true)
                    Text("中心点").tag(false)
                }.labelsHidden().pickerStyle(.segmented).frame(width: 144)
            }
            GeometryReader { proxy in
                let width = max(1, proxy.size.width - 52)
                Canvas { context, size in
                    func value(_ point: TracePoint) -> Double { peak ? point.max : point.center }
                    let low = series.map(value).min() ?? 0
                    let high = series.map(value).max() ?? 1
                    let middle = (low + high) / 2
                    let range = max(1.0, ceil((high - low) * 6) / 5)
                    let h = max(1, size.height - 37)
                    func x(_ time: Int64) -> CGFloat { CGFloat(Double(time - begin) / span) * width }
                    func y(_ point: TracePoint) -> CGFloat { 9 + h * (0.5 - (value(point) - middle) / range) }
                    for tick in [0.0, 0.5, 1.0] {
                        let pos = 9 + h * tick
                        var rule = Path()
                        rule.move(to: CGPoint(x: 0, y: pos))
                        rule.addLine(to: CGPoint(x: width, y: pos))
                        context.stroke(rule, with: .color(.thermalLine), lineWidth: 1)
                        if !series.isEmpty {
                            let label = Text(degrees(middle + range * (0.5 - tick)) + "°")
                                .font(.system(size: 11).monospacedDigit()).foregroundColor(.thermalHint)
                            context.draw(label, at: CGPoint(x: size.width, y: pos), anchor: .trailing)
                        }
                    }
                    var trace = Path()
                    var previous: Int64?
                    var current: TracePoint?
                    for p in series {
                        let point = CGPoint(x: x(p.timeUS), y: y(p))
                        if let previous, p.timeUS - previous <= 1_000_000 { trace.addLine(to: point) }
                        else { trace.move(to: point) }
                        if p.timeUS <= position { current = p }
                        previous = p.timeUS
                    }
                    context.stroke(trace, with: .color(color.opacity(0.88)),
                                   style: StrokeStyle(lineWidth: 1.65, lineCap: .round, lineJoin: .round))
                    if let current {
                        var cursor = Path()
                        cursor.move(to: CGPoint(x: x(position), y: 9))
                        cursor.addLine(to: CGPoint(x: x(position), y: h + 9))
                        context.stroke(cursor, with: .color(.white.opacity(0.46)), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                        context.fill(Path(ellipseIn: CGRect(x: x(current.timeUS) - 3.5, y: y(current) - 3.5,
                                                           width: 7, height: 7)), with: .color(color))
                    }
                    for (t, align) in [(begin, UnitPoint.leading), (until, UnitPoint.trailing)] {
                        let label = Text(String(durationLabel(t).dropLast(4)))
                            .font(.system(size: 11).monospacedDigit()).foregroundColor(.thermalHint)
                        context.draw(label, at: CGPoint(x: align == .leading ? 0 : width, y: size.height - 7), anchor: align)
                    }
                }
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { event in
                    if replay { seek(Int64(max(0, min(1, event.location.x / width)) * span)) }
                })
            }
        }
    }
}
