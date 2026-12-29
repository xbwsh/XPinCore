import Darwin
import Foundation

let files = FileManager.default
// Keep the archive names understood by older updaters. Finder uses the installed filename.
let products: [(archive: String, installed: String, identifier: String)] = [
    ("XPinPerfTest.app", "XPin PerfTest.app", "local.xpinperftest.monitor"),
    ("XPinChargeTest.app", "XPin ChargeTest.app", "com.xpin.chargetest"),
    ("XPin Thermal.app", "XPin Thermal.app", "local.xpin.thermal.c200")
]

func validate(_ app: URL, identifier: String) throws {
    let attributes = try files.attributesOfItem(atPath: app.path)
    guard attributes[.type] as? FileAttributeType == .typeDirectory,
          let info = NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist")),
          info["CFBundleIdentifier"] as? String == identifier,
          info["XPinBuildChannel"] as? String == "development" else {
        throw InstallError("无法确认是同一应用的开发版，拒绝覆盖或安装 \(app.path)")
    }
}

struct InstallError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

func install(_ source: URL, in folder: URL) throws {
    let input = source.lastPathComponent
    guard let product = products.first(where: { $0.archive == input || $0.installed == input }) else {
        throw InstallError("未知应用 \(input)")
    }
    let (archive, name, identifier) = product
    try validate(source, identifier: identifier)
    let target = folder.appendingPathComponent(name)
    let legacy = folder.appendingPathComponent(archive)
    let migrating = archive != name && files.fileExists(atPath: legacy.path)
    let replacing = files.fileExists(atPath: target.path)
    guard !(migrating && replacing) else {
        throw InstallError("\(folder.path) 中同时存在 \(archive) 和 \(name)，请确认保留哪一份。")
    }
    if migrating { try validate(legacy, identifier: identifier) }
    if replacing { try validate(target, identifier: identifier) }

    // Stage on the destination volume so the verified bundle can be swapped atomically.
    let work = folder.appendingPathComponent(".xpin-dev-\(UUID().uuidString)")
    try files.createDirectory(at: work, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer {
        do { try files.removeItem(at: work) }
        catch { fputs("无法清理临时目录 \(work.path)\n", stderr) }
    }
    let staged = work.appendingPathComponent(name)
    try files.copyItem(at: source, to: staged)
    try validate(staged, identifier: identifier)
    let check = Process()
    check.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
    check.arguments = ["--verify", "--deep", "--strict", staged.path]
    try check.run()
    check.waitUntilExit()
    guard check.terminationStatus == 0 else { throw InstallError("\(name) 签名校验失败") }

    if replacing { try validate(target, identifier: identifier) }
    if migrating {
        try validate(legacy, identifier: identifier)
        guard renamex_np(legacy.path, target.path, UInt32(RENAME_EXCL)) == 0 else {
            throw InstallError("无法将 \(archive) 更名为 \(name)（\(String(cString: strerror(errno)))）")
        }
    }
    let flags = UInt32(replacing || migrating ? RENAME_SWAP : RENAME_EXCL)
    guard renamex_np(staged.path, target.path, flags) == 0 else {
        let reason = String(cString: strerror(errno))
        if migrating && renamex_np(target.path, legacy.path, UInt32(RENAME_EXCL)) != 0 {
            throw InstallError("安装失败（\(reason)），旧版保留在 \(target.path)")
        }
        throw InstallError("无法安装到 \(target.path)（\(reason)）")
    }
    print("开发版已同步到 \(target.path)，正在运行的应用需重新打开后生效。")
}

do {
    let args = CommandLine.arguments
    guard args.count == 2 || args.count == 3 else { throw InstallError("用法：swift install-dev.swift 应用路径 [目标目录]") }
    try install(URL(fileURLWithPath: args[1]), in: URL(fileURLWithPath: args.count == 3 ? args[2] : "/Applications"))
} catch {
    fputs("开发版同步失败，\(error.localizedDescription)\n", stderr)
    exit(1)
}
