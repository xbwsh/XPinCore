import SwiftUI

private struct PlotRequest: Equatable {
    let ids: [UUID]
    let metric: AnalysisMetric
    let viewport: ClosedRange<Double>
}

struct AnalysisChart: View {
    @ObservedObject var workspace: AnalysisWorkspace
    @AnalysisState private var result: (PlotRequest, [AnalysisPlot])?
    @AnalysisState private var cursor: Double?
    @AnalysisState private var tolerance = 0.0
    @AnalysisState private var fitScale = true
    @GestureState private var drag: ClosedRange<Double>?

    private var request: PlotRequest {
        PlotRequest(ids: workspace.chartVisible.map(\.id), metric: workspace.metric, viewport: workspace.viewport)
    }

    var body: some View {
        let key = request
        let plots = key == result?.0 ? result?.1 ?? [] : []
        let series = workspace.chartVisible
        VStack(alignment: .leading, spacing: 13) {
            HStack(alignment: .center, spacing: 8) {
                Image(systemName: "chart.xyaxis.line").foregroundStyle(XPin.brand)
                Text("曲线对比").font(.headline)
                Text(key.metric.unit).font(.caption).foregroundStyle(XPin.muted)
                Spacer(minLength: 5)
                if !workspace.metrics.isEmpty {
                    ViewThatFits(in: .horizontal) {
                        XPinSegments("指标", selection: $workspace.metric, options: workspace.metrics) {
                            $0 == .frameTime ? "最慢帧" : $0.rawValue
                        }.fixedSize()
                        Picker("指标", selection: $workspace.metric) {
                            ForEach(workspace.metrics, id: \.self) { m in
                                Text(m == .frameTime ? "最慢帧" : m.rawValue).tag(m)
                            }
                        }.labelsHidden().fixedSize()
                    }
                }
            }
            let colors = series.map(\.tint)
            GeometryReader { proxy in
                let rect = Self.plotRect(proxy.size)
                let t = cursor
                let selection = drag ?? workspace.selection
                let data = AnalysisDrawing(viewport: key.viewport, plots: plots, metric: key.metric, colors: colors, fit: fitScale)
                Canvas { context, size in
                    data.draw(&context, rect: Self.plotRect(size), selection: selection, cursor: t)
                }
                .overlay {
                    if series.isEmpty {
                        Text(key.metric.isThermal ? "请点选下方测温框显示曲线" : "请点选下方设备显示曲线").foregroundStyle(XPin.muted)
                    } else if key != result?.0 {
                        ProgressView().controlSize(.small)
                    } else if !plots.contains(where: { !$0.data.isEmpty }) {
                        Text("当前范围内没有该指标的实测数据").foregroundStyle(XPin.muted)
                    }
                }
                .contentShape(Rectangle())
                .onContinuousHover { event in
                    if case .active(let p) = event, rect.contains(p) {
                        cursor = data.time(p.x, rect: rect)
                        tolerance = min(0.75, max(0.005, 10 * data.span / rect.width))
                    } else { cursor = nil }
                }
                .gesture(DragGesture(minimumDistance: 2)
                    .updating($drag) { value, state, _ in
                        state = data.range(value, rect: rect, end: workspace.end)
                    }
                    .onEnded { value in
                        if let range = data.range(value, rect: rect, end: workspace.end) {
                            workspace.selection = range
                        }
                    })
                .onTapGesture(count: 2) { workspace.resetRange() }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(key.metric.rawValue)曲线，\(series.count) 条记录")
                .accessibilityValue("\(AnalysisFormat.clock(key.viewport.lowerBound)) 到 \(AnalysisFormat.clock(key.viewport.upperBound))")
            }.frame(height: 223)
            HStack(spacing: 6) {
                if let drag {
                    Text("\(AnalysisFormat.clock(drag.lowerBound, precision: 2)) – \(AnalysisFormat.clock(drag.upperBound, precision: 2))")
                        .foregroundStyle(XPin.brand).monospacedDigit()
                } else if let cursor {
                    Label(AnalysisFormat.clock(cursor, precision: 2), systemImage: "scope")
                        .foregroundStyle(XPin.brand).monospacedDigit()
                } else {
                    Text("悬停读数 · 拖动框选 · 双击复位")
                }
                Spacer(minLength: 4)
                if key.metric == .low { Text("原记录的 Low 曲线，区间结果见下方") }
                else if key.metric == .frameTime { Text("同一采样时刻显示最长帧间隔") }
                else if plots.contains(where: { $0.marks.contains { $0.link == .refresh } }) {
                    Text("虚线连接已核实的刷新点")
                } else { Text("按各自测试用时对齐") }
                Toggle("自适应纵轴", isOn: $fitScale).toggleStyle(.checkbox).padding(.leading, 6)
            }.font(.caption).foregroundStyle(XPin.muted)
            Divider()
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 200), spacing: 14, alignment: .leading)],
                      alignment: .leading, spacing: 9) {
                ForEach(workspace.chartItems) { item in
                    legend(item, plot: plots.first(where: { $0.id == item.id }))
                }
            }
            ThermalAnalysisView(items: workspace.visible,
                                time: cursor ?? drag?.lowerBound ?? workspace.selection?.lowerBound)
        }
        .task(id: key) {
            cursor = nil
            let runs = series.map(\.run)
            let task = Task.detached(priority: .userInitiated) {
                var charts: [AnalysisPlot] = []
                for run in runs {
                    if Task.isCancelled { break }
                    charts.append(AnalysisPlot(run: run, metric: key.metric, viewport: key.viewport))
                }
                return charts
            }
            let value = await withTaskCancellationHandler(operation: { await task.value }, onCancel: { task.cancel() })
            if !Task.isCancelled { result = (key, value) }
        }
    }

    private static func plotRect(_ size: CGSize) -> CGRect {
        CGRect(x: 54, y: 12, width: max(1, size.width - 65), height: max(1, size.height - 40))
    }

    private func legend(_ item: AnalysisItem, plot: AnalysisPlot?) -> some View {
        let shown = !workspace.hidden.contains(item.id)
        let m = workspace.metric
        let reading = cursor.flatMap { plot?.nearest($0, tolerance: tolerance) }
        return Button { workspace.setVisible(item.id) } label: {
            HStack(spacing: 8) {
                Image(systemName: shown ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(shown ? item.tint : XPin.muted)
                if let zone = item.run.thermalZone { ThermalBadge(zone: zone).opacity(shown ? 1 : 0.5) }
                VStack(alignment: .leading, spacing: 3) {
                    Text(workspace.title(for: item)).font(.callout.weight(.semibold)).lineLimit(1).truncationMode(.middle)
                    if let cursor, shown {
                        if let reading {
                            Text("实测于 \(AnalysisFormat.clock(reading.time, precision: 2))")
                                .monospacedDigit()
                        } else { Text("\(AnalysisFormat.clock(cursor, precision: 2)) 附近无读数").monospacedDigit() }
                    } else { Text(item.run.detail).lineLimit(1).truncationMode(.middle) }
                }.frame(maxWidth: .infinity, alignment: .leading).lineLimit(1).truncationMode(.middle)
                if !shown { Text("已隐藏") }
                else if !item.run.has(m) { Text("未采集") }
                else if cursor != nil {
                    Text(reading.map { "\(AnalysisFormat.value($0.value, m.precision)) \(m.unit)" } ?? "—")
                        .font(.system(.callout, design: .rounded).weight(.semibold)).foregroundStyle(item.tint).monospacedDigit()
                } else { Text(AnalysisFormat.clock(item.run.duration)).monospacedDigit() }
            }
            .font(.caption).foregroundStyle(shown ? Color.primary : XPin.muted)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(shown ? .isSelected : [])
        .help(([item.run.title, item.run.detail] + item.run.notes + [shown ? "点按隐藏" : "点按显示"]).joined(separator: "\n"))
    }
}

private struct AnalysisDrawing {
    let viewport: ClosedRange<Double>
    let plots: [AnalysisPlot]
    let metric: AnalysisMetric
    let colors: [Color]
    let fit: Bool
    var span: Double { max(viewport.upperBound - viewport.lowerBound, 0.000_001) }

    func time(_ x: CGFloat, rect: CGRect) -> Double {
        viewport.lowerBound + min(1, max(0, (x - rect.minX) / rect.width)) * span
    }

    func range(_ value: DragGesture.Value, rect: CGRect, end: Double) -> ClosedRange<Double>? {
        guard rect.contains(value.startLocation), abs(value.translation.width) >= 2 else { return nil }
        let a = min(end, time(value.startLocation.x, rect: rect)), b = min(end, time(value.location.x, rect: rect))
        guard abs(a - b) >= 0.001 else { return nil }
        return min(a,b)...max(a,b)
    }

    func draw(_ context: inout GraphicsContext, rect r: CGRect, selection: ClosedRange<Double>?, cursor: Double?) {
        let scale = AnalysisScale(plots, metric: metric, fit: fit)
        func x(_ value: Double) -> CGFloat { r.minX + r.width * (value - viewport.lowerBound) / span }
        func y(_ value: Double) -> CGFloat { r.maxY - r.height * (value - scale.low) / (scale.high - scale.low) }
        func line(_ a: CGPoint, _ b: CGPoint, _ color: Color, _ dash: [CGFloat] = []) {
            var p = Path()
            p.move(to: a)
            p.addLine(to: b)
            context.stroke(p, with: .color(color), style: StrokeStyle(lineWidth: 1, dash: dash))
        }
        func label(_ string: String, at point: CGPoint, anchor: UnitPoint) {
            context.draw(Text(string).font(.system(size: 11, design: .monospaced)).foregroundColor(XPin.muted),
                         at: point, anchor: anchor)
        }
        let ticks = Int(((scale.high - scale.low) / scale.step + 0.000001).rounded(.down))
        for i in 0...ticks {
            let v = scale.low + Double(i) * scale.step
            line(CGPoint(x: r.minX, y: y(v)), CGPoint(x: r.maxX, y: y(v)), XPin.line)
            label(AnalysisFormat.value(v, scale.digits), at: CGPoint(x: r.minX - 8, y: y(v)), anchor: .trailing)
        }
        let count = min(8, max(2, Int(r.width / (span < 10 ? 115 : 100))))
        for i in 0...count {
            let t = viewport.lowerBound + span * Double(i) / Double(count)
            line(.init(x: x(t), y: r.minY), .init(x: x(t), y: r.maxY), XPin.line, [2, 4])
            let digits = span < 0.1 ? 3 : span < 10 ? 2 : span < 30 ? 1 : 0
            label(AnalysisFormat.clock(t, precision: digits), at: CGPoint(x: x(t), y: r.maxY + 15),
                  anchor: i == 0 ? .leading : i == count ? .trailing : .center)
        }
        if let s = selection {
            let a = x(max(viewport.lowerBound, s.lowerBound)), b = x(min(viewport.upperBound, s.upperBound))
            if b > a {
                context.fill(Path(CGRect(x: a, y: r.minY, width: b - a, height: r.height)), with: .color(XPin.brand.opacity(0.11)))
                for side in [a,b] { line(.init(x: side, y: r.minY), .init(x: side, y: r.maxY), XPin.brand.opacity(0.8)) }
            }
        }
        for (i, plot) in plots.enumerated() where colors.indices.contains(i) {
            let tint = colors[i]
            var path = Path(), refresh = Path(), dots = Path()
            var prior: CGPoint?
            for (j,p) in plot.marks.enumerated() {
                let here = CGPoint(x: x(p.time), y: y(p.value))
                if p.link == .continuous, prior != nil { path.addLine(to: here) }
                else {
                    path.move(to: here)
                    if p.link == .refresh, let a = prior { refresh.move(to: a); refresh.addLine(to: here) }
                }
                let isolated = (j == 0 || p.link != .continuous) &&
                    (j == plot.marks.count - 1 || plot.marks[j+1].link != .continuous)
                if isolated || plot.marks.count <= 45 || j == plot.marks.count - 1 {
                    let radius: CGFloat = isolated || j == plot.marks.count - 1 ? 2.7 : 1.8
                    dots.addEllipse(in: CGRect(x: here.x - radius, y: here.y - radius, width: 2 * radius, height: 2 * radius))
                }
                prior = here
            }
            context.stroke(path, with: .color(tint), style: StrokeStyle(lineWidth: 1.65, lineCap: .round, lineJoin: .round))
            context.stroke(refresh, with: .color(tint.opacity(0.65)), style: StrokeStyle(lineWidth: 1.3, dash: [4, 4]))
            context.fill(dots, with: .color(tint))
        }
        if let cursor {
            line(.init(x: x(cursor), y: r.minY), .init(x: x(cursor), y: r.maxY), XPin.muted, [4, 3])
            for (i, plot) in plots.enumerated() where colors.indices.contains(i) {
                if let p = plot.nearest(cursor, tolerance: min(0.75, max(0.005, 10 * span / r.width))) {
                    let dot = Path(ellipseIn: CGRect(x: x(p.time) - 4, y: y(p.value) - 4, width: 8, height: 8))
                    context.fill(dot, with: .color(colors[i]))
                    context.stroke(dot, with: .color(XPin.surface), lineWidth: 1.5)
                }
            }
        }
    }
}
