import Foundation
import IOKit

/// Automatic and manual searches may start a host only for a matching USB debug interface.
/// History probes borrow an existing host. Reserve explicit starts for a targeted platform operation.
public enum DebugDiscovery: Sendable {
    case automatic, explicit, existingOnly

    enum Host: Int { case adb = 0x42, hdc = 0x50 }

    func allowsStart(_ host: Host, usb: (Host) -> Bool = DebugDiscovery.attached) -> Bool {
        switch self {
        case .explicit: return true
        case .existingOnly: return false
        case .automatic: return usb(host)
        }
    }

    static func matches(_ host: Host, type: Int?, subclass: Int?, protocolID: Int?) -> Bool {
        type == 0xff && subclass == host.rawValue && protocolID == 1
    }

    // Registry metadata only. Do not open, claim or reset any USB device.
    static func attached(_ host: Host) -> Bool {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOUSBHostInterface"), &iterator) == KERN_SUCCESS else { return false }
        defer { IOObjectRelease(iterator) }
        while case let entry = IOIteratorNext(iterator), entry != 0 {
            defer { IOObjectRelease(entry) }
            func value(_ name: String) -> Int? {
                IORegistryEntryCreateCFProperty(entry, name as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? Int
            }
            if matches(host, type: value("bInterfaceClass"), subclass: value("bInterfaceSubClass"),
                       protocolID: value("bInterfaceProtocol")) { return true }
        }
        return false
    }

    public func hdcListArguments(executable: URL, bundled: Bool) async throws -> [String]? {
        guard let port = UInt16(ProcessInfo.processInfo.environment["OHOS_HDC_SERVER_PORT"] ?? "8710"), port > 0 else {
            throw CommandError.failed("请检查 OHOS_HDC_SERVER_PORT 配置。")
        }
        let owner = await ConnectionDiagnostics.listenerName(port)
        try Task.checkCancellation()
        let arguments = try hdcListArguments(bundled: bundled, owner: owner, usb: Self.attached)
        if owner == nil, arguments != nil {
            let ready = try await DebugHostLauncher.ensure(.hdc, executable: executable, port: port) {
                await ConnectionDiagnostics.listenerName(port)
            }
            return try hdcListArguments(bundled: bundled, owner: ready, usb: Self.attached)
        }
        return arguments
    }

    func hdcListArguments(bundled: Bool, owner: String?, usb: (Host) -> Bool) throws -> [String]? {
        let list = (bundled ? ["-p"] : []) + ["list", "targets", "-v"]
        if let owner {
            guard owner.lowercased() == "hdc" else {
                throw CommandError.failed("HDC 端口被其他程序使用，已跳过访问。")
            }
            return list
        }
        return allowsStart(.hdc, usb: usb) ? list : nil
    }
}

/// Own only this dashboard's searches, including short-lived iOS discovery helpers.
/// Cancel before transport cleanup so a late search cannot reopen a host on exit.
@MainActor
public final class DiscoveryTasks {
    private var tasks: [UUID: Task<Void, Never>] = [:]
    private var closed = false

    public init() {}

    public func run(_ operation: @escaping @MainActor () async -> Void) async {
        guard !closed, !Task.isCancelled else { return }
        let id = UUID()
        let task = Task { if !Task.isCancelled { await operation() } }
        tasks[id] = task
        defer { tasks[id] = nil }
        await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
    }

    public func shutdown() {
        closed = true
        // AppKit can enter a modal termination loop. Never wait on MainActor
        // from the detached termination reply; child processes observe cancellation.
        for task in tasks.values { task.cancel() }
    }
}
