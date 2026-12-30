import Foundation
import Testing
@testable import XPinCore

@Test func versionsForSupport() {
    let info = VersionInfo(info: ["CFBundleDisplayName": "XPinTest", "CFBundleShortVersionString": "1.2.3",
                                  "XPinBuildChannel": "development", "XPinSourceRevision": "0123456789abcd-dirty"],
                           core: ["Version": "v0.0.2-dev", "Revision": "1234567890（含本地修改）"])
    #expect(info.appVersion == "1.2.3-dev")
    #expect(info.development)
    #expect(info.appRevision == "0123456789（含本地修改）")
    #expect(info.updateBlockReason != nil)
    #expect(info.report.contains("XPinTest v1.2.3-dev（开发版）"))
    #expect(info.report.contains("XPinCore v0.0.2-dev · 1234567890（含本地修改）"))
    #expect(info.report.contains("macOS"))
    let release = VersionInfo(info: ["CFBundleShortVersionString": "1.2.3", "XPinBuildChannel": "release"], core: [:])
    #expect(release.appVersion == "1.2.3")
    #expect(!release.development)
    #expect(release.updateBlockReason == nil)
    #expect(release.channel == "正式版")
    #expect(release.coreVersion == "未知")
    let unstamped = VersionInfo(info: [:], core: [:])
    #expect(unstamped.appVersion == "dev")
    #expect(unstamped.updateBlockReason != nil)
}

private enum LocalBuild: UpdateConfiguration {
    static let application = "XPinLocalTest"
    static let architecture = "arm64"
    static var root: URL { fatalError("开发版不应暂存在线更新") }
    static var repository: String { fatalError("开发版不应查询 GitHub") }
    static var giteeRepository: String { fatalError("开发版不应查询 Gitee") }
    static let updatePublicKeyBase64 = ""
    static let defaultAPIMirrors: [String] = []
    static let defaultDownloadMirrors: [String] = []
    static func validate(_ app: URL, version: String?) throws -> String {
        fatalError("开发版不应安装在线更新")
    }
}

@Test @MainActor func unstampedTestHostCannotReceiveReleases() async throws {
    // SwiftPM's test host, like a local Xcode build, has no release stamp.
    #expect(UpdateService<LocalBuild>.isDevelopment)
    let check = await UpdateService<LocalBuild>.checkForUpdates()
    #expect(check.release == nil)
    let reason = try #require(UpdateInstaller<LocalBuild>.installBlockReason())
    #expect(check.github.error == reason)
    #expect(check.gitee.error == reason)
}
