import AppKit
import SwiftUI

struct VersionInfo: Sendable {
    let name: String
    let appVersion: String
    let appRevision: String?
    let development: Bool
    var channel: String { development ? "开发版" : "正式版" }
    var updateBlockReason: String? {
        development ? "开发版通过本机源码更新，不安装正式版更新包。" : nil
    }
    let coreVersion: String
    let revision: String

    static let current: VersionInfo = {
        let bundle = Bundle.main
        let metadata = bundle.url(forResource: "XPinCoreVersion", withExtension: "plist")
            .flatMap { try? Data(contentsOf: $0) }
            .flatMap { try? PropertyListDecoder().decode([String: String].self, from: $0) }
        return VersionInfo(info: bundle.infoDictionary ?? [:], core: metadata ?? [:])
    }()

    init(info: [String: Any], core: [String: String]) {
        name = info["CFBundleDisplayName"] as? String ?? info["CFBundleName"] as? String ?? "XPin"
        // Xcode and ad hoc builds without an explicit release stamp stay local.
        development = info["XPinBuildChannel"] as? String != "release"
        appRevision = (info["XPinSourceRevision"] as? String).map {
            String($0.prefix(10)) + ($0.hasSuffix("-dirty") ? "（含本地修改）" : "")
        }
        let version = info["CFBundleShortVersionString"] as? String ?? ""
        appVersion = version.isEmpty ? "dev" : version + (development ? "-dev" : "")
        coreVersion = core["Version"] ?? "未知"
        revision = core["Revision"] ?? "未知"
    }

    var report: String {
        let source = appRevision.map { " · " + $0 } ?? ""
        return """
        \(name) v\(appVersion)（\(channel)）\(source)
        XPinCore \(coreVersion) · \(revision)
        macOS \(ProcessInfo.processInfo.operatingSystemVersionString)
        """
    }
}

private typealias VersionState<T> = SwiftUI.State<T>

public struct SidebarSettings: View {
    @AppStorage("appAppearance") private var appearance = XPinAppearance.system
    private let info = VersionInfo.current
    private let checking: Bool
    private let check: () -> Void
    @VersionState private var presented = false
    @VersionState private var copied = false

    public init(checking: Bool, check: @escaping () -> Void) {
        self.checking = checking
        self.check = check
    }

    public var body: some View {
        Button {
            copied = false
            presented = true
        } label: {
            Label("设置", systemImage: "gearshape").font(.caption).foregroundStyle(XPin.muted)
                .frame(height: 24).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("外观、应用和 XPinCore 版本")
        .popover(isPresented: $presented, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("设置").font(.headline)
                    Spacer()
                    Text(info.name).font(.callout).foregroundStyle(XPin.muted)
                }
                Picker("外观", selection: $appearance) {
                    ForEach(XPinAppearance.allCases) { mode in
                        Label(mode.label, systemImage: mode.icon).tag(mode)
                    }
                }.tint(XPin.brand)
                Divider()
                Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 9) {
                    detail("应用版本", "v" + info.appVersion)
                    if info.development, let revision = info.appRevision {
                        detail("应用提交", revision)
                    }
                    detail("XPinCore", info.coreVersion)
                    detail("核心提交", info.revision)
                    detail("更新渠道", info.channel)
                }.textSelection(.enabled)
                Divider()
                Label(info.updateBlockReason ?? "XPinCore 随本应用一起更新", systemImage: "info.circle")
                    .font(.callout).foregroundStyle(XPin.muted)
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button(copied ? "已复制" : "复制版本信息") {
                        let board = NSPasteboard.general
                        board.clearContents()
                        copied = board.setString(info.report, forType: .string)
                    }
                    Spacer()
                    if info.development {
                        Button("完成") { presented = false }.xpinPrimaryAction()
                    } else {
                        Button("检查更新") {
                            presented = false
                            check()
                        }.disabled(checking).xpinPrimaryAction()
                    }
                }
            }
            .padding(18).frame(width: 318)
        }
    }

    private func detail(_ label: String, _ value: String) -> some View {
        GridRow {
            Text(label).foregroundStyle(XPin.muted)
            Text(value).monospacedDigit()
        }
    }
}
