import Foundation
import Testing
@testable import XPinCore

private struct Phone: LinkDevice {
    let platform = DevicePlatform.android
    let name = "private-name"
    let id = "192.0.2.1:5555"
    let hardwareSerial: String? = "private-serial"
    let isWireless = false
    let state: String
}

@Test func diagnosticsUseSharedServerRules() throws {
    #expect(try SharedADBCheck.localPort([:]) == 5037)
    #expect(try SharedADBCheck.localPort(["ANDROID_ADB_SERVER_PORT": "5559"]) == 5559)
    for env in [["ADB_SERVER_SOCKET": "tcp:localhost:5559"], ["ANDROID_ADB_SERVER_PORT": "0"],
                ["ANDROID_ADB_SERVER_ADDRESS": "192.0.2.1"]] {
        #expect(throws: CommandError.self) { try SharedADBCheck.localPort(env) }
    }
    #expect(ConnectionDiagnostics.listenerPID("p4321\ncadb\n") == 4321)
    #expect(ConnectionDiagnostics.listenerPID("punknown\n") == nil)
}

@Test func compatibleListenerIsNotAConflict() {
    let owner = "adb · PID 12345 /Users/private-name/adb"
    let ok = ConnectionDiagnostics.comparison(client: 41, server: 41, port: 5037, local: owner)
    let conflict = ConnectionDiagnostics.comparison(client: 41, server: 39, port: 5037, local: owner)
    #expect(ok.level == .ok)
    #expect(conflict.level == .error)
    #expect(conflict.localOnly == owner)
    #expect(!conflict.report.contains("12345"))
    #expect(!conflict.report.contains("private-name"))
}

@Test func sharedADBDiagnosticsRespectTheAccessMethod() throws {
    let owner = "adb6738640040062014138"
    for name in ["adb", "ADB", owner] { #expect(ConnectionDiagnostics.isADBListener(name)) }
    for name in ["", "ad", "adb-helper", "adbd", "adbx3", "adb١", "adb3.py", "adb123456789012345678901"] {
        #expect(!ConnectionDiagnostics.isADBListener(name))
    }
    let server = try SharedADBCheck.version(Array("OKAY00040027".utf8))
    #expect(server == 39)
    #expect(throws: CommandError.self) { try SharedADBCheck.check(server: server, client: 41) }
    for reply in ["FAIL00040027", "OKAY0004+027", "OKAY00040000", "OKAY0004zzzz", "OKAY0004002"] {
        #expect(throws: CommandError.self) { try SharedADBCheck.version(Array(reply.utf8)) }
    }
    for version in [39, 41, 42, 38] {
        let row = ConnectionDiagnostics.comparison(client: 41, server: version, port: 5037, local: owner, directADB: true)
        #expect((row.level == .ok) == [39, 41].contains(version))
        #expect(row.detail.contains("服务端协议 \(version)"))
        #expect(!row.report.contains(owner))
    }
}

@Test func discoveryReportIsAnonymous() {
    let check = ConnectionDiagnostics(adb: nil, hdc: nil, helper: nil, wireless: nil,
                                      scanned: [Phone(state: "unauthorized"), Phone(state: "offline")],
                                      visible: [], incomplete: [.iPhone])
    let text = check.snapshot.map(\.report).joined()
    #expect(text.contains("USB 2"))
    #expect(text.contains("解锁"))
    #expect(text.contains("离线"))
    #expect(text.contains("查找不完整"))
    #expect(!text.contains("private"))
    #expect(!text.contains("192.0.2.1"))
}

@Test func diagnosticCategoriesPrioritizeIssuesAndKeepReportPrivate() {
    let recent = DiagnosticRow(.info, "最近查找", "USB 0", summary: "USB 0")
    let warning = DiagnosticRow(.warning, "配对", "未就绪")
    let failure = DiagnosticRow(.error, "共享 ADB", "不兼容", local: "privatePID")
    let group = DiagnosticSection(id: .android, rows: [recent, warning, failure])
    #expect(group.priority == 2)
    #expect(group.issues.count == 2)
    #expect(group.summary == "USB 0")
    #expect(group.report.contains("【Android】"))
    #expect(group.report.contains("不兼容"))
    #expect(!group.report.contains("privatePID"))
    #expect(DiagnosticSection(id: .iPhone, rows: [warning]).priority == 1)
    #expect(DiagnosticSection(id: .harmony, rows: [recent]).priority == 0)
}
