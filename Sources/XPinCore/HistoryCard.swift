import SwiftUI

private typealias CardState<T> = SwiftUI.State<T>

public struct HistoryCard: View {
    let peer: WirelessPeer
    let status: LinkAvailability
    let blocked: Bool
    let reconnect: () -> Void
    let forget: () -> Void
    @CardState private var confirming = false

    public init(_ peer: WirelessPeer, status: LinkAvailability, blocked: Bool,
                reconnect: @escaping () -> Void, forget: @escaping () -> Void) {
        self.peer = peer
        self.status = status
        self.blocked = blocked
        self.reconnect = reconnect
        self.forget = forget
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(peer.name)
                .font(.system(size: 13, weight: .semibold))
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 5) {
                Text(peer.platform.rawValue).foregroundStyle(XPin.muted)
                if status == .checking || status == .connecting {
                    ProgressView().controlSize(.mini)
                }
                Text(status.rawValue)
                    .foregroundStyle(status == .reachable || status == .usbReady ? XPin.brand : XPin.muted)
                    .help(status == .usbReady ? "点击重连将通过 USB 核实手机的 Wi-Fi 地址，不会重启调试服务。" : "仅表示上次检测的调试端口能否访问。暂不可达也可能是换网、休眠或未开启无线调试。")
                Spacer(minLength: 0)
                Button("重连") { reconnect() }
                    .buttonStyle(.plain).foregroundStyle(XPin.brand)
                    .padding(.horizontal, 7).frame(height: 23)
                    .background(XPin.brand.opacity(0.12), in: RoundedRectangle(cornerRadius: 6))
                    .disabled(blocked)
                    .accessibilityLabel("重连\(peer.name)")
                Button { confirming = true } label: {
                    Image(systemName: "trash").frame(width: 20, height: 23)
                }
                .buttonStyle(.plain).foregroundStyle(XPin.muted)
                .disabled(blocked)
                .help("忘记设备").accessibilityLabel("忘记\(peer.name)")
            }
            .font(.system(size: 10, weight: .medium)).lineLimit(1)
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 10))
        .alert("忘记「\(peer.name)」？", isPresented: $confirming) {
            Button("取消", role: .cancel) {}
            Button("忘记设备", role: .destructive) { forget() }
        } message: {
            Text("从两个应用的历史设备中移除，当前连接不受影响，保留测试记录和系统配对。")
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
    let changed: () -> Void

    public init(platform: Binding<DevicePlatform>, method: Binding<LinkMethod>, hasHDC: Bool,
                busy: Bool, changed: @escaping () -> Void) {
        _platform = platform
        _method = method
        self.hasHDC = hasHDC
        self.busy = busy
        self.changed = changed
    }

    public var body: some View {
        platformPicker
        Group {
            if platform == .android { methodPicker }
            else { harmonyHeader }
        }.frame(height: 26, alignment: .bottom)
    }

    private var platformPicker: some View {
        HStack(spacing: 4) {
            ForEach([DevicePlatform.android, .harmonyOS]) { item in
                let selected = platform == item
                Button {
                    if !selected { platform = item; changed() }
                } label: {
                    Text(item.rawValue)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(selected ? XPin.brand : XPin.muted)
                        .frame(maxWidth: .infinity).frame(height: 32)
                        .background(selected ? XPin.brand.opacity(0.14) : .clear, in: RoundedRectangle(cornerRadius: 7))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(4)
        .background(XPin.background, in: RoundedRectangle(cornerRadius: 10))
        .disabled(busy)
    }

    private var methodPicker: some View {
        let methods: [LinkMethod] = [.pair, .address]
        return HStack(spacing: 0) {
            ForEach(methods, id: \.self) { item in
                let selected = method == item
                Button {
                    method = item
                    changed()
                } label: {
                    Text(item.rawValue)
                        .font(.system(size: 13, weight: selected ? .semibold : .regular))
                        .foregroundStyle(selected ? Color.primary : XPin.muted)
                        .padding(.bottom, 10)
                        .frame(maxWidth: .infinity)
                        .contentShape(Rectangle())
                        .overlay(alignment: .bottom) {
                            Capsule().fill(selected ? XPin.brand : .clear).frame(width: 40, height: 2)
                        }
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .background(alignment: .bottom) { Rectangle().fill(XPin.line).frame(height: 1) }
        .disabled(busy)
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
                if scanning { ProgressView().controlSize(.small) }
                else { Image(systemName: "arrow.triangle.2.circlepath") }
                Text(scanning ? "查找中…" : "查找设备")
            }.frame(maxWidth: .infinity)
        }.buttonStyle(XPinButton()).accessibilityLabel("查找设备")
    }
}

public struct LinkMenuIcon: View {
    let presented: Bool
    public init(presented: Bool) { self.presented = presented }
    public var body: some View {
        Image(systemName: "ellipsis")
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(presented ? XPin.brand : XPin.muted)
            .frame(width: 26, height: 24)
            .background(Color.primary.opacity(presented ? 0.11 : 0.05), in: RoundedRectangle(cornerRadius: 7))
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
