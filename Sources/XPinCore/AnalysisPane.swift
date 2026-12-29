import AppKit
import SwiftUI

public struct AnalysisPane: View {
    @ObservedObject var workspace: AnalysisWorkspace
    @AnalysisState private var dropping = false
    @AnalysisState private var editTime = false

    public init(_ workspace: AnalysisWorkspace) { self.workspace = workspace }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            if let issue = workspace.issues.last {
                HStack {
                    Image(systemName: "exclamationmark.triangle").foregroundStyle(XPin.warning)
                    Text(issue).font(.callout).lineLimit(3).help(workspace.issues.joined(separator: "\n"))
                    Spacer()
                    Button { workspace.issues.removeLast() } label: {
                        Image(systemName: "xmark.circle.fill")
                    }.buttonStyle(.plain).accessibilityLabel("关闭提示")
                }
                .padding(10).background(XPin.warning.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
            }
            if workspace.items.isEmpty {
                empty
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        rangeBar
                        AnalysisChart(workspace: workspace).analysisSurface()
                        if !workspace.chartVisible.isEmpty { AnalysisMatrix(workspace: workspace).analysisSurface() }
                    }
                    .padding(1).padding(.bottom, 14)
                }
            }
        }
        .padding(.horizontal, 24).padding(.top, 26).padding(.bottom, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(XPin.background)
        .overlay {
            if dropping {
                RoundedRectangle(cornerRadius: 16).strokeBorder(XPin.brand, style: StrokeStyle(lineWidth: 2, dash: [8, 4]))
                    .padding(10).allowsHitTesting(false)
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            let local = urls.filter(\.isFileURL)
            guard !local.isEmpty else { return false }
            workspace.importFiles(local)
            return true
        } isTargeted: { dropping = $0 }
    }

    private var header: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 9) {
                    Text(workspace.kind.title).font(.system(size: 23, weight: .semibold))
                    if !workspace.items.isEmpty {
                        Text("\(workspace.visible.count) / \(workspace.items.count) 组数据")
                            .font(.caption.weight(.medium)).monospacedDigit().foregroundStyle(XPin.brand)
                            .padding(.horizontal, 9).frame(height: 22)
                            .background(XPin.brand.opacity(0.09), in: Capsule())
                    }
                }
                Text(workspace.metric.isThermal ? "对比各测温框的表面温度，沿时间轴回看热像" :
                     workspace.kind == .performance ? "同一时间范围内比较帧率、流畅度与功耗" : "同一时间范围内比较电量与 USB 输入")
                    .font(.callout).foregroundStyle(XPin.muted)
            }
            Spacer(minLength: 4)
            if !workspace.pending.isEmpty {
                ProgressView().controlSize(.small)
                Text("读取中 \(workspace.pending.count)").font(.caption).foregroundStyle(XPin.muted)
            }
            if !workspace.items.isEmpty || !workspace.pending.isEmpty {
                Button { workspace.clear() } label: { Label("清空对比", systemImage: "xmark.circle") }
                    .buttonStyle(XPinButton()).help("仅清空当前对比，保留原始记录和文件")
            }
        }
    }

    private var empty: some View {
        VStack(spacing: 15) {
            Image(systemName: "chart.xyaxis.line").font(.system(size: 39, weight: .medium))
                .foregroundStyle(XPin.brand).frame(width: 84, height: 84)
                .background(XPin.brand.opacity(0.09), in: RoundedRectangle(cornerRadius: 21))
            Text("选择记录开始分析").font(.system(size: 20, weight: .semibold))
            VStack(spacing: 6) {
                Text("勾选左侧的一条或多条记录，或将文件拖到这里。")
                Text(workspace.kind == .performance
                     ? "支持 XPin、性能狗 Excel 和带时间列的逐帧 CSV"
                     : "支持电量 CSV、POWER-Z 明细和带时间列的 Excel")
            }.foregroundStyle(XPin.muted).multilineTextAlignment(.center)
            Button { workspace.chooseFiles() } label: {
                Label("选择文件…", systemImage: "folder")
            }.buttonStyle(XPinButton(fill: XPin.brand)).padding(.top, 4)
        }.frame(maxWidth: .infinity, maxHeight: .infinity).padding(.bottom, 40)
    }

    private var rangeBar: some View {
        HStack(spacing: 10) {
            Button { editTime = true } label: {
                HStack(spacing: 6) {
                    Image(systemName: "clock")
                    Text("\(AnalysisFormat.clock(workspace.range.lowerBound, precision: 1)) – \(AnalysisFormat.clock(workspace.range.upperBound, precision: 1))")
                        .monospacedDigit().font(.callout.weight(.medium))
                    Image(systemName: "chevron.down").font(.caption)
                }.foregroundStyle(XPin.brand)
            }.buttonStyle(.plain).help("输入精确的起止用时")
                .popover(isPresented: $editTime, arrowEdge: .bottom) {
                    RangeEditor(workspace: workspace, presented: $editTime)
                }
            Spacer(minLength: 4)
            if workspace.chartVisible.count > 1 {
                Button("共同用时") {
                    workspace.zoom = nil
                    workspace.selection = 0...workspace.commonEnd
                }.disabled(workspace.commonEnd <= 0)
                    .help("截取至最短记录的结束时间，不补齐缺失数据")
            }
            Button {
                if let s = workspace.selection { workspace.zoom = s; workspace.selection = nil }
            } label: { Label("放大选区", systemImage: "plus.magnifyingglass") }
                .disabled(workspace.selection == nil)
            Button { workspace.resetRange() } label: { Label("全程", systemImage: "arrow.counterclockwise") }
                .disabled(!workspace.changedRange)
        }.buttonStyle(XPinButton()).disabled(workspace.end <= 0)
    }
}

private extension View {
    func analysisSurface() -> some View {
        padding(17).frame(maxWidth: .infinity, alignment: .leading)
            .background(XPin.surface, in: RoundedRectangle(cornerRadius: 15))
            .overlay(RoundedRectangle(cornerRadius: 15).strokeBorder(XPin.line, lineWidth: 1))
    }
}

private struct RangeEditor: View {
    @ObservedObject var workspace: AnalysisWorkspace
    @Binding var presented: Bool
    @AnalysisState private var start = ""
    @AnalysisState private var end = ""

    private var validRange: ClosedRange<Double>? {
        guard let a = AnalysisFormat.parseTime(start), let b = AnalysisFormat.parseTime(end),
              b <= workspace.end + 0.0005, a < min(b, workspace.end) else { return nil }
        return a...min(b, workspace.end)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            Text("统计区间").font(.headline)
            HStack {
                TextField("起点", text: $start)
                TextField("终点", text: $end)
            }.monospacedDigit().textFieldStyle(.roundedBorder)
            Text("输入秒数或 分:秒，最大 \(AnalysisFormat.clock(workspace.end, precision: 3))")
                .font(.caption).foregroundStyle(validRange == nil ? XPin.warning : XPin.muted)
            HStack {
                Spacer()
                Button("取消") { presented = false }.keyboardShortcut(.cancelAction)
                Button("应用") {
                    guard let range = validRange else { return }
                    workspace.zoom = nil
                    workspace.selection = range
                    presented = false
                }.keyboardShortcut(.defaultAction).disabled(validRange == nil)
            }
        }
        .padding(18).frame(width: 332)
        .onAppear {
            start = AnalysisFormat.clock(workspace.range.lowerBound, precision: 3)
            end = AnalysisFormat.clock(workspace.range.upperBound, precision: 3)
        }
    }
}
