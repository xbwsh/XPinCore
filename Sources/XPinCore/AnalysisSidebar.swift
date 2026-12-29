import AppKit
import SwiftUI
import UniformTypeIdentifiers

typealias AnalysisState<T> = SwiftUI.State<T>

enum AnalysisFormat {
    static func clock(_ time: Double, precision: Int = 0) -> String {
        guard AnalysisRun.validTime(time) else { return "—" }
        let scale = precision == 0 ? 1 : precision == 1 ? 10 : precision == 2 ? 100 : 1000
        let ticks = Int((time * Double(scale)).rounded())
        let s = ticks / scale
        let text = s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) :
                                String(format: "%02d:%02d", s / 60, s % 60)
        return precision == 0 ? text : text + String(format: ".%0*d", precision, ticks % scale)
    }

    static func value(_ number: Double?, _ digits: Int = 2) -> String {
        guard let number, number.isFinite else { return "—" }
        return String(format: "%.*f", digits, number)
    }

    static func parseTime(_ input: String) -> Double? {
        let parts = input.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "：", with: ":").split(separator: ":", omittingEmptySubsequences: false)
        guard (1...3).contains(parts.count) else { return nil }
        var time = 0.0
        for (i, p) in parts.enumerated() {
            guard let n = Double(p), n.isFinite, n >= 0, i == 0 || n < 60,
                  i == parts.count - 1 || n == n.rounded(.down) else { return nil }
            time = time * 60 + n
        }
        return AnalysisRun.validTime(time) ? time : nil
    }
}

extension AnalysisItem {
    var tint: Color {
        // Keep a trace's color when another device is removed or hidden.
        let colors: [Color] = [XPin.brand, .orange, .purple, .pink, .indigo, .brown, .cyan, .green]
        if color < colors.count { return colors[color] }
        return Color(hue: (Double(color) * 0.618034).truncatingRemainder(dividingBy: 1), saturation: 0.72, brightness: 0.78)
    }
}

extension AnalysisWorkspace {
    func chooseFiles() {
        let panel = NSOpenPanel()
        panel.title = kind == .performance ? "导入性能记录" : "导入充电记录"
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowedContentTypes = ["xlsx", "csv", "tsv"].compactMap { UTType(filenameExtension: $0) }
        panel.prompt = "加入对比"
        if let window = NSApp.keyWindow {
            panel.beginSheetModal(for: window) { [weak self] result in
                if result == .OK { self?.importFiles(panel.urls) }
            }
        } else {
            panel.begin { [weak self] result in
                if result == .OK { self?.importFiles(panel.urls) }
            }
        }
    }
}

public struct AnalysisSidebar: View {
    @ObservedObject var workspace: AnalysisWorkspace
    let records: [AnalysisRecord]
    @AnalysisState private var query = ""

    public init(_ workspace: AnalysisWorkspace, records: [AnalysisRecord]) {
        self.workspace = workspace
        self.records = records
    }

    public var body: some View {
        let files = (workspace.items.map(\.source) + workspace.pending).compactMap { source -> URL? in
            if case .file(let url) = source { return url }
            return nil
        }
        let filtered = records.filter {
            query.isEmpty || ($0.name + " " + $0.subtitle + " " + $0.date.formatted(date: .numeric, time: .omitted))
                .localizedCaseInsensitiveContains(query)
        }
        VStack(spacing: 10) {
            Button { workspace.chooseFiles() } label: {
                Label("导入 Excel / CSV", systemImage: "square.and.arrow.down")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(XPinButton()).padding(.horizontal, 2)
            .keyboardShortcut("o", modifiers: .command)
            XPinSearchField("搜索本地记录", text: $query).padding(.horizontal, 2)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 5) {
                    if !files.isEmpty {
                        section("外部文件", files.count)
                        ForEach(files, id: \.self) { url in
                            HStack(spacing: 7) {
                                indicator(.file(url))
                                Text(url.lastPathComponent).font(.callout).lineLimit(2).truncationMode(.middle)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                Button { workspace.remove(.file(url)) } label: {
                                    Image(systemName: "xmark.circle.fill").foregroundStyle(XPin.muted)
                                }.buttonStyle(.plain).help("移出对比，保留原文件")
                            }
                            .padding(9).background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 9))
                            .help(url.lastPathComponent)
                        }
                        Divider().padding(.vertical, 5)
                    }
                    section("本地记录", filtered.count)
                    if filtered.isEmpty {
                        Text(query.isEmpty ? "暂无已结束的记录" : "没有匹配的记录")
                            .foregroundStyle(XPin.muted).padding(10)
                    }
                    ForEach(filtered) { record in history(record) }
                }.padding(.horizontal, 2).padding(.bottom, 6)
            }
            .scrollIndicators(.never)
        }
        .onAppear { workspace.reconcile(records) }
        .onChange(of: records.map(\.source)) { _ in workspace.reconcile(records) }
    }

    private func section(_ title: String, _ count: Int) -> some View {
        HStack(spacing: 6) {
            Text(title)
            Text("\(count)").monospacedDigit()
            Spacer()
            if title == "本地记录" { Text("可多选").font(.caption) }
        }.font(.callout.weight(.medium)).foregroundStyle(XPin.muted).padding(.horizontal, 7).padding(.vertical, 4)
    }

    @ViewBuilder private func indicator(_ key: AnalysisItem.Source) -> some View {
        if workspace.pending.contains(key) { ProgressView().controlSize(.mini).frame(width: 16) }
        else if let item = workspace.items.first(where: { $0.source == key }) {
            Image(systemName: "checkmark.circle.fill").foregroundStyle(item.tint).frame(width: 16)
        } else { Image(systemName: "circle").foregroundStyle(XPin.muted.opacity(0.65)).frame(width: 16) }
    }

    private func history(_ record: AnalysisRecord) -> some View {
        let chosen = workspace.contains(record.source)
        return Button { workspace.toggle(record) } label: {
            HStack(alignment: .top, spacing: 7) {
                indicator(record.source).padding(.top, 1)
                VStack(alignment: .leading, spacing: 5) {
                    Text(record.name).font(.system(size: 13, weight: .semibold)).lineLimit(2)
                    Text(record.subtitle).font(.caption).lineLimit(1).foregroundStyle(XPin.muted)
                    HStack(spacing: 4) {
                        Text(record.date.formatted(.dateTime.month().day().hour().minute())).lineLimit(1)
                        Spacer(minLength: 0)
                        Text(AnalysisFormat.clock(record.duration))
                    }.font(.caption).monospacedDigit().foregroundStyle(XPin.muted)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(10)
            .background(chosen ? XPin.brand.opacity(0.09) : Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 10))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(chosen ? .isSelected : [])
        .help("\(record.name) · \(record.subtitle) · \(record.date.formatted())")
    }
}
