import Foundation

/// The apps keep their own device models and session state. Only the HDC
/// protocol, address selection and transport ownership are shared here.
public protocol HarmonyDevice: LinkDevice, Sendable {
    init(hdcKey: String, state: String, wireless: Bool)
    var hardwareSerial: String? { get set }
    var model: String? { get set }
    var modelCode: String? { get set }
    var osVersion: String? { get set }
    var hdcOwned: Bool? { get set }
}

public actor HarmonyClient<Row: HarmonyDevice>: HDCParsing {
    // Wireless shell replies on a sleeping or busy phone can take several
    // seconds. Leave headroom within the performance sampler's four-tick cap.
    public static var wirelessReadTimeout: Double { 3.5 }

    public nonisolated let executable: URL
    private var owned: [String: String] = [:] // TCP connect key -> device identity
    private var pending: Task<String, Error>?
    public private(set) var closed = false

    // Only the bundled build is known to support the unpublished -p switch.
    nonisolated private let bundled: Bool
    nonisolated private let managed: Bool

    public init(executable: URL, managed: Bool = false, bundled: Bool = false) {
        self.managed = managed
        self.bundled = bundled
        self.executable = executable
    }

    public static func locate(resources: URL?, override: String?,
                       environment env: [String: String] = ProcessInfo.processInfo.environment) -> HarmonyClient? {
        let fm = FileManager.default
        func tool(at path: String?, bundled: Bool = false) -> HarmonyClient? {
            var directory: ObjCBool = false
            guard let path, path.hasPrefix("/"), fm.fileExists(atPath: path, isDirectory: &directory),
                  !directory.boolValue, fm.isExecutableFile(atPath: path) else { return nil }
            return HarmonyClient(executable: URL(fileURLWithPath: path), managed: true, bundled: bundled)
        }
        // The shipped host loads libusb relative to its own executable. An
        // explicit override wins, just like XPIN_ADB. Avoid probing external
        // SDK directories at startup when the bundled tool is available.
        if let override = tool(at: override) { return override }
        if let resources, fm.isReadableFile(atPath: resources.appendingPathComponent("libusb-1.0.0.dylib").path),
           let bundled = tool(at: resources.appendingPathComponent("hdc").path, bundled: true) {
            return bundled
        }
        let home = fm.homeDirectoryForCurrentUser.path
        var paths: [String] = []
        for base in [env["HDC_SDK_PATH"], env["DEVECO_SDK_HOME"], env["OHOS_SDK_HOME"]].compactMap({ $0 }) {
            paths += [base, "\(base)/hdc", "\(base)/toolchains/hdc", "\(base)/openharmony/toolchains/hdc",
                      "\(base)/default/openharmony/toolchains/hdc"]
        }
        for root in ["/Applications", "\(home)/Applications"] {
            paths.append("\(root)/DevEco-Studio.app/Contents/sdk/default/openharmony/toolchains/hdc")
        }
        for root in ["\(home)/Library/OpenHarmony/Sdk", "\(home)/Library/Huawei/Sdk"] {
            let versions = (try? fm.contentsOfDirectory(atPath: root)) ?? []
            for version in versions.sorted(by: { $0.localizedStandardCompare($1) == .orderedDescending }) {
                paths += ["\(root)/\(version)/toolchains/hdc", "\(root)/\(version)/openharmony/toolchains/hdc"]
            }
        }
        paths += ["/opt/homebrew/bin/hdc", "/usr/local/bin/hdc"]
        paths += (env["PATH"] ?? "").split(separator: ":").map { "\($0)/hdc" }
        for path in paths {
            if let hdc = tool(at: path) { return hdc }
        }
        return nil
    }

    nonisolated private func run(_ args: [String], timeout: Double = 5) async throws -> String {
        let command = bundled && args.first != "-p" ? ["-p"] + args : args
        let output = try await Subprocess.run(executable, command, timeout: timeout)
            .replacingOccurrences(of: "\r", with: "")
        let first = output.prefix(100).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if first.hasPrefix("[fail]") || first.hasPrefix("[error]") || first.hasPrefix("connect failed") ||
            first.hasPrefix("no target") || first.hasPrefix("target not found") {
            throw CommandError.failed("HDC 无法访问设备，请检查调试授权和连接状态。")
        }
        return output
    }

    public nonisolated func shell(_ key: String, _ command: String, timeout: Double = 5) async throws -> String {
        guard !key.isEmpty, !key.hasPrefix("-") else { throw CommandError.failed("无效的 HDC 设备标识。") }
        return try await run(["-t", key, "shell", command], timeout: timeout)
    }

    /// Keep lossless image data off disk and preserve binary line endings.
    public nonisolated func shellData(_ key: String, _ command: String, length: ClosedRange<Int>,
                                      timeout: Double) async throws -> Data {
        guard !key.isEmpty, !key.hasPrefix("-") else { throw CommandError.failed("无效的 HDC 设备标识。") }
        let args = (bundled ? ["-p"] : []) + ["-t", key, "shell", command]
        return try await Subprocess.readBinary(executable, args, length: length, timeout: timeout)
    }

    public func batteryReadings(_ key: String, expected: String) throws -> AsyncThrowingStream<HarmonyBatteryObservation, Error> {
        try Task.checkCancellation()
        guard !closed, Self.identity(from: expected) == expected else { throw CancellationError() }
        let args = (bundled ? ["-p"] : []) + ["-t", try Self.address(key), "shell", HarmonyBatteryStream.command]
        return try HarmonyBatteryStream.open(executable, arguments: args, expected: expected, timeout: Self.wirelessReadTimeout)
    }

    public static func targets(_ output: String) throws -> [Row] {
        let text = output.trimmingCharacters(in: .whitespacesAndNewlines)
        // With -v the 3.2.0f client also appends a tab and the backend name
        // on its own line for an empty list, including after the last removal.
        let fields = text.split(whereSeparator: \.isWhitespace)
        if fields.first?.lowercased() == "[empty]",
           fields.count == 1 || (fields.count == 2 && fields[1].lowercased() == "hdc") { return [] }
        var found: [Row] = []
        for line in text.split(whereSeparator: \.isNewline) {
            let parts = line.split(whereSeparator: \.isWhitespace)
            guard parts.count >= 3, !parts[0].hasPrefix("-") else { continue }
            let kind = parts[1].uppercased()
            let wifi = ["TCP", "TCP/IP", "WIFI", "WI-FI"].contains(kind)
            guard wifi || kind == "USB" else { continue }
            let state: String
            switch parts[2].lowercased() {
            case "connected": state = "device"
            case "unauthorized", "unauthorised": state = "unauthorized"
            case "offline": state = "offline"
            default: state = "unavailable"
            }
            let device = Row(hdcKey: String(parts[0]), state: state, wireless: wifi)
            if let index = found.firstIndex(where: { $0.id == device.id }) {
                if found[index].state == "offline" { found[index] = device }
            } else { found.append(device) }
        }
        // An HDC diagnostic can arrive on stdout with exit status 0.
        guard !found.isEmpty else { throw CommandError.failed("无法读取 HDC 设备列表，请检查调试连接后重新查找。") }
        return found
    }

    public func targets(discovery: DebugDiscovery = .explicit) async throws -> [Row] {
        var args = ["list", "targets", "-v"]
        if managed {
            guard let command = try await discovery.hdcListArguments(executable: executable, bundled: bundled) else { return [] }
            args = command
        }
        guard !closed || discovery == .existingOnly else { throw CancellationError() }
        return try Self.targets(await run(args))
    }

    nonisolated private func describe(_ target: Row, nameOnly: Bool = false) async throws -> Row {
        // Explicit discovery reads the label and identity on an already
        // authorized transport. Manual connection verifies identity again.
        let labels = "const.product.name const.product.model"
        let keys = nameOnly ? labels : "const.product.name const.product.model const.product.os.dist.name const.product.os.dist.version const.product.software.version const.ohos.fullname"
        let command = """
            for k in \(keys); do
                echo "$k=$(param get $k)"
            done
            \(nameOnly ? "" : "bm get -u")
            """
        let timeout = target.isWireless ? Self.wirelessReadTimeout : 5
        let output = try await shell(target.id, command, timeout: nameOnly ? 2 : timeout)
        var fields: [String: String] = [:]
        for line in output.split(whereSeparator: \.isNewline) {
            let pair = line.split(separator: "=", maxSplits: 1)
            guard pair.count == 2 else { continue }
            let value = pair[1].trimmingCharacters(in: .whitespacesAndNewlines)
            if !value.isEmpty && !value.hasPrefix("Get parameter") && value.lowercased() != "unknown" {
                fields[String(pair[0])] = value
            }
        }
        var device = target
        if !nameOnly { device.hardwareSerial = Self.identity(from: output) }
        device.modelCode = fields["const.product.model"]
        device.model = fields["const.product.name"].flatMap { DevicePlatform.harmonyOS.isPlaceholder($0) ? nil : $0 }
            ?? device.modelCode
        if nameOnly { return device }
        let system = fields["const.product.os.dist.name"] ?? DevicePlatform.harmonyOS.rawValue
        if let version = fields["const.product.os.dist.version"] {
            device.osVersion = "\(system) \(version)"
        } else {
            device.osVersion = fields["const.ohos.fullname"] ?? system
        }
        if let build = fields["const.product.software.version"], build != device.osVersion {
            device.osVersion = "\(device.osVersion ?? system) (\(build))"
        }
        return device
    }

    // HDC can keep a dead TCP route listed as Connected for tens of seconds.
    // Verify the handset directly. Only reuse metadata after a fresh match,
    // and don't start a host or reconnect as part of a passive check.
    nonisolated private func recheck(_ target: Row, previous: Row) async -> Row {
        for attempt in 0..<2 {
            if attempt > 0 { try? await Task.sleep(for: .milliseconds(250)) }
            guard !Task.isCancelled else { break }
            let timeout = target.isWireless && attempt == 0 ? Self.wirelessReadTimeout : 2
            guard let output = try? await shell(target.id, "bm get -u", timeout: timeout),
                  let identity = Self.identity(from: output) else { continue }
            if identity == previous.hardwareSerial { return previous }
            var replacement = target
            replacement.hardwareSerial = identity
            return replacement
        }
        return target
    }

    public func devices(excluding skipped: Set<String> = [], only scope: String? = nil, discovery: DebugDiscovery = .explicit,
                 inspect: Set<String>? = nil, includeNames: Bool = false, rechecking known: [Row] = []) async throws -> [Row] {
        let list = try await targets(discovery: discovery).filter {
            $0.state != "offline" && !skipped.contains($0.id) && (scope == nil || $0.id == scope)
        }
        var result = list
        let indices = list.indices.filter { list[$0].state == "device" && (includeNames || (inspect?.contains(list[$0].id) ?? true)) }
        for start in stride(from: 0, to: indices.count, by: 4) {
            try Task.checkCancellation()
            await withTaskGroup(of: (Int, Row).self) { group in
                for index in indices[start...].prefix(4) {
                    let device = list[index]
                    let nameOnly = inspect?.contains(device.id) == false
                    group.addTask {
                        if discovery == .existingOnly, !nameOnly, !includeNames,
                           let previous = known.first(where: {
                               $0.id == device.id && $0.isWireless == device.isWireless && $0.state == "device" &&
                               $0.hardwareSerial != nil
                           }) {
                            return (index, await self.recheck(device, previous: previous))
                        }
                        var result: Row
                        do {
                            result = try await self.describe(device, nameOnly: nameOnly)
                        } catch CommandError.timeout where device.isWireless {
                            // One short identity retry after a full wireless query.
                            // More label queries would block USB discovery too.
                            var retry = device
                            if !nameOnly, discovery != .existingOnly, !Task.isCancelled,
                               let output = try? await self.shell(device.id, "bm get -u", timeout: 2) {
                                retry.hardwareSerial = Self.identity(from: output)
                            }
                            return (index, retry)
                        } catch {
                            result = device
                        }
                        if !nameOnly, result.hardwareSerial == nil, discovery != .existingOnly {
                            result.hardwareSerial = try? await self.verifiedIdentity(device.id)
                        }
                        if includeNames, !nameOnly, result.model == nil, !Task.isCancelled,
                           let labels = try? await self.describe(device, nameOnly: true) {
                            result.model = labels.model
                            result.modelCode = labels.modelCode
                        }
                        return (index, result)
                    }
                }
                for await (index, device) in group { result[index] = device }
            }
        }
        try Task.checkCancellation()
        owned = owned.filter { key, identity in
            if skipped.contains(key) || (scope != nil && scope != key) { return true }
            return result.contains { $0.isWireless && $0.id == key && $0.state == "device" &&
                ($0.hardwareSerial == nil || $0.hardwareSerial == identity) }
        }
        for index in result.indices {
            result[index].hdcOwned = owned[result[index].id] != nil
        }
        return result
    }

    // A transport may show Connected before its shell is ready. Retry only
    // missing reads, never a positive identity mismatch.
    public nonisolated func verifiedIdentity(_ key: String, expected: String? = nil) async throws -> String {
        var timedOut = false
        let wireless = key.contains(":")
        for attempt in 0..<3 {
            try Task.checkCancellation()
            if attempt > 0 { try await Task.sleep(for: .milliseconds(300 * attempt)) }
            let output: String
            let budget = attempt == 0 && wireless ? Self.wirelessReadTimeout : 2
            do { output = try await shell(key, "bm get -u", timeout: budget) }
            catch CommandError.timeout {
                if timedOut && wireless { break }
                timedOut = true
                continue
            }
            catch { try Task.checkCancellation(); continue }
            guard let serial = Self.identity(from: output) else { continue }
            if let expected, serial != expected {
                throw CommandError.failed("鸿蒙设备身份与原连接不符，已停止连接。请重新查找并核对手机。")
            }
            return serial
        }
        let current = try await targets().first { $0.id == key }
        if current?.state == "unauthorized" {
            throw CommandError.failed("请解锁鸿蒙手机并允许调试连接。")
        }
        guard current?.state == "device" else {
            throw CommandError.failed("鸿蒙设备已离线，请检查 USB 或 Wi-Fi 后重新查找。")
        }
        if timedOut && wireless {
            throw CommandError.failed("HDC 仍显示已连接，但无线通道未响应。请检查 Wi-Fi 或改用有线连接。")
        }
        throw CommandError.failed(timedOut ? "读取鸿蒙设备身份超时，请稍后重试。" : "HDC 未返回有效的设备标识，请检查调试连接后重试。")
    }

    private static func host(_ address: String) -> String {
        String(address.prefix { $0 != ":" })
    }

    private struct USBAddress {
        let host: String
        let port: UInt16?
        let listening: Set<UInt16>

        private func ports(previous: String?) -> [UInt16] {
            let saved = previous.flatMap { try? HarmonyClient.address($0) }?.split(separator: ":").last.flatMap { UInt16($0) }
            // A listener with a hidden PID can corroborate a known port but
            // must never introduce an arbitrary new dial target.
            let known = [port, saved, UInt16(5555)].compactMap { $0 }
            let active = known.filter(listening.contains)
            // The phone's configured HDC port takes precedence even if
            // netstat only lists a subset of the device's sockets.
            var result = [port].compactMap { $0 }
            for number in (active.isEmpty ? known : active) where !result.contains(number) {
                result.append(number)
            }
            return result
        }

        func endpoints(previous: String?) -> [String] {
            ports(previous: previous).map { "\(host):\($0)" }
        }

        func hasListener(previous: String?) -> Bool {
            !listening.isDisjoint(with: ports(previous: previous))
        }
    }

    // Read identity and address in one command. Some builds hide persist.hdc.port
    // or the daemon's PID. Never infer a debug port from an anonymous listener.
    private func usbAddress(_ key: String, expected: String) async throws -> USBAddress {
        let output = try await shell(key, """
            bm get -u
            ifconfig wlan0 2>/dev/null || ip -4 addr show dev wlan0 2>/dev/null
            echo "XPIN_HDC_PORT=$(param get persist.hdc.port 2>/dev/null)"
            netstat -lntp 2>/dev/null | grep LISTEN || true
            """)
        guard Self.identity(from: output) == expected else {
            throw CommandError.failed("无法核实这台鸿蒙手机的身份，请重新查找并授权 USB 调试。")
        }
        guard let host = Self.wifiIPv4(output) else {
            throw CommandError.failed("未读到手机的 Wi-Fi 地址，请检查局域网或改用「手动连接」。")
        }
        let ports = Self.debugListeners(output, host: host)
        return USBAddress(host: host, port: ports.port, listening: ports.listening)
    }

    private struct Unreachable: LocalizedError {
        var errorDescription: String? { "HDC 连接失败，请检查无线调试开关、IP 地址和端口。" }
    }

    // A candidate may be shared with another app or belong to a different phone
    // after DHCP. A live shell, never the connect key alone, proves identity.
    private struct WirelessCheck {
        var match: String?
        var failures = [String: CommandError]()
    }

    private func matchingWiFi(_ list: [Row], serial: String, preferred: String?) async throws -> WirelessCheck {
        var check = WirelessCheck()
        let wifi = list.filter { $0.isWireless && $0.state == "device" }
        for row in wifi.filter({ $0.id == preferred }) + wifi.filter({ $0.id != preferred }) {
            try Task.checkCancellation()
            guard !closed else { throw CancellationError() }
            guard (try? Self.address(row.id)) != nil else { continue }
            do {
                _ = try await verifiedIdentity(row.id, expected: serial)
                check.match = row.id
                break
            } catch let error as CommandError {
                check.failures[row.id] = error
            }
        }
        return check
    }

    public func enableWireless(from source: Row, existing: Row? = nil, saved: WirelessPeer? = nil,
                               allowPortRestart: Bool = false) async throws -> String {
        guard source.platform == .harmonyOS, source.transport == "USB", source.state == "device",
              let serial = source.hardwareSerial, Self.identity(from: serial) == serial else {
            throw CommandError.failed("请先连接鸿蒙手机并授权 USB 调试，再重新查找设备。")
        }
        let cached = saved?.platform == .harmonyOS && saved?.serial == serial ? saved?.address : nil
        let previous = existing?.isWireless == true && existing?.hardwareSerial == serial ? existing?.id : cached
        return try await perform {
            let list = try await self.targets()
            guard list.contains(where: { !$0.isWireless && $0.id == source.id && $0.state == "device" }) else {
                throw CommandError.failed("USB 连接已变化，请重新查找设备。")
            }
            let check = try await self.matchingWiFi(list, serial: serial, preferred: previous)
            if let shared = check.match {
                _ = try await self.verifiedIdentity(source.id, expected: serial)
                return shared
            }
            let current = try await self.usbAddress(source.id, expected: serial)
            do {
                return try await self.dial(current.endpoints(previous: previous), serial: serial, history: false, check: check)
            } catch is Unreachable {
                // The other app may have just finished connecting on a different port.
                let now = try await self.targets()
                if let shared = try await self.matchingWiFi(now, serial: serial, preferred: previous).match { return shared }
                try Self.requireFreeHost(current.host, in: now)
                if current.hasListener(previous: previous) {
                    throw CommandError.failed("手机的无线端口已在监听，但 HDC 未响应。请检查 Wi-Fi 或改用有线连接。")
                }
                guard allowPortRestart else { throw WirelessPortClosed() }
                return try await self.enablePortAndConnect(source.id, current: current, identity: serial, previous: previous)
            } catch CommandError.timeout {
                throw CommandError.failed("HDC 无线连接超时。请检查 Wi-Fi 或改用有线连接。")
            }
        }
    }

    private static func requireFreeHost(_ host: String, in rows: [Row]) throws {
        guard !rows.contains(where: { $0.isWireless && $0.state != "offline" && Self.host($0.id) == host }) else {
            throw CommandError.failed("此地址有其他调试通道，请核对手机身份和无线授权。")
        }
    }

    private func enablePortAndConnect(_ source: String, current: USBAddress, identity: String, previous: String?) async throws -> String {
        // Only the explicitly confirmed USB action is allowed to restart hdcd.
        let key = "\(current.host):5555"
        do {
            let lease = try DeviceLease("hdc:" + identity, exclusive: true)
            let endpoint = try DeviceLease("wifi:" + current.host, exclusive: true)
            defer { withExtendedLifetime((lease, endpoint)) {} }
            let list = try await targets()
            if let shared = try await matchingWiFi(list, serial: identity, preferred: key).match { return shared }
            try Self.requireFreeHost(current.host, in: list)
            guard list.contains(where: { $0.id == source && !$0.isWireless && $0.state == "device" }) else {
                throw CommandError.failed("USB 连接已变化，请重新查找设备。")
            }
            let latest = try await usbAddress(source, expected: identity)
            guard latest.host == current.host, latest.port == current.port, !latest.hasListener(previous: previous) else {
                throw CommandError.failed("设备或 Wi-Fi 地址已变化，请重新查找。")
            }
            try Task.checkCancellation()
            guard !closed else { throw CancellationError() }
            // A successful restart can drop the shell before the reply arrives.
            // Never repeat tmode. Verify the resulting transport instead.
            _ = try? await run(["-t", source, "tmode", "port", "5555"])
        }
        for _ in 0..<3 {
            try await Task.sleep(for: .milliseconds(800))
            guard !closed else { throw CancellationError() }
            do { return try await open(key, expected: identity) }
            catch is Unreachable { continue }
        }
        throw CommandError.failed("未能确认无线调试已开启，请在手机上检查无线调试端口，或改用「手动连接」。")
    }

    /// Manual history retries and running-test recovery use the same verified
    /// routes. Neither can change the device's debug mode.
    public func reconnect(_ peer: WirelessPeer, known: [Row]) async throws -> String {
        guard peer.platform == .harmonyOS, Self.identity(from: peer.serial) == peer.serial else {
            throw CommandError.failed("无法核实历史设备，请接入 USB 并授权后重新查找。")
        }
        return try await perform {
            let list = try await self.targets()
            let check = try await self.matchingWiFi(list, serial: peer.serial, preferred: peer.address)
            if let live = check.match {
                return live
            }
            var endpoints = [String]()
            let usb = list.filter { !$0.isWireless && $0.state == "device" }
            for row in usb {
                try Task.checkCancellation()
                let found = known.contains { $0.platform == .harmonyOS && !$0.isWireless &&
                    $0.id == row.id && $0.hardwareSerial == peer.serial }
                if !found, (try? await self.verifiedIdentity(row.id)) != peer.serial { continue }
                let address = try await self.usbAddress(row.id, expected: peer.serial)
                endpoints = address.endpoints(previous: peer.address)
                break
            }
            if endpoints.isEmpty {
                guard let key = try? Self.address(peer.address) else {
                    throw CommandError.failed("没有可用的鸿蒙无线地址，请接入 USB 或使用「手动连接」。")
                }
                endpoints = [key]
                // After HDC resets a custom port, a previously listed default
                // port on the same LAN host can be retried. Never enumerate ports
                // or use a stale IP to authorize the resulting session.
                let standard = Self.host(key) + ":5555"
                if standard != key, WirelessPeer.isLAN(key),
                   list.contains(where: { $0.isWireless && $0.id == standard && $0.state == "offline" }) {
                    endpoints.append(standard)
                }
            }
            do {
                return try await self.dial(endpoints, serial: peer.serial, history: true, check: check)
            } catch is Unreachable {
                throw CommandError.failed("无法连接这台鸿蒙手机。请检查同一局域网和无线调试开关，接 USB 后重新查找，或在「手动连接」输入当前地址。")
            } catch CommandError.timeout {
                throw CommandError.failed("连接鸿蒙手机超时，请检查 Wi-Fi 和无线调试端口，或接 USB 后重试。")
            }
        }
    }

    private func dial(_ endpoints: [String], serial: String, history: Bool, check: WirelessCheck) async throws -> String {
        var timedOut = false
        for key in endpoints {
            try Task.checkCancellation()
            guard !closed else { throw CancellationError() }
            // matchingWiFi has already retried this shell. HDC can list a
            // stalled session for another 40 s. Only dial if it actually left.
            if let failure = check.failures[key],
               try await targets().contains(where: { $0.id == key && $0.state == "device" }) {
                throw failure
            }
            do { return try await open(key, expected: serial, history: history) }
            catch is Unreachable { continue }
            catch CommandError.timeout { timedOut = true }
        }
        if timedOut { throw CommandError.timeout }
        throw Unreachable()
    }

    public func connect(_ input: String, expected: String? = nil) async throws {
        let key = try Self.address(input)
        _ = try await perform { try await self.open(key, expected: expected) }
    }

    private func perform(_ operation: @escaping @Sendable () async throws -> String) async throws -> String {
        try Task.checkCancellation()
        guard !closed, pending == nil else { throw CancellationError() }
        let task = Task { try await operation() }
        pending = task
        defer { pending = nil }
        return try await task.value
    }

    private func reuse(_ key: String, expected: String?) async throws -> Bool {
        guard let row = try await targets().first(where: { $0.id == key && $0.state != "offline" }) else { return false }
        guard row.isWireless, row.state == "device" else {
            throw CommandError.failed("请在鸿蒙手机上确认无线调试授权后重试。")
        }
        _ = try await verifiedIdentity(key, expected: expected)
        return true
    }

    private func open(_ key: String, expected: String?, history: Bool = false) async throws -> String {
        if try await reuse(key, expected: expected) { return key }
        guard !closed else { throw CancellationError() }
        owned.removeValue(forKey: key)
        var timedOut = false
        let output: String
        do {
            output = try await Subprocess.run(executable, (bundled ? ["-p"] : []) + ["tconn", key], timeout: 8)
        } catch CommandError.failed(let message) {
            output = message
        } catch CommandError.timeout {
            timedOut = true
            output = ""
        }
        let reply = output.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard reply.hasPrefix("connect ok") else {
            if reply.contains("auth") || reply.contains("permission") || reply.contains("授权") {
                throw CommandError.failed("请解锁鸿蒙手机并确认无线调试授权后重试。")
            }
            // Another client can win the race between list and tconn. An
            // ambiguous result can only be borrowed, never marked as ours.
            let concurrent = reply.contains("repeat operation") || reply.contains("already connected")
            for attempt in 0..<(concurrent || timedOut ? 3 : 1) {
                if attempt > 0 { try await Task.sleep(for: .milliseconds(250 * attempt)) }
                if try await reuse(key, expected: expected) { return key }
            }
            if timedOut { throw CommandError.timeout }
            if reply.contains("connect failed") || reply.contains("connection refused") { throw Unreachable() }
            throw CommandError.failed("HDC 未确认连接，请检查手机的无线调试设置后重试。")
        }
        let identity = try await verifiedIdentity(key)
        if let expected, expected != identity {
            if !history { _ = try? await remove(key, identity: identity) }
            throw CommandError.failed("Wi-Fi 地址对应的是另一台手机，已取消连接。")
        }
        owned[key] = identity
        return key
    }

    public func owns(_ key: String, identity: String) -> Bool { owned[key] == identity }

    public func disconnect(_ device: Row) async throws {
        guard device.platform == .harmonyOS, device.isWireless, device.hdcOwned == true,
              let identity = device.hardwareSerial, owned[device.id] == identity else {
            throw CommandError.failed("这条连接由共享 HDC 管理，已保留。")
        }
        _ = try await perform {
            guard try await self.remove(device.id, identity: identity) else { return device.id }
            if try await self.targets().contains(where: { $0.id == device.id && $0.state == "device" }) {
                throw CommandError.failed("HDC 尚未断开此设备，请重试。")
            }
            return device.id
        }
        owned.removeValue(forKey: device.id)
    }

    // A peer using this transport keeps it alive. Only detach locally in that case.
    @discardableResult
    nonisolated private func remove(_ key: String, identity: String) async throws -> Bool {
        guard let lease = try? DeviceLease("hdc:" + identity, exclusive: true),
              let endpoint = try? DeviceLease("wifi:" + Self.host(key), exclusive: true) else { return false }
        defer { withExtendedLifetime(endpoint) {} }
        defer { withExtendedLifetime(lease) {} }
        let output = try await shell(key, "bm get -u", timeout: 2)
        guard Self.identity(from: output) == identity else {
            throw CommandError.failed("Harmony 设备身份已变更，已保留当前连接。")
        }
        // Only detach locally if another XPin app is recording or discovery failed.
        guard (try? CapturePresence.requireIdle("hdc:" + identity)) != nil else { return false }
        _ = try await run(["tconn", key, "-remove"], timeout: 3)
        return true
    }

    public func closeWirelessSession() async {
        closed = true
        // A tconn in progress may publish a new transport after exit starts.
        // Let it finish identifying the target before taking our snapshot.
        _ = await pending?.result
        let links = owned
        owned.removeAll()
        guard !links.isEmpty, !managed || bundled,
              let current = try? await targets(discovery: .existingOnly) else { return }
        await withTaskGroup(of: Void.self) { group in
            for target in current where target.isWireless && target.state == "device" {
                guard let identity = links[target.id] else { continue }
                group.addTask { _ = try? await self.remove(target.id, identity: identity) }
            }
        }
    }
}
