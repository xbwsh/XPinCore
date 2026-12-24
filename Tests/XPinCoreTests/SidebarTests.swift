import Foundation
import Testing
@testable import XPinCore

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
