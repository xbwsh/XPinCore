import Foundation
import Testing
@testable import XPinCore

@Test func connectedDeviceSummaryReflectsRowsOnly() {
    let empty = SidebarDeviceSummary(connected: 0, checking: 0, pending: 0)
    #expect(empty.title == "已连接")
    #expect(empty.count == 0)
    #expect(empty.emptyMessage == "暂无已连接设备")
    let onlyNew = SidebarDeviceSummary(connected: 0, checking: 0, pending: 0, discovered: 2)
    #expect(onlyNew.count == 0 && onlyNew.discovered == 2 && onlyNew.emptyMessage == nil)
    let mixed = SidebarDeviceSummary(connected: 1, checking: 0, pending: 0, discovered: 2)
    #expect(mixed.title == "已连接" && mixed.count == 1 && mixed.discovered == 2)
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
    var transport: String? { isWireless ? "Wi-Fi" : "USB" }
    var physicalID: String { ConnectionHistory.sidebarIdentity(self) ?? id }
}

@Test func unverifiedWirelessListingKeepsOnlyTheHistoryAction() throws {
    let wifi = CardPhone(id: "192.168.1.12:5555", hardwareSerial: "unit", isWireless: true)
    let peer = try #require(WirelessPeer(wifi))
    var raw = wifi
    raw.hardwareSerial = nil
    raw.name = "25079RPDCC"
    let candidates = ConnectionHistory.sidebarCandidates([raw], active: [], history: [peer])
    #expect(candidates.isEmpty)
    #expect(ConnectionHistory.sidebarPeers([peer], displayed: candidates) == [peer])
    #expect(ConnectionHistory.probe(peer, services: "", visible: [raw]) == .result(.unverified))
    #expect(ConnectionHistory.sidebarStatus(peer, last: .reachable, listed: true, detached: false, visible: [raw]) == .unverified)
    #expect(ConnectionHistory.sidebarStatus(peer, last: .connecting, listed: true, detached: false, visible: [raw]) == .connecting)
    #expect(ConnectionHistory.sidebarStatus(peer, last: .unverified, listed: false, detached: false, visible: [CardPhone]()) == .offline)
    #expect(LinkAvailability.unverified.action == .connect)
    #expect(ConnectionHistory.savedName(raw, in: [peer]) == nil)
    #expect(WirelessPeer.verified(raw) == nil)
    #expect(ConnectionHistory.sidebarCandidates([raw], active: [], history: []).count == 1)
    let otherPort = CardPhone(id: "192.168.1.12:45678", isWireless: true)
    #expect(ConnectionHistory.sidebarCandidates([otherPort], active: [], history: [peer]).count == 1)
    var harmony = raw
    harmony.platform = .harmonyOS
    #expect(ConnectionHistory.sidebarCandidates([harmony], active: [], history: [peer]).count == 1)
    #expect(ConnectionHistory.probe(peer, services: "", visible: [harmony]) == .endpoint(peer.address))
    let discarded = ConnectionHistory.forgottenListings([raw, harmony, otherPort], previous: [peer], current: [])
    #expect(discarded.map(\.platform) == [.android] && discarded.first?.id == peer.address)
    raw.hardwareSerial = "replacement"
    #expect(ConnectionHistory.sidebarCandidates([raw], active: [], history: [peer]).count == 1)
    #expect(ConnectionHistory.sidebarPeers([peer], displayed: [raw]) == [peer])
    #expect(ConnectionHistory.probe(peer, services: "", visible: [raw]) == .result(.changed))
    #expect(ConnectionHistory.sidebarStatus(peer, last: .reachable, listed: true, detached: false, visible: [raw]) == .changed)
    #expect(ConnectionHistory.forgottenListings([raw], previous: [peer], current: []).isEmpty)
    #expect(ConnectionHistory.savedName(raw, in: [peer]) == nil)
}

