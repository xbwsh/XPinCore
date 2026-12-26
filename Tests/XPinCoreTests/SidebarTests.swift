import Foundation
import Testing
@testable import XPinCore

@Test func connectedDeviceSummaryReflectsRowsOnly() {
    let empty = SidebarDeviceSummary(connected: 0, checking: 0, pending: 0)
    #expect(empty.title == "已连接")
    #expect(empty.count == 0)
    #expect(empty.emptyMessage == "暂无已连接设备")
    for (connected, checking, pending, title) in [(1, 0, 0, "已连接"), (0, 1, 0, "当前设备"),
                                                   (0, 0, 1, "待连接"), (1, 1, 1, "当前设备")] {
        let rows = SidebarDeviceSummary(connected: connected, checking: checking, pending: pending)
        #expect(rows.title == title)
        #expect(rows.count == connected + checking + pending)
        #expect(rows.emptyMessage == nil)
    }
}

@Test func historyButtonLabelsRespectConnectionIntent() {
    for state in [LinkAvailability.waiting, .unknown, .usbRequired, .unavailable, .failed, .changed] {
        #expect(state.action.presentation.title == "查找")
        #expect(!state.action.requestsConnection)
    }
    #expect(LinkAvailability.detached.action.presentation.title == "重连")
    #expect(LinkAvailability.reachable.action.presentation.title == "连接")
    #expect(LinkAvailability.authorization.action.presentation.title == "查看指引")
    #expect(LinkAvailability.checking.action == .busy)
    #expect(LinkAvailability.connecting.action == .busy)
}

@Test func sidebarFiltersCombine() {
    let app = SidebarRecord(1, id: UUID(), date: Date(), devices: ["荣耀 WIN RT"],
                            status: .modified, keywords: ["微博", "com.sina.weibo"])
    #expect(app.matches(query: "SINA", device: "荣耀 WIN RT", status: .modified))
    #expect(app.matches(query: "微博", device: nil, status: nil))
    #expect(!app.matches(query: "微博", device: nil, status: .exported))
    #expect(!app.matches(query: "微博", device: "iPhone", status: nil))
    let charge = SidebarRecord(2, id: UUID(), date: Date(), devices: ["荣耀 WIN RT", "iPhone"],
                               status: .partial)
    #expect(charge.matches(query: "phone", device: "iPhone", status: .partial))
    #expect(!charge.matches(query: "", device: nil, status: .exported))
    #expect(charge.matches(query: "", device: nil, status: nil))
}

@Test func deletingRecordsKeepsStableRowsAndRemovesEmptyDays() {
    let today = Calendar.current.startOfDay(for: Date())
    let yesterday = Calendar.current.date(byAdding: .day, value: -1, to: today)!
    let rows = [today, today, today, yesterday].map {
        SidebarRecord("微博", id: UUID(), date: $0, devices: ["荣耀"], status: .pending)
    }
    let ids = RecordLine.grouped(rows).map(\.id)
    #expect(RecordLine.grouped([rows[0], rows[2], rows[3]]).map(\.id) == ids.filter { $0 != .record(rows[1].id) })
    #expect(RecordLine.grouped([rows[3]]).map(\.id) == [.day(yesterday), .record(rows[3].id)])
    #expect(RecordLine<String>.grouped([]).isEmpty)
}

private struct CardPhone: DeviceCardDevice {
    let id: String
    var platform = DevicePlatform.android
    var hardwareSerial: String?
    var name = "REDMI K Pad"
    var modelCode: String? = "25079RPDCC"
    var state = "device"
    var isWireless = false
    var physicalID: String { hardwareSerial ?? id }
}

@Test func cardNamesReflectOnlyVisiblePhysicalDevices() {
    let first = CardPhone(id: "ABC12345678")
    let second = CardPhone(id: "XYZ87654321")
    let same = CardPhone(id: "192.0.2.1:5555", hardwareSerial: first.id, isWireless: true)
    let other = CardPhone(id: "OTHER", name: "Other", modelCode: "OTHER")
    #expect(first.cardName(among: [first]) == "REDMI K Pad")
    #expect(first.cardName(among: [first, other, same]) == "REDMI K Pad")
    #expect(first.cardName(among: [first, second]) == "REDMI K Pad · 12345678")
    #expect(same.cardName(among: [same, second]) == "REDMI K Pad · 12345678")
    #expect(second.cardName(among: [second, first]) == "REDMI K Pad · 87654321")
    #expect(second.cardName(among: [second]) == "REDMI K Pad")
    let collision = CardPhone(id: "XYZ12345678")
    let pair = [first, collision]
    #expect(first.cardName(among: pair) != collision.cardName(among: pair))
    let unverified = CardPhone(id: "192.0.2.2:5555", isWireless: true)
    #expect(!unverified.cardName(among: [first, unverified]).contains("5555"))
}

@Test func pendingCardActionsFollowTransportAndApp() {
    #expect(DeviceCardAction(wireless: false, requiresWiFi: false).rawValue == "有线连接")
    #expect(DeviceCardAction(wireless: false, requiresWiFi: true).rawValue == "转无线")
    for requiresWiFi in [true, false] {
        #expect(DeviceCardAction(wireless: true, requiresWiFi: requiresWiFi).rawValue == "无线连接")
    }
}
