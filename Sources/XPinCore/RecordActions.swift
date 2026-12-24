import SwiftUI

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
            action("删除记录", icon: "trash", color: XPin.danger, perform: delete)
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
