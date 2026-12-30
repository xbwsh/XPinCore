import SwiftUI

private typealias CardState<T> = SwiftUI.State<T>

extension HistoryAction {
    var presentation: (title: String, icon: String, color: Color) {
        switch self {
        case .find, .check, .recheck, .rediscover:
            ("查找", "magnifyingglass", XPin.muted)
        case .connect, .reconnect:
            (rawValue, "link", XPin.brand)
        case .guide:
            (rawValue, "exclamationmark.circle", XPin.warning)
        case .busy:
            (rawValue, "hourglass", XPin.muted)
        }
    }
}

public struct HistoryCard: View {
    let peer: WirelessPeer
    let title: String
    let status: LinkAvailability
    let usbStatus: String?
    let blocked: Bool
    let perform: (HistoryAction) -> Void
    let forget: () -> Void

    public init(_ peer: WirelessPeer, among peers: [WirelessPeer] = [], status: LinkAvailability, usbStatus: String? = nil, blocked: Bool,
                perform: @escaping (HistoryAction) -> Void, forget: @escaping () -> Void) {
        self.peer = peer
        self.title = peer.cardName(among: peers)
        self.status = status
        self.usbStatus = usbStatus
        self.blocked = blocked
        self.perform = perform
        self.forget = forget
    }

    @CardState private var guiding = false

    public var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            DeviceCardTitle(title)
                .frame(maxWidth: .infinity, alignment: .leading)
                .help(title == peer.name || peer.platform.isPlaceholder(peer.name) ? title : title + " · " + peer.name)
            HStack(spacing: 4) {
                Text(peer.platform.rawValue + " ·").foregroundStyle(XPin.muted).fixedSize()
                Text(status == .offline ? usbStatus ?? status.rawValue : status.rawValue)
                    .minimumScaleFactor(0.9)
                    .foregroundStyle(status == .reachable || status == .usbReady ? XPin.brand : XPin.muted)
                    .help(status == .unverified ? "调试通道仍在列表中，但手机尚未返回设备标识。点击连接可重新核实。" : peer.connectionGuide)
                Spacer(minLength: 0)
                if status.action == .busy {
                    ProgressView().controlSize(.mini)
                        .frame(width: 52, height: 23)
                        .accessibilityLabel(status.rawValue + title)
                } else {
                    let action = status.action
                    let style = action.presentation
                    Button {
                        if action == .guide { guiding = true }
                        else { perform(action) }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: style.icon).frame(width: 12)
                            if status != .offline { Text(style.title) }
                        }
                        .fixedSize().padding(.horizontal, 7).frame(minWidth: status == .offline ? 24 : 52, minHeight: 23)
                        .background(style.color.opacity(0.12), in: RoundedRectangle(cornerRadius: 6))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).foregroundStyle(style.color)
                    .disabled(blocked)
                    .accessibilityLabel(style.title + title)
                    .help(style.title + " · " + title)
                }
                ForgetDeviceButton(peer, title: title, blocked: blocked || status.action == .busy, forget: forget)
            }
            .font(.system(size: 10, weight: .medium)).lineLimit(1)
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 10))
        .alert("请在手机上确认授权", isPresented: $guiding) {
            Button("取消", role: .cancel) {}
            Button("查找") { perform(.recheck) }
        } message: { Text(peer.connectionGuide) }
    }
}

public struct ForgetDeviceButton: View {
    private let peer: WirelessPeer
    private let title: String
    private let showsTitle: Bool
    private let blocked: Bool
    private let forget: () -> Void
    private let store = WirelessHistoryStore()
    @CardState private var allowed = false
    @CardState private var confirming = false
    @CardState private var denied = false

    public init(_ peer: WirelessPeer, title: String? = nil, blocked: Bool = false, showsTitle: Bool = false,
                forget: @escaping () -> Void) {
        self.peer = peer
        self.title = title ?? peer.cardTitle
        self.showsTitle = showsTitle
        self.blocked = blocked
        self.forget = forget
    }

    private func check() -> Bool {
        allowed = store.canForget(peer)
        if !allowed { denied = true }
        return allowed
    }

