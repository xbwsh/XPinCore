import Darwin
import Foundation
import Security

/// An on-demand local feed for the two test apps and the standalone viewer.
/// The lock holder owns AVFoundation. Followers receive just the current sensor
/// plane and the Mac receipt time, never file paths, region names or test data.
struct ThermalRelay {
    typealias Counts = (delivered: Int, count: Int)
    typealias Receiver = (CameraFrame) throws -> Void
    static let identifiers: Set<String> = ["com.xpin.chargetest", "local.xpinperftest.monitor", "local.xpin.thermal.c200"]
    static var participating: Bool { identifiers.contains(Bundle.main.bundleIdentifier ?? "") }
    private static let header = Data("C200/1\r\n".utf8)
    private let directory: URL
    private let allowed: Set<String>
    private let unavailable = Failure("无法连接本机热像源，请关闭旧版预览并重试。")

    init(root: URL = FileManager.default.temporaryDirectory, allowed: Set<String> = Self.identifiers) {
        directory = root.appendingPathComponent("xpin-c200-v1", isDirectory: true)
        self.allowed = allowed
    }

    private func trusted(_ fd: Int32) -> Bool {
        var uid: uid_t = 0, gid: gid_t = 0
        var token = audit_token_t()
        var length = socklen_t(MemoryLayout.size(ofValue: token))
        guard getpeereid(fd, &uid, &gid) == 0, uid == geteuid(),
              getsockopt(fd, SOL_LOCAL, LOCAL_PEERTOKEN, &token, &length) == 0,
              length == MemoryLayout.size(ofValue: token) else { return false }
        let audit = withUnsafeBytes(of: token) { Data($0) }
        let attributes = [kSecGuestAttributeAudit as String: audit] as CFDictionary
        var code: SecCode?, signed: SecStaticCode?, info: CFDictionary?
        guard SecCodeCopyGuestWithAttributes(nil, attributes, [], &code) == errSecSuccess, let code,
              SecCodeCheckValidity(code, [], nil) == errSecSuccess,
              SecCodeCopyStaticCode(code, [], &signed) == errSecSuccess, let signed,
              SecCodeCopySigningInformation(signed, [], &info) == errSecSuccess,
              let id = (info as? [String: Any])?[kSecCodeInfoIdentifier as String] as? String else { return false }
        return allowed.contains(id)
    }

