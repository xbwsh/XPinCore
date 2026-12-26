import Foundation
import CryptoKit
import Darwin

/// Cooperating apps may read together. Restarting a debug service or removing
/// a shared HDC transport requires exclusive access for the full command.
public final class DeviceLease: Sendable {
    // Borrowed for the lifetime of this lease. Only the owner may close it.
    let descriptor: Int32

    public convenience init(_ key: String, exclusive: Bool = false) throws {
        if exclusive { try CapturePresence.requireIdle(key) }
        let directory = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/XPinCore/Locks", isDirectory: true)
        try self.init(key, directory: directory, exclusive: exclusive)
    }

    // Local history locks are independent of debug-service leases and Bonjour.
    init(_ key: String, directory: URL, exclusive: Bool, wait: Bool = false) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                               attributes: [.posixPermissions: 0o700])
        let fd = Darwin.open(Self.path(key, directory: directory),
                             O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw CommandError.failed("无法核实设备占用状态，操作已取消。") }
        guard flock(fd, (exclusive ? LOCK_EX : LOCK_SH) | (wait ? 0 : LOCK_NB)) == 0 else {
            Darwin.close(fd)
            throw CommandError.failed("其他测试正在使用此设备或切换连接，请稍后重试。")
        }
        descriptor = fd
    }

    private static func path(_ key: String, directory: URL) -> String {
        let name = SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent(name).path
    }

    // The history lock inode is already shared and never renamed. Only a
    // successful forget writes it. Ordinary lease creation leaves it empty.
    func markForgotten() {
        var marker: UInt8 = 1
        if Darwin.pwrite(descriptor, &marker, 1, 0) != 1 { NSLog("无法同步设备隐藏状态") }
    }

    static func forgotten(_ key: String, directory: URL, since date: Date) -> Bool {
        var info = stat()
        guard Darwin.lstat(path(key, directory: directory), &info) == 0, info.st_size == 1 else { return false }
        let stamp = info.st_mtimespec
        return Double(stamp.tv_sec) + Double(stamp.tv_nsec) / 1e9 >= date.timeIntervalSince1970
    }

    // Never unlink lock files. Another process may already have opened the inode.
    deinit {
        // A helper being spawned can still hold a duplicate until exec.
        // End our lock now, without disturbing another reader's separate open.
        _ = flock(descriptor, LOCK_UN)
        Darwin.close(descriptor)
    }

    public static func reading(_ physicalID: String, endpoint: String?) throws -> [DeviceLease] {
        var keys = [physicalID]
        if let endpoint { keys.append("wifi:" + endpoint) }
        return try Set(keys).map { try DeviceLease($0) }
    }
}