@Test func labelsSurviveIncompleteMetadataWithoutCrossingDevices() throws {
    for (platform, name, model) in [(DevicePlatform.android, "REDMI K90 Pro Max", "25102RKBEC"),
                                    (.harmonyOS, "HUAWEI Mate 90 Pro Max 典藏版", "CMM-AL10"),
                                    (.iPhone, "自定义名称", "iPhone19,7")] {
        let phone = CardPhone(id: platform == .iPhone ? "wifi:one" : "192.168.1.11:5555", platform: platform,
                              hardwareSerial: "one", name: name, modelCode: model, isWireless: true)
        let old = try #require(WirelessPeer(phone))
        var incomplete = phone
        incomplete.name = platform.rawValue
        incomplete.modelCode = nil
        let generic = try #require(WirelessPeer(incomplete))
        #expect(ConnectionHistory.merging([generic], into: [old]) == [old])
        incomplete.name = model
        let code = try #require(WirelessPeer(incomplete))
        #expect(ConnectionHistory.merging([code], into: [old]) == [old])
        #expect(ConnectionHistory.savedName(incomplete, in: [old]) == name)
        incomplete.name = "新名称"
        let renamed = try #require(WirelessPeer(incomplete))
        #expect(ConnectionHistory.merging([renamed], into: [old]).first?.name == "新名称")
    }
    let data = Data(#"[{"platform":"Android","serial":"abc","name":"Old","address":"192.168.1.1:5555","paused":false}]"#.utf8)
    let legacy = try JSONDecoder().decode([WirelessPeer].self, from: data)
    #expect(legacy.first?.name == "Old" && legacy.first?.modelCode == nil)
}

@Test func appleCardsUseModelBeforeAddingAnIdentifier() throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    defaults.set("iPhone19,7", forKey: "iosInfo.model.ABC11111111")
    #expect(AppleModel.cachedCode("ABC11111111", defaults: defaults) == "iPhone19,7")
    #expect(AppleModel.cachedCode("DEF11111111", defaults: defaults) == nil)
    let first = CardPhone(id: "wifi:ABC11111111", platform: .iPhone, name: "iPhone", modelCode: "iPhone19,7", isWireless: true)
    let second = CardPhone(id: "wifi:DEF22222222", platform: .iPhone, name: "iPhone", modelCode: "iPhone19,2", isWireless: true)
    let pair = [first, second]
    let firstName = first.cardName(among: pair)
    let secondName = second.cardName(among: pair)
    #expect(["iPhone 18 Pro Max", "iPhone19,7"].contains(firstName))
    #expect(["iPhone 18 Pro", "iPhone19,2"].contains(secondName))
    let usb = CardPhone(id: "ABC11111111", platform: .iPhone, name: "iPhone", modelCode: "iPhone19,7")
    let grouped = ConnectionHistory.sidebarCandidates([usb, first, second], active: [], history: [])
    #expect(grouped.map(\.id) == pair.map(\.id))
    #expect(ConnectionHistory.sidebarCandidates(pair, active: [usb], history: []).map(\.id) == [second.id])
    var unknown = first, other = second
    unknown.modelCode = nil
    other.modelCode = nil
    #expect(unknown.cardName(among: [unknown, other]) == "iPhone（机型待识别） #1")
    #expect(other.cardName(among: [unknown, other]) == "iPhone（机型待识别） #2")
    other.modelCode = first.modelCode
    #expect(first.cardName(among: [first, other]) == firstName + " · 11111111")
    let saved = try #require(WirelessPeer(first))
    let anotherModel = try #require(WirelessPeer(second))
    let sameModel = try #require(WirelessPeer(other))
    #expect(saved.cardName(among: [saved, anotherModel]) == firstName)
    #expect(saved.cardName(among: [saved, sameModel]) == firstName + " · 11111111")
    #expect(sameModel.cardName(among: [saved, sameModel]) == firstName + " · 22222222")
    #expect(saved.matches(firstName))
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
