import SwiftUI

private struct StatisticsKey: Equatable {
    let ids: [UUID]
    let range: ClosedRange<Double>
}

private struct AnalysisCell {
    let title: String
    let unit: String
    let value: String
    let hint: String

    init(_ title: String, _ unit: String, _ value: String, _ hint: String = "") {
        self.title = title
        self.unit = unit
        self.value = value
        self.hint = hint
    }

    var text: String { value == "—" || unit.isEmpty ? value : "\(value) \(unit)" }
}

private extension AnalysisSummary {
    func cells(kind: AnalysisKind, available: Set<AnalysisMetric>) -> [AnalysisCell] {
        var rows: [AnalysisCell] = []
        func number(_ title: String, _ unit: String, _ value: Double?, _ precision: Int = 2, _ note: String = "") {
            rows.append(AnalysisCell(title, unit, AnalysisFormat.value(value, precision), note))
        }
        func seconds(_ title: String, _ value: Double?, _ note: String) {
            rows.append(AnalysisCell(title, "", value.map { AnalysisFormat.clock($0, precision: 1) } ?? "—", note))
        }
        func count(_ metric: AnalysisMetric) {
            guard available.contains(metric) else { return }
            let n = stats[metric]?.count ?? 0
            let gaps = stats[metric]?.gaps ?? 0
            rows.append(AnalysisCell(metric.rawValue + "样本", "条", "\(n)", "实测 \(n) 条 · 区间内 \(gaps) 处断点"))
        }
        if available.contains(.zoneMax) {
            number("区域峰值", "℃", stats[.zoneMax]?.maximum, 1)
            number("平均表面温度", "℃", stats[.zoneMean]?.average, 1, "区间内各帧框内平均温度的算术平均")
            number("区域最低温", "℃", stats[.zoneMin]?.minimum, 1)
            count(.zoneMax)
            return rows
        }
        if kind == .performance {
            let fps = stats[.fps], watts = stats[.power]
            if available.contains(.fps) { number("平均帧率", "FPS", fps?.average) }
            let note = lowSource == .reported ? "来自原报表全程汇总" :
                frameCount < 100 ? "区间至少需要 100 个有效逐帧间隔" : "按所选时段内最慢 1% 的帧间隔计算"
            number(lowSource == .reported ? "1% Low（原表）" : "1% Low", "FPS", low, 2, note)
            if available.contains(.fps) {
                number("帧率标准差", "FPS", fps?.deviation, 2, "有效帧率采样点的总体标准差")
            }
            if available.contains(.power) {
                number("平均功耗", "W", watts?.average, 2, "有效整机放电功耗读数的算术平均")
                if available.contains(.fps) {
                    let basis = "仅使用同时测得帧率和功耗的采样点，先求和再相除"
                    number("每瓦帧率", "FPS/W", fpsPerWatt, 2, efficiency == nil ?
                            "选区平均帧率除以平均功耗，两项的实测点或连续采样段须有重叠" : basis)
                    if let efficiency {
                        number("每帧能耗", "mJ/帧", efficiency.millijoulesPerFrame, 2, basis)
                    }
                }
                number("峰值功耗", "W", watts?.maximum)
                number("累计耗电", "mWh", watts?.wattHours.map { $0 * 1_000 }, 2, "仅对相邻、连续的放电读数按实际时间积分")
                seconds("有效功耗时长", watts?.measuredSeconds, "不跨剪辑、断线、缺测或电池未刷新区间")
            }
            if available.contains(.fps) {
                number("最低帧率", "FPS", fps?.minimum)
                number("最高帧率", "FPS", fps?.maximum)
            }
            for metric in [AnalysisMetric.cpu, .appCPU] where available.contains(metric) {
                number("平均" + metric.rawValue, metric.unit, stats[metric]?.average, metric.precision)
            }
            if available.contains(.temperature) { number("最高电池温度", "℃", stats[.temperature]?.maximum, 1) }
            for metric in [AnalysisMetric.gpuLoad, .gpuClock, .gpuTemperature, .appRSS, .batteryCurrent, .batteryVoltage]
                where available.contains(metric) {
                number("平均" + metric.rawValue, metric.unit, stats[metric]?.average, metric.precision)
                number("峰值" + metric.rawValue, metric.unit, stats[metric]?.maximum, metric.precision)
            }
            count(.fps)
            count(.power)
            if available.contains(.frameTime) {
                number("平均帧间隔", "ms", averageInterval)
                number("最长帧间隔", "ms", longestInterval)
            }
            rows.append(AnalysisCell("逐帧间隔", "个", "\(frameCount)", note))
        } else if let c = charge {
            let usb = stats[.usbPower]
            func milestone(_ minutes: Int, _ point: AnalysisPoint?) {
                let detail = point.map { "实际采样用时 \(AnalysisFormat.clock($0.time, precision: 2))" } ?? "时长不足或目标时刻缺测"
                number("\(minutes) 分钟电量", "%", point?.value, 1, detail)
                let gain = point.flatMap { p in c.firstLevel.map { p.value - $0 } }
                number("\(minutes) 分钟增量", "百分点", gain, 1, detail)
            }
            if available.contains(.level) {
                number("起始电量", "%", c.firstLevel, 1)
                number("末次电量", "%", c.lastLevel, 1)
                milestone(10, c.at10)
                milestone(30, c.at30)
                let crossing = "从选区起点到首次实测达到目标。起点已达到、起始缺测或未达标时留空"
                seconds("充至 80%", c.to80, crossing)
                seconds("充至 100%", c.to100, crossing)
                if available.contains(.usbPower) {
                    seconds("涓流时长", c.trickle, "从首次显示 100% 到满足充满判定。须连续低于 1 W 达 10 分钟，后续 60 秒无超过 5 W 的回升，电量保持满电 120 秒")
                }
            }
            if available.contains(.usbPower) {
                number("峰值 USB 功率", "W", usb?.maximum)
                number("平均 USB 功率", "W", usb?.weightedAverage, 2, "只对连续采样区间按时间加权")
                number("USB 输入电能", "Wh", usb?.wattHours, 3, "按连续功率读数和实测时间积分，不跨掉线、暂停和剪辑点")
                number("有效功率时长", "s", usb.flatMap { $0.count > 0 ? $0.measuredSeconds : nil }, 2)
            }
            if available.contains(.voltage) { number("平均电压", "V", stats[.voltage]?.weightedAverage, 3) }
            if available.contains(.current) { number("平均电流", "A", stats[.current]?.weightedAverage, 3) }
            count(.level)
            count(.usbPower)
        }
        return rows
    }
}

