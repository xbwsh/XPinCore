import Foundation

enum AppleModel {
    static func code(_ value: String?) -> String? {
        guard let value, value.hasPrefix("iPhone") || value.hasPrefix("iPad") else { return nil }
        let parts = value.dropFirst(value.hasPrefix("iPhone") ? 6 : 4).split(separator: ",", omittingEmptySubsequences: false)
        guard parts.count == 2, parts.allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) } }) else { return nil }
        return value
    }

    // Use the Mac's own model catalog. Older systems may only know the ProductType.
    static let names: [String: String] = {
        let url = URL(fileURLWithPath: "/System/Library/CoreServices/CoreTypes.bundle/Contents/Library/MobileDevices.bundle/Contents/Info.plist")
        guard let data = try? Data(contentsOf: url),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let types = plist["UTExportedTypeDeclarations"] as? [[String: Any]] else { return [:] }
        var labels: [String: Set<String>] = [:]
        for type in types {
            guard let name = type["UTTypeDescription"] as? String, !DevicePlatform.iPhone.isPlaceholder(name),
                  let tags = type["UTTypeTagSpecification"] as? [String: Any],
                  let models = tags["com.apple.device-model-code"] else { continue }
            let codes = models as? [String] ?? [models as? String ?? ""]
            for key in codes.compactMap(code) { labels[key, default: []].insert(name) }
        }
        return labels.compactMapValues { $0.count == 1 ? $0.first : nil }
    }()

    // Legacy ChargeTest stores ProductType by full UDID. Never match on a suffix
    // or read a personal device name from a forgotten connection.
    static func cachedCode(_ serial: String, defaults: UserDefaults? = UserDefaults(suiteName: "com.xpin.chargetest")) -> String? {
        code(defaults?.string(forKey: "iosInfo.model." + serial))
    }
}

extension DevicePlatform {
    func isPlaceholder(_ value: String) -> Bool {
        let text = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if text.isEmpty || text == "unknown" || text == rawValue.lowercased() { return true }
        switch self {
        case .iPhone: return text == "ipad" || text == "ios" || text.hasPrefix("ios 设备")
        case .harmonyOS: return text == "harmonyos"
        case .android: return text == "android phone" || text == "android device"
        }
    }

    func cardTitle(_ name: String, modelCode: String?) -> String {
        if self == .iPhone, let code = AppleModel.code(modelCode) ?? AppleModel.code(name) {
            if let product = AppleModel.names[code] { return product }
            if isPlaceholder(name) { return code }
        }
        if isPlaceholder(name) {
            if let modelCode, !isPlaceholder(modelCode) { return modelCode }
            if self != .android { return rawValue + "（机型待识别）" }
        }
        return name
    }
}

/// Apply labels only after matching a device identifier. This does not promote a
/// listed address to a verified device or change the transport used for a command.
public protocol NamedDevice: DeviceCardDevice {
    var model: String? { get set }
    var modelCode: String? { get set }
    var appleName: String? { get set }
}

public extension NamedDevice {
    func withSavedName(in history: [WirelessPeer], aliases: [Self] = []) -> Self {
        guard let id = ConnectionHistory.sidebarIdentity(self) else { return self }
        var copy = self
        if platform == .iPhone, AppleModel.code(modelCode) == nil {
            let peer = history.first { $0.id == id }
            let serial = self.id.hasPrefix("wifi:") ? String(self.id.dropFirst(5)) : self.id
            // A mux listing may have returned ProductType over USB only.
            let sibling = aliases.first {
                $0.state == "device" && ConnectionHistory.sidebarIdentity($0) == id && AppleModel.code($0.modelCode) != nil
            }
            let current = AppleModel.code(name) ?? sibling?.modelCode
            let previous = AppleModel.code(peer?.modelCode) ?? AppleModel.code(peer?.name)
            copy.modelCode = current ?? previous ?? AppleModel.cachedCode(serial) ?? modelCode
        }
        guard let saved = ConnectionHistory.savedName(copy, in: history) else { return copy }
        if platform == .iPhone {
            if platform.isPlaceholder(appleName ?? "") { copy.appleName = saved }
        } else if model == modelCode || platform.isPlaceholder(name) {
            copy.model = saved
        }
        return copy
    }
}
