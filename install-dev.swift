import Darwin
import Foundation

let files = FileManager.default
let identifiers = [
    "XPinPerfTest.app": "local.xpinperftest.monitor",
    "XPinChargeTest.app": "com.xpin.chargetest"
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
    let name = source.lastPathComponent
    guard let identifier = identifiers[name] else { throw InstallError("未知应用 \(name)") }
    try validate(source, identifier: identifier)
    let target = folder.appendingPathComponent(name)
    let replacing = files.fileExists(atPath: target.path)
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
    guard renamex_np(staged.path, target.path, UInt32(replacing ? RENAME_SWAP : RENAME_EXCL)) == 0 else {
        throw InstallError("无法安装到 \(target.path)（\(String(cString: strerror(errno)))）")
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
