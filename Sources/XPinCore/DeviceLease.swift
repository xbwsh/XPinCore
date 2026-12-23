import Foundation
import CryptoKit
import Darwin

/// Cooperating apps may read together. Restarting a debug service or removing
/// a shared HDC transport requires exclusive access for the full command.
public final class DeviceLease: Sendable {
    private let descriptor: Int32

    public init(_ key: String, exclusive: Bool = false) throws {
        if exclusive { try CapturePresence.requireIdle(key) }
        let directory = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/XPinCore/Locks", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                               attributes: [.posixPermissions: 0o700])
        let filename = SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
        let fd = Darwin.open(directory.appendingPathComponent(filename).path,
                             O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw CommandError.failed("无法核实设备占用状态，操作已取消。") }
        guard flock(fd, (exclusive ? LOCK_EX : LOCK_SH) | LOCK_NB) == 0 else {
            Darwin.close(fd)
            throw CommandError.failed("其他测试正在使用此设备或切换连接，请稍后重试。")
        }
        descriptor = fd
    }

    // Never unlink lock files. Another process may already have opened the inode.
    deinit { Darwin.close(descriptor) }

    public static func reading(_ physicalID: String, endpoint: String?) throws -> [DeviceLease] {
        var keys = [physicalID]
        if let endpoint { keys.append("wifi:" + endpoint) }
        return try Set(keys).map { try DeviceLease($0) }
    }
}