    public var body: some View {
        Button {
            if check() { confirming = true }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: allowed ? "trash" : "lock.fill").frame(width: 20, height: 23)
                if showsTitle { Text("忘记设备") }
            }
        }
        .buttonStyle(.plain).foregroundStyle(XPin.muted)
        .disabled(blocked || !allowed)
        .help(allowed ? "忘记设备" : "设备使用中，请先在性能版和充电版断开连接。")
        .accessibilityLabel(allowed ? "忘记\(title)" : "\(title) 已受保护，暂时无法忘记")
        .task(id: peer.id) {
            while !Task.isCancelled {
                allowed = store.canForget(peer)
                do { try await Task.sleep(for: .seconds(3)) } catch { return }
            }
        }
        .alert("忘记「\(title)」？", isPresented: $confirming) {
            Button("取消", role: .cancel) {}
            Button("忘记设备", role: .destructive) { if !blocked && check() { forget() } }
        } message: {
            Text("从两个应用中移除并隐藏，直到再次查找设备。仅断开本应用独占的空闲无线通道，保留共享连接、测试记录和系统配对。")
        }
        .alert("暂时无法忘记设备", isPresented: $denied) {
            Button("知道了", role: .cancel) {}
        } message: {
            Text("请先结束测试，并在性能版和充电版中断开这台设备。")
        }
    }
}

public enum LinkMethod: String {
    case pair = "配对码"
    case address = "输入地址"
}

public struct LinkPicker: View {
    @Binding var platform: DevicePlatform
    @Binding var method: LinkMethod
    let hasHDC: Bool
    let busy: Bool
    let showsPlatform: Bool
    let changed: () -> Void

    public init(platform: Binding<DevicePlatform>, method: Binding<LinkMethod>, hasHDC: Bool,
                busy: Bool, showsPlatform: Bool = true, changed: @escaping () -> Void) {
        _platform = platform
        _method = method
        self.hasHDC = hasHDC
        self.busy = busy
        self.showsPlatform = showsPlatform
        self.changed = changed
    }

    public var body: some View {
        if showsPlatform { platformPicker }
        Group {
            if platform == .android { methodPicker }
            else { harmonyHeader }
        }.frame(height: 26, alignment: .bottom)
    }

    private var platformPicker: some View {
        HStack {
            Text("设备平台").foregroundStyle(XPin.muted)
            Spacer()
            XPinSegments("设备平台", selection: $platform, options: [.android, .harmonyOS]) { $0.rawValue }
                .frame(width: 184)
                .disabled(busy)
                .onChange(of: platform) { _ in changed() }
        }
    }

    private var methodPicker: some View {
        HStack {
            Text("连接方式").foregroundStyle(XPin.muted)
            Spacer()
            Picker("连接方式", selection: $method) {
                Text(LinkMethod.pair.rawValue).tag(LinkMethod.pair)
                Text(LinkMethod.address.rawValue).tag(LinkMethod.address)
            }
            .labelsHidden().pickerStyle(.segmented)
            .disabled(busy)
            .onChange(of: method) { _ in changed() }
        }
    }

    private var harmonyHeader: some View {
        HStack(spacing: 6) {
            Label("无线调试", systemImage: "wifi").font(.system(size: 13, weight: .semibold))
            Spacer()
            Circle().fill(hasHDC ? XPin.brand : XPin.warning).frame(width: 6, height: 6)
            Text(hasHDC ? "HDC 可用" : "HDC 不可用").font(.caption).foregroundStyle(XPin.muted)
        }
        .padding(.bottom, 10)
        .background(alignment: .bottom) { Rectangle().fill(XPin.line).frame(height: 1) }
    }

}

public struct FindDevicesButton: View {
    let scanning: Bool
    let action: () -> Void
    public init(scanning: Bool, action: @escaping () -> Void) {
        self.scanning = scanning
        self.action = action
    }
    public var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Image(systemName: "arrow.triangle.2.circlepath")
                    .frame(width: 16, height: 16)
                    .opacity(scanning ? 0 : 1)
                    .overlay {
                        if scanning { ProgressView().controlSize(.small) }
                    }
                Text("查找设备")
                    .opacity(scanning ? 0 : 1)
                    .overlay {
                        if scanning { Text("查找中…") }
                    }
            }.frame(maxWidth: .infinity)
        }.buttonStyle(XPinButton()).accessibilityLabel("查找设备")
    }
}

public struct LinkMenuIcon: View {
    public static let height: CGFloat = 24
    public static let cornerRadius: CGFloat = 7
    let presented: Bool
    public init(presented: Bool) { self.presented = presented }
    public var body: some View {
        Image(systemName: "ellipsis")
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(presented ? XPin.brand : XPin.muted)
            .frame(width: 26, height: Self.height)
            .background(Color.primary.opacity(presented ? 0.11 : 0.05), in: RoundedRectangle(cornerRadius: Self.cornerRadius))
            .contentShape(Rectangle())
    }
}

public extension View {
    func connectionBadge() -> some View {
        font(.system(size: 11, weight: .medium))
            .lineLimit(1)
            .fixedSize()
            .frame(width: 62, height: 24)
            .foregroundStyle(XPin.brand)
            .background(XPin.brand.opacity(0.13), in: RoundedRectangle(cornerRadius: 7))
    }
}
