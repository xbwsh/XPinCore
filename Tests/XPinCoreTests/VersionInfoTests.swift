import Testing
@testable import XPinCore

@Test func versionsForSupport() {
    let info = VersionInfo(info: ["CFBundleDisplayName": "XPinTest", "CFBundleShortVersionString": "1.2.3",
                                  "XPinBuildChannel": "development"],
                           core: ["Version": "v0.0.2-dev", "Revision": "1234567890（含本地修改）"])
    #expect(info.appVersion == "1.2.3-dev")
    #expect(info.report.contains("XPinTest v1.2.3-dev（开发版）"))
    #expect(info.report.contains("XPinCore v0.0.2-dev · 1234567890（含本地修改）"))
    #expect(info.report.contains("macOS"))
    let release = VersionInfo(info: ["CFBundleShortVersionString": "1.2.3", "XPinBuildChannel": "release"], core: [:])
    #expect(release.appVersion == "1.2.3")
    #expect(release.channel == "正式版")
    #expect(release.coreVersion == "未知")
    #expect(VersionInfo(info: [:], core: [:]).appVersion == "dev")
}
