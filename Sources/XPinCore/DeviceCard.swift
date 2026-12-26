import SwiftUI

public protocol DeviceCardDevice: LinkDevice {
    var physicalID: String { get }
    var modelCode: String? { get }
}

public extension DeviceCardDevice {
    // Count visible phones, not transports, past records or previously seen devices.
    func cardName(among devices: [Self], displayName: String? = nil) -> String {
        let title = displayName ?? name
        let matches = devices.filter { other in
            guard platform == other.platform else { return false }
            if let code = modelCode, !code.isEmpty, let otherCode = other.modelCode, !otherCode.isEmpty {
                return code.caseInsensitiveCompare(otherCode) == .orderedSame
            }
            return name.caseInsensitiveCompare(other.name) == .orderedSame
        }
        let ids = Set(matches.map(\.physicalID))
        guard ids.count > 1 else { return title }
        // A Wi-Fi endpoint is not a hardware serial. Use an ordinal when identity is unknown.
        let ordinal = (ids.sorted().firstIndex(of: physicalID) ?? 0) + 1
        guard let serial = cardSerial else { return "\(title) #\(ordinal)" }
        let tail = String(serial.suffix(8))
        let collision = matches.contains { $0.physicalID != physicalID && $0.cardSerial?.suffix(8) == tail[...] }
        return "\(title) · \(tail)" + (collision ? " #\(ordinal)" : "")
    }

    private var cardSerial: String? {
        if platform == .iPhone { return id.hasPrefix("wifi:") ? String(id.dropFirst(5)) : id }
        if let serial = hardwareSerial, !serial.isEmpty, serial.lowercased() != "unknown" { return serial }
        return isWireless ? nil : id
    }
}

public struct DeviceCardTitle: View {
    private let name: String
    private let selected: Bool
    public init(_ name: String, selected: Bool = false) {
        self.name = name
        self.selected = selected
    }

    public var body: some View {
        Text(name).font(.system(size: 13, weight: .semibold))
            .foregroundStyle(selected ? XPin.brand : Color.primary)
            .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
    }
}

public struct DeviceLinkLabel: View {
    private let platform: DevicePlatform
    private let wireless: Bool
    public init(_ device: some LinkDevice) {
        platform = device.platform
        wireless = device.isWireless
    }

    public var body: some View {
        HStack(spacing: 4) {
            Text(platform.rawValue)
            Image(systemName: wireless ? "wifi" : "cable.connector")
            Text(wireless ? "Wi-Fi" : "USB")
        }.font(.system(size: 11)).foregroundStyle(XPin.muted)
            .lineLimit(1).minimumScaleFactor(0.85)
    }
}

public enum DeviceCardAction: String {
    case wired = "有线连接"
    case wireless = "无线连接"
    case switchToWireless = "转无线"

    public init(wireless: Bool, requiresWiFi: Bool) {
        self = wireless ? .wireless : requiresWiFi ? .switchToWireless : .wired
    }
}

public struct PendingDeviceCard<Device: DeviceCardDevice, Menu: View>: View {
    private let device: Device
    private let name: String
    private let action: DeviceCardAction
    private let otherStatus: String?
    private let disconnecting: Bool
    private let connect: () -> Void
    private let menu: Menu

    public init(_ device: Device, among devices: [Device], requiresWiFi: Bool,
                otherStatus: String? = nil, disconnecting: Bool = false, connect: @escaping () -> Void, @ViewBuilder menu: () -> Menu) {
        self.device = device
        name = device.cardName(among: devices)
        action = DeviceCardAction(wireless: device.isWireless, requiresWiFi: requiresWiFi)
        self.otherStatus = otherStatus
        self.disconnecting = disconnecting
        self.connect = connect
        self.menu = menu()
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            DeviceCardTitle(name)
            LocalConnectionNotice(otherStatus, device.physicalID)
            HStack(spacing: 5) {
                DeviceLinkLabel(device)
                Spacer(minLength: 0)
                if disconnecting {
                    ProgressView().controlSize(.mini)
                    Text("正在断开")
                } else {
                    if device.state == "device" {
                        Button(action: connect) {
                            Text(action.rawValue).connectionBadge().contentShape(Rectangle())
                        }.accessibilityLabel("\(action.rawValue) · \(name)")
                    } else {
                        Text(device.state == "unauthorized" ? "待授权" : "离线").foregroundStyle(XPin.warning)
                    }
                    menu
                }
            }.font(.system(size: 11)).foregroundStyle(XPin.muted).frame(height: 24)
        }.buttonStyle(.plain).padding(.horizontal, 11).padding(.vertical, 7)
            .frame(minHeight: 58).sidebarHighlight()
    }
}

public struct LocalConnectionNotice: View {
    let status: String?
    let id: String
    public init(_ status: String?, _ id: String) {
        self.status = status
        self.id = id
    }

    public var body: some View {
        if let status { Text(status).font(.caption).foregroundStyle(XPin.brand) }
        else { CaptureNotice(id) }
    }
}
