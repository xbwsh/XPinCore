import SwiftUI
private typealias RecordRowState<T> = SwiftUI.State<T>

public extension View {
    // Attach to the persistent row, since the trash button disappears on hover exit.
    func recordDeletionPopover(pending: Binding<UUID?>, id: UUID, edge: Edge = .trailing,
                               title: String, detail: String, date: Date, status: SidebarExport,
                               consequence: String, enabled: Bool, delete: @escaping (UUID) -> Void) -> some View {
        let showing = Binding<Bool>(
            get: { pending.wrappedValue == id },
            set: { if !$0 && pending.wrappedValue == id { pending.wrappedValue = nil } }
        )
        return popover(isPresented: showing, arrowEdge: edge) {
            RecordDeletionPanel(title: title, detail: detail, date: date, status: status,
                                consequence: consequence, enabled: enabled,
                                cancel: { showing.wrappedValue = false }) {
                guard enabled, showing.wrappedValue else { return }
                showing.wrappedValue = false
                delete(id)
            }
        }
    }
}

struct RecordDeletionPanel: View {
    let title, detail: String
    let date: Date
    let status: SidebarExport
    let consequence: String
    let enabled: Bool
    let cancel, delete: () -> Void

    private var warning: String? {
        switch status {
        case .pending: "这份记录尚未导出"
        case .modified: "最新修改尚未导出"
        case .partial: "部分设备的数据尚未导出"
        case .unknown: "无法确认是否已导出"
        case .exporting: "正在导出，请稍候"
        case .exported: nil
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "trash").foregroundStyle(XPin.danger)
                Text("删除测试记录？").font(.system(size: 15, weight: .semibold))
                Spacer()
                Button(action: cancel) {
                    Image(systemName: "xmark").frame(width: 22, height: 22).contentShape(Rectangle())
                }.buttonStyle(.plain).foregroundStyle(XPin.muted).accessibilityLabel("关闭删除确认")
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline).lineLimit(2).truncationMode(.middle).help(title)
                Text(detail).lineLimit(2).help(detail)
                Text(date.formatted()).monospacedDigit()
            }
            .font(.callout).foregroundStyle(XPin.muted)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12).background(XPin.background, in: RoundedRectangle(cornerRadius: 8))
            if let warning {
                Label(warning, systemImage: "exclamationmark.triangle").foregroundStyle(XPin.warning)
            }
            Text(consequence + "已导出的文件不受影响。")
                .foregroundStyle(XPin.muted).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                Button(action: cancel) { Text("取消").frame(maxWidth: .infinity) }
                    .buttonStyle(XPinButton()).keyboardShortcut(.cancelAction)
                Button(role: .destructive, action: delete) { Text("永久删除").frame(maxWidth: .infinity) }
                    .buttonStyle(XPinButton(fill: XPin.danger)).disabled(!enabled)
            }
        }
        .padding(18).frame(width: 328).xpinPanelSurface()
    }
}

/// Sibling buttons to the row selector so their clicks never change selection.
public struct RecordActions: View {
    let format: String
    let context: String
    let canExport: Bool
    let export: () -> Void
    let delete: () -> Void

    public init(format: String, context: String, canExport: Bool,
                export: @escaping () -> Void, delete: @escaping () -> Void) {
        self.format = format
        self.context = context
        self.canExport = canExport
        self.export = export
        self.delete = delete
    }

    public var body: some View {
        HStack(spacing: 3) {
            action("导出 \(format)", icon: "square.and.arrow.up", color: XPin.brand, perform: export)
                .disabled(!canExport)
            action("删除记录", icon: "trash", color: XPin.muted, perform: delete)
        }
        .buttonStyle(.plain)
    }

    private func action(_ label: String, icon: String, color: Color, perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            Image(systemName: icon).font(.system(size: 13, weight: .medium))
                .foregroundStyle(color).frame(width: 23, height: 28).contentShape(Rectangle())
        }
        .help(label + " · " + context)
        .accessibilityLabel(label).accessibilityHint(context)
    }
}

public struct SidebarRecordRow<Actions: View>: View {
    private let title, subtitle, duration: String
    private let date: Date
    private let status: SidebarExport
    private let selected: Bool
    private let select: () -> Void
    private let loading: Bool
    private let actions: () -> Actions
    @RecordRowState private var hovered = false
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver

    public init(title: String, subtitle: String, duration: String, date: Date, status: SidebarExport,
                selected: Bool, loading: Bool = false, select: @escaping () -> Void,
                @ViewBuilder actions: @escaping () -> Actions) {
        self.title = title
        self.subtitle = subtitle
        self.duration = duration
        self.date = date
        self.status = status
        self.selected = selected
        self.select = select
        self.loading = loading
        self.actions = actions
    }

    public var body: some View {
        let showActions = hovered || selected || voiceOver
        ZStack(alignment: .bottomTrailing) {
            Button(action: select) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 4) {
                        Text(title).font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(selected ? XPin.brand : Color.primary)
                            .lineLimit(1).truncationMode(.middle)
                        if loading {
                            ProgressView().controlSize(.mini).accessibilityLabel("正在载入记录")
                        } else {
                            marker
                        }
                        Spacer(minLength: 0)
                        HStack(spacing: 3) {
                            Image(systemName: "stopwatch").font(.system(size: 10))
                            Text(duration).font(.system(size: 11, weight: .medium)).monospacedDigit()
                        }.fixedSize().accessibilityElement(children: .ignore).accessibilityLabel("时长 " + duration)
                    }
                    HStack(spacing: 5) {
                        Text(date, format: .dateTime.hour().minute()).monospacedDigit().fixedSize()
                        Text("·")
                        Text(subtitle).lineLimit(1).truncationMode(.middle)
                    }
                    .frame(height: 18).padding(.trailing, showActions ? 54 : 0)
                }
                .font(.caption).foregroundStyle(XPin.muted)
                .frame(maxWidth: .infinity, minHeight: 51, alignment: .leading)
                .contentShape(Rectangle())
            }.buttonStyle(.plain)
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityValue(status.rawValue)
            .help("\(title) · \(subtitle) · \(date.formatted()) · \(status.rawValue)")
            if showActions { actions().padding(.bottom, 3) }
        }
        .padding(.horizontal, 9)
        .background(selected ? XPin.brand.opacity(0.11) : Color.primary.opacity(hovered ? 0.05 : 0),
                    in: RoundedRectangle(cornerRadius: 9))
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
    }

    private var marker: some View {
        Group {
            switch status {
            case .exported: Image(systemName: "checkmark.circle").foregroundStyle(XPin.muted)
            case .exporting: ProgressView().controlSize(.mini)
            case .unknown: Image(systemName: "questionmark.circle").foregroundStyle(XPin.muted)
            case .partial, .modified: Image(systemName: "circle.lefthalf.filled").foregroundStyle(XPin.warning)
            case .pending: EmptyView()
            }
        }.font(.caption2).help(status.rawValue).accessibilityLabel(status.rawValue)
    }
}