    private func makeSocket(_ path: String, server: Bool) -> Int32 {
        var address = sockaddr_un()
        let bytes = Array(path.utf8) + [UInt8(0)]
        guard bytes.count <= MemoryLayout.size(ofValue: address.sun_path) else { return -1 }
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return -1 }
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        var buffer: Int32 = 512 * 1024
        _ = setsockopt(fd, SOL_SOCKET, SO_RCVBUF, &buffer, socklen_t(MemoryLayout<Int32>.size))
        let result = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                let length = socklen_t(MemoryLayout<sockaddr_un>.size)
                return server ? Darwin.bind(fd, $0, length) : Darwin.connect(fd, $0, length)
            }
        }
        guard result == 0 else { close(fd); return -1 }
        return fd
    }

    private final class Clients {
        var peers = Set<Int32>()
        deinit { for fd in peers { close(fd) } }
    }

    private func publish(_ frame: CameraFrame, listener: Int32, clients: Clients) {
        let peer = accept(listener, nil, nil)
        if peer >= 0 {
            var one: Int32 = 1, buffer: Int32 = 512 * 1024
            let size = socklen_t(MemoryLayout<Int32>.size)
            if trusted(peer), fcntl(peer, F_SETFD, FD_CLOEXEC) == 0,
               setsockopt(peer, SOL_SOCKET, SO_NOSIGPIPE, &one, size) == 0,
               setsockopt(peer, SOL_SOCKET, SO_SNDBUF, &buffer, size) == 0 {
                clients.peers.insert(peer)
            } else { close(peer) }
        }
        guard !clients.peers.isEmpty else { return }
        var data = Self.header
        var stamp = frame.received.timeIntervalSince1970.bitPattern.littleEndian
        withUnsafeBytes(of: &stamp) { data.append(contentsOf: $0) }
        data.append(frame.reading.pixels)
        // Never block the primary capture waiting for another application's UI.
        for fd in clients.peers {
            let sent = data.withUnsafeBytes { send(fd, $0.baseAddress, $0.count, MSG_DONTWAIT) }
            if sent != data.count { close(fd); clients.peers.remove(fd) }
        }
    }

    private enum Outcome { case stopped, ownerEnded }
    private func follow(_ fd: Int32, stop: DispatchSemaphore, receive: Receiver, count: inout Int) throws -> Outcome {
        guard trusted(fd) else { throw unavailable }
        var packet = Data(count: 16 + C200Decoder.payloadBytes)
        var filled = 0, deadline = ContinuousClock.now + .seconds(15)
        var watch = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        while stop.wait(timeout: .now()) == .timedOut {
            guard ContinuousClock.now < deadline else { throw Failure("本机共享热像源已停止更新。") }
            let ready = poll(&watch, 1, 75)
            if ready == 0 || (ready < 0 && errno == EINTR) { continue }
            guard ready > 0 else { return .ownerEnded }
            let n = packet.withUnsafeMutableBytes { raw in
                recv(fd, raw.baseAddress!.advanced(by: filled), raw.count - filled, MSG_DONTWAIT)
            }
            if n < 0 && (errno == EAGAIN || errno == EINTR) { continue }
            guard n > 0 else { return .ownerEnded }
            filled += n
            if filled < packet.count { continue }
            filled = 0
            let bits = packet.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 8, as: UInt64.self) }
            let date = Date(timeIntervalSince1970: Double(bitPattern: UInt64(littleEndian: bits)))
            guard packet.prefix(8) == Self.header, abs(date.timeIntervalSinceNow) < 4,
                  let frame = C200Decoder.decode(Data(packet.dropFirst(16))) else { throw unavailable }
            count += 1
            deadline = .now + .seconds(5)
            try receive(CameraFrame(time: .now, received: date, reading: frame))
        }
        return .stopped
    }

    /// A follower can take over after the other application pauses or exits.
    /// The lock is held only while the hardware owner is alive.
    func run(stop: DispatchSemaphore, onFrame: @escaping Receiver,
             hardware: (@escaping Receiver) throws -> Counts) throws -> Counts {
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let attrs = try fm.attributesOfItem(atPath: directory.path)
        guard attrs[.type] as? FileAttributeType == .typeDirectory, attrs[.ownerAccountID] as? UInt32 == geteuid(),
              attrs[.posixPermissions] as? Int == 0o700 else { throw unavailable }
        let lock = open(directory.appendingPathComponent("camera.lock").path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard lock >= 0 else { throw unavailable }
        defer { close(lock) }
        let path = directory.appendingPathComponent("camera.sock").path
        var count = 0, attempts = 0
        while stop.wait(timeout: .now()) == .timedOut {
            if flock(lock, LOCK_EX | LOCK_NB) == 0 {
                _ = unlink(path)
                let listener = makeSocket(path, server: true)
                guard listener >= 0 else { throw unavailable }
                defer { close(listener); unlink(path) }
                guard fcntl(listener, F_SETFL, O_NONBLOCK) == 0, listen(listener, 4) == 0 else { throw unavailable }
                let clients = Clients()
                let result = try hardware { frame in
                    publish(frame, listener: listener, clients: clients)
                    try onFrame(frame)
                }
                return (result.delivered + count, result.count + count)
            }
            guard errno == EWOULDBLOCK, attempts < 12 else { throw unavailable }
            let fd = makeSocket(path, server: false)
            if fd >= 0 {
                defer { close(fd) }
                let before = count
                if try follow(fd, stop: stop, receive: onFrame, count: &count) == .stopped { break }
                if count > before { attempts = 0 }
            }
            attempts += 1
            if stop.wait(timeout: .now() + 0.12) == .success { break }
        }
        return (count, count)
    }
}
