import AppKit
import SwiftUI
private typealias DiagnosticState<T> = SwiftUI.State<T>

public struct ConnectionDiagnosticsButton: View {
    let empty: Bool
    let snapshot: @MainActor () -> ConnectionDiagnostics
    @DiagnosticState private var presented = false

    public init(empty: Bool, snapshot: @escaping @MainActor () -> ConnectionDiagnostics) {
        self.empty = empty
        self.snapshot = snapshot
    }

    public var body: some View {
        Button { presented = true } label: {
            Label("诊断", systemImage: "stethoscope")
                .font(.caption).foregroundStyle(XPin.muted)
                .frame(height: 24).fixedSize()
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("设备连接诊断")
        .help(empty ? "未找到设备，点击检查连接" : "设备连接诊断")
        .sheet(isPresented: $presented) { DiagnosticsPanel(snapshot: snapshot) }
    }
}

private struct DiagnosticsPanel: View {
    let snapshot: @MainActor () -> ConnectionDiagnostics
    @Environment(\.dismiss) private var dismiss
    @DiagnosticState private var sections: [DiagnosticSection] = []
    @DiagnosticState private var expanded: Set<DiagnosticSection.Category> = []
    private var issues: [DiagnosticRow] { sections.flatMap(\.issues) }
    @DiagnosticState private var generation = 0
    @DiagnosticState private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("设备连接诊断", systemImage: "stethoscope").font(.title2.bold())
                Spacer()
                if !sections.isEmpty {
                    if issues.isEmpty {
                        Label("未发现异常", systemImage: "checkmark.circle.fill").foregroundStyle(XPin.brand)
                    } else {
                        let errors = issues.filter { $0.level == .error }.count
                        Text("\(errors) 项异常 · \(issues.count - errors) 项提醒")
                            .foregroundStyle(errors > 0 ? XPin.danger : XPin.warning)
                    }
                }
            }
            Text("只读检测，不重启服务或断开设备。授权和列表来自最近一次查找。")
                .foregroundStyle(XPin.muted)
            if sections.isEmpty {
                ProgressView("正在检查 USB、调试服务和局域网…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                GeometryReader { area in
                    // Keep cards aligned with the header under both macOS scrollbar styles.
                    ScrollView(.vertical) {
                        VStack(spacing: 10) {
                            ForEach(sections) { section in
                                category(section)
                            }
                        }
                        .padding(1)
                        .padding(.trailing, 5)
                        .frame(width: area.size.width)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(.trailing, -18)
                }
            }
            Text("复制的报告不含设备标识、网络地址、进程名、PID 或文件路径。").font(.caption).foregroundStyle(XPin.muted)
            HStack {
                Button("系统设置") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security") {
                        NSWorkspace.shared.open(url)
                    }
                }.help("打开隐私与安全性，检查本地网络和配件许可")
                Spacer()
                Button(copied ? "已复制" : "复制诊断报告") {
                    let board = NSPasteboard.general
                    board.clearContents()
                    let header = "设备连接诊断\n" + VersionInfo.current.report
                    copied = board.setString(([header] + sections.map(\.report)).joined(separator: "\n"), forType: .string)
                }.disabled(sections.isEmpty)
                Button("重新检测") { sections = []; copied = false; generation += 1 }.disabled(sections.isEmpty)
                Button("关闭") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(22).frame(width: 580, height: 548).xpinPanelSurface(fallback: XPin.background)
        .task(id: generation) {
            let result = await snapshot().run()
            guard !Task.isCancelled else { return }
            expanded.formUnion(result.filter { $0.priority > 0 }.map(\.id))
            sections = result
        }
    }

    private func category(_ section: DiagnosticSection) -> some View {
        let open = expanded.contains(section.id)
        let color = section.priority == 2 ? XPin.danger : (section.priority == 1 ? XPin.warning : XPin.brand)
        let icons: [DiagnosticSection.Category: String] = [
            .system: "laptopcomputer", .android: "smartphone", .iPhone: "iphone", .harmony: "circle.circle"
        ]
        return VStack(spacing: 0) {
            Button {
                if open { expanded.remove(section.id) } else { expanded.insert(section.id) }
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: icons[section.id] ?? "smartphone").font(.title3)
                        .foregroundStyle(color).frame(width: 36, height: 36)
                        .background(color.opacity(0.09), in: RoundedRectangle(cornerRadius: 10))
                    VStack(alignment: .leading, spacing: 5) {
                        Text(section.id.rawValue).font(.headline)
                        Text(section.summary).font(.callout.monospacedDigit()).foregroundStyle(XPin.muted)
                    }
                    Spacer()
                    if section.priority > 0 {
                        Text("\(section.issues.count) 项需关注").font(.callout).foregroundStyle(color)
                    }
                    Image(systemName: open ? "chevron.down" : "chevron.right")
                        .font(.caption.bold()).foregroundStyle(XPin.muted).frame(width: 14)
                }.padding(.vertical, 15).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(open ? "已展开" : "已收起")
            if open {
                let ordered = section.issues + section.rows.filter { $0.level == .info || $0.level == .ok }
                ForEach(ordered.indices, id: \.self) { index in
                    Divider()
                    entry(ordered[index])
                }.padding(.leading, 8)
            }
        }
        .padding(.horizontal, 16)
        .background(XPin.surface, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(section.priority > 0 ? color.opacity(0.4) : XPin.line))
    }

    private func entry(_ row: DiagnosticRow) -> some View {
        let style: (String, Color)
        switch row.level {
        case .info: style = ("info.circle", XPin.blue)
        case .ok: style = ("checkmark.circle.fill", XPin.brand)
        case .warning: style = ("exclamationmark.triangle.fill", XPin.warning)
        case .error: style = ("xmark.circle.fill", XPin.danger)
        }
        return HStack(alignment: .top, spacing: 10) {
            Image(systemName: style.0).foregroundStyle(style.1).frame(width: 18).accessibilityLabel(row.level.rawValue)
            VStack(alignment: .leading, spacing: 4) {
                Text(row.title).fontWeight(.medium)
                Text(row.detail).foregroundStyle(XPin.muted)
                if !row.localOnly.isEmpty {
                    DisclosureGroup("本机详情") {
                        Text(row.localOnly).font(.caption.monospaced()).foregroundStyle(XPin.muted)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }.font(.caption).id(row.title)
                }
            }.textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }.padding(.vertical, 10)
    }
}