struct AnalysisMatrix: View {
    @ObservedObject var workspace: AnalysisWorkspace
    @AnalysisState private var result: (StatisticsKey, [AnalysisSummary])?

    var body: some View {
        let items = workspace.chartVisible
        let range = workspace.range
        let key = StatisticsKey(ids: items.map(\.id), range: range)
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Image(systemName: "tablecells").foregroundStyle(XPin.brand)
                Text(workspace.changedRange ? "区间统计" : "全程统计").font(.headline)
                Spacer()
                Text("\(AnalysisFormat.clock(range.lowerBound, precision: 1)) – \(AnalysisFormat.clock(range.upperBound, precision: 1))")
                    .font(.callout).monospacedDigit().foregroundStyle(XPin.muted)
            }
            if let (saved, summaries) = result, saved == key {
                let available = Set(workspace.metrics.filter { $0.isThermal == workspace.metric.isThermal })
                let columns = summaries.map { $0.cells(kind: workspace.kind, available: available) }
                if items.count == 1, let data = columns.first {
                    solo(data)
                } else if let first = columns.first {
                    matrix(items, columns, first: first)
                }
                let notes = items.count == 1 ? items[0].run.notes : []
                if !notes.isEmpty {
                    Text(notes.joined(separator: " · ")).font(.caption).foregroundStyle(XPin.muted)
                }
                Text(workspace.metric.isThermal ?
                     "每个测温框独立统计。超过一秒没有新读数的区间留空，电池温度单独记录。" : workspace.kind == .performance ?
                     "仅统计区间内实测点。逐帧数据不足时不估算 1% Low，原表汇总仅用于全程。" :
                     "里程碑从选区起点算起，取目标时刻起 1.5 秒内首个实测值。USB 电能只计连续采样区间。")
                    .font(.caption).foregroundStyle(XPin.muted).fixedSize(horizontal: false, vertical: true)
            } else {
                ProgressView("正在计算…").controlSize(.small).frame(maxWidth: .infinity, minHeight: 120)
            }
        }
        .task(id: key) {
            let runs = items.map(\.run)
            let task = Task.detached(priority: .userInitiated) {
                var summaries: [AnalysisSummary] = []
                for run in runs {
                    if Task.isCancelled { break }
                    summaries.append(AnalysisSummary(run, range: range))
                }
                return summaries
            }
            let summaries = await withTaskCancellationHandler(operation: { await task.value }, onCancel: { task.cancel() })
            if !Task.isCancelled { result = (key, summaries) }
        }
    }

    private func solo(_ rows: [AnalysisCell]) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 145), spacing: 14)], alignment: .leading, spacing: 16) {
            ForEach(rows.indices, id: \.self) { i in
                let cell = rows[i]
                VStack(alignment: .leading, spacing: 4) {
                    Text(cell.title).font(.caption).foregroundStyle(XPin.muted)
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text(cell.value).font(.system(size: 19, weight: .semibold, design: .rounded)).monospacedDigit()
                        if cell.value != "—" { Text(cell.unit).font(.caption).foregroundStyle(XPin.muted) }
                    }.lineLimit(1).minimumScaleFactor(0.75)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .help(cell.hint.isEmpty ? cell.title : cell.hint)
            }
        }.padding(.vertical, 4)
    }

    private func matrix(_ items: [AnalysisItem], _ columns: [[AnalysisCell]], first: [AnalysisCell]) -> some View {
        GeometryReader { proxy in
            let available = max(0, proxy.size.width - 135)
            // Keep three devices visible alongside the row labels even at
            // the clients' minimum 980 pt window width.
            let width = max(154, floor(available / CGFloat(max(1, items.count))))
            HStack(alignment: .top, spacing: 0) {
                VStack(alignment: .leading, spacing: 0) {
                    Text("指标").font(.callout.weight(.medium)).frame(height: 48)
                    ForEach(first.indices, id: \.self) { row in
                        let name = first[row].title == "1% Low（原表）" ? "1% Low" : first[row].title
                        Text(name).font(.callout).frame(width: 135, height: 31, alignment: .leading)
                            .overlay(alignment: .top) { Divider() }
                    }
                }.foregroundStyle(XPin.muted)
                ScrollView(.horizontal) {
                    HStack(alignment: .top, spacing: 0) {
                        ForEach(items.indices, id: \.self) { i in
                            let item = items[i]
                            VStack(alignment: .trailing, spacing: 0) {
                                VStack(alignment: .trailing, spacing: 2) {
                                    HStack(spacing: 5) {
                                        Circle().fill(item.tint).frame(width: 7, height: 7)
                                        Text(workspace.title(for: item)).font(.callout.weight(.semibold)).truncationMode(.middle)
                                    }
                                    Text(item.run.detail).font(.caption).foregroundStyle(XPin.muted).truncationMode(.middle)
                                }
                                .lineLimit(1).minimumScaleFactor(0.89).padding(.leading, 10).frame(height: 48)
                                .help(([item.run.title, item.run.detail] + item.run.notes).joined(separator: "\n"))
                                ForEach(columns[i].indices, id: \.self) { row in
                                    let cell = columns[i][row]
                                    HStack(spacing: 4) {
                                        if cell.title == "1% Low（原表）" { Text("原表").foregroundStyle(XPin.muted).font(.caption) }
                                        Text(cell.text).monospacedDigit().font(.callout.weight(.medium))
                                            .foregroundStyle(cell.value == "—" ? XPin.muted : Color.primary)
                                    }
                                    .frame(width: width, height: 31, alignment: .trailing)
                                    .overlay(alignment: .top) { Divider() }
                                    .help(cell.hint.isEmpty ? cell.title : cell.hint)
                                }
                            }.frame(width: width, alignment: .trailing)
                        }
                    }
                }
            }
        }.frame(height: CGFloat(first.count * 31 + 62))
    }
}
