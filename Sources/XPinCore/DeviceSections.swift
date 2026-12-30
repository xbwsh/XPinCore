import SwiftUI

private typealias SidebarState<T> = SwiftUI.State<T>

public struct DeviceCheckIndicator: View {
    public init() {}

    public var body: some View {
        HStack(spacing: 4) {
            ProgressView().controlSize(.mini).accessibilityHidden(true)
            Text("检测中")
        }
        .font(.caption).foregroundStyle(XPin.muted).fixedSize()
    }
}

public enum SidebarExport: String, CaseIterable {
    case pending = "未导出", exported = "已导出", partial = "部分导出"
    case modified = "待重新导出", unknown = "状态未知", exporting = "导出中"
}

public struct SidebarRecord<Item>: Identifiable {
    public let id: UUID
    let item: Item
    let date: Date
    let devices: [String]
    let status: SidebarExport
    let keywords: [String]

    public init(_ item: Item, id: UUID, date: Date, devices: [String], status: SidebarExport,
                keywords: [String] = []) {
        self.item = item
        self.id = id
        self.date = date
        self.devices = devices
        self.status = status
        self.keywords = keywords
    }

    func matches(query: String, device: String?, status: SidebarExport?) -> Bool {
        (device == nil || devices.contains { $0 == device }) &&
        (status == nil || self.status == status) &&
        (query.isEmpty || (keywords + devices).contains { $0.localizedCaseInsensitiveContains(query) })
    }
}

// Each lazy stack element owns exactly one layout slot, including day headings.
enum RecordLine<Item>: Identifiable {
    enum ID: Hashable { case day(Date), record(UUID) }
    case day(Date), record(SidebarRecord<Item>)

    var id: ID {
        switch self {
        case .day(let date): .day(date)
        case .record(let entry): .record(entry.id)
        }
    }

    static func grouped(_ records: [SidebarRecord<Item>]) -> [Self] {
        let calendar = Calendar.current
        let days = Dictionary(grouping: records) { calendar.startOfDay(for: $0.date) }
        return days.keys.sorted(by: >).flatMap { day in
            [Self.day(day)] + days[day, default: []].map(Self.record)
        }
    }
}

private extension View {
    // Keep selection and hover animations inside the moving row.
    @ViewBuilder func recordGeometry() -> some View {
        if #available(macOS 14, *) {
            geometryGroup()
                .transition(.asymmetric(insertion: .identity, removal: .modifier(
                    active: SlideAway(amount: 1), identity: SlideAway(amount: 0)
                ).animation(.easeIn(duration: 0.16))))
        } else {
            transition(.identity)
        }
    }

    // Only structural list updates should override the native popover transaction.
    @ViewBuilder func recordLayout<ID: Equatable>(_ ids: [ID], animateDeletion: Bool) -> some View {
        if #available(macOS 14, *) {
            transaction(value: ids) { transaction in
                transaction.animation = nil
                transaction.disablesAnimations = !animateDeletion
            }
        } else {
            self
        }
    }
}

private struct SlideAway: AnimatableModifier {
    var amount: CGFloat
    var animatableData: CGFloat {
        get { amount }
        set { amount = newValue }
    }
    func body(content: Content) -> some View {
        content.offset(x: -250 * amount).opacity(1 - amount)
    }
}

struct SidebarDeviceSummary {
    let count: Int
    let discovered: Int
    let title: String
    var emptyMessage: String? { count + discovered == 0 ? "暂无已连接设备" : nil }

    init(connected: Int, checking: Int, pending: Int, discovered: Int = 0) {
        count = connected + checking + pending
        self.discovered = discovered
        if pending > 0 && connected + checking == 0 {
            title = "待连接"
        } else {
            title = checking + pending > 0 ? "当前设备" : "已连接"
        }
    }
}

/// The tabs own presentation state only. Active readers live in the clients.
public struct DeviceSections<Item, Online: View, Discovery: View, Peer: View, Browser: View, Live: View, Saved: View, Tools: View>: View {
    private let devices: SidebarDeviceSummary
    private let live: Int
    private let saved: [SidebarRecord<Item>]
    private let peerCount: Int
    private let visiblePeers: [WirelessPeer]
    private let recentFirst: Bool
    private let selection: UUID?
    private let message: String
    private let onShowDevices: () -> Void
    private let onlineRows: () -> Online
    private let discoveryRows: () -> Discovery
    private let peerRow: (WirelessPeer) -> Peer
    private let browser: () -> Browser
    private let liveRows: () -> Live
    private let savedRow: (Item) -> Saved
    private let tools: () -> Tools
    @Binding private var showHistory: Bool
    @Binding private var showAnalysis: Bool
    private let analysis: AnalysisSidebar?
    @AppStorage("sidebar.historyExpanded") private var expanded = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @SidebarState private var previousCount = 0
    @SidebarState private var records = false
    @SidebarState private var query = ""
    @SidebarState private var showingFilters = false
    @SidebarState private var device: String?
    @SidebarState private var status: SidebarExport?

    public init(connected: Int, checking: Int = 0, pending: Int = 0, discovered: Int = 0,
                peers: [WirelessPeer], discoveredPeerIDs: Set<String> = [], live: Int,
                saved: [SidebarRecord<Item>], selection: UUID? = nil, message: String,
                showHistory: Binding<Bool>, onShowDevices: @escaping () -> Void = {}, recentFirst: Bool = false,
                showAnalysis: Binding<Bool> = .constant(false), analysis: AnalysisSidebar? = nil,
                @ViewBuilder online: @escaping () -> Online,
                @ViewBuilder discovery: @escaping () -> Discovery = { EmptyView() },
                @ViewBuilder peer: @escaping (WirelessPeer) -> Peer,
                @ViewBuilder browser: @escaping () -> Browser,
                @ViewBuilder monitoring: @escaping () -> Live,
                @ViewBuilder records: @escaping (Item) -> Saved,
                @ViewBuilder tools: @escaping () -> Tools) {
        devices = SidebarDeviceSummary(connected: connected, checking: checking, pending: pending, discovered: discovered)
        peerCount = peers.count
        // Keep the five shortcuts in place. A search must also reveal a match
        // farther down the history list without making the user open the browser.
        visiblePeers = Array(peers.prefix(5)) + peers.dropFirst(5).filter { discoveredPeerIDs.contains($0.id) }
        self.recentFirst = recentFirst
        self.live = live
        self.saved = saved
        self.selection = selection
        self.message = message
        _showHistory = showHistory
        _showAnalysis = showAnalysis
        self.analysis = analysis
        self.onShowDevices = onShowDevices
        onlineRows = online
        discoveryRows = discovery
        peerRow = peer
        self.browser = browser
        liveRows = monitoring
        savedRow = records
        self.tools = tools
    }

    private var page: SidebarPage {
        showAnalysis && analysis != nil ? .analysis : (records ? .records : .devices)
    }

    public var body: some View {
        VStack(spacing: 12) {
            SidebarTabs(page: Binding(get: { page }, set: { target in
                showAnalysis = target == .analysis
                if target != .analysis { records = target == .records }
            }), count: saved.count, hasAnalysis: analysis != nil)
                .padding(.horizontal, 2)

            ZStack(alignment: .top) {
                if page != .devices {
                    VStack(spacing: 12) {
                        if live > 0 {
                            Button { records = false; showAnalysis = false } label: {
                                HStack {
                                    Image(systemName: "waveform")
                                    Text("\(live) 台设备正在采集")
                                    Spacer()
                                    Image(systemName: "chevron.right")
                                }
                                .font(.caption.weight(.medium)).foregroundStyle(XPin.brand)
                                .padding(9).background(XPin.brand.opacity(0.09), in: RoundedRectangle(cornerRadius: 8))
                            }.buttonStyle(.plain).help("返回设备查看采集任务")
                        }
                        if showAnalysis, let analysis { analysis } else { recordList }
                    }
                    .transition(.opacity)
                } else {
                    VStack(spacing: 12) {
                        if #available(macOS 26, *) {
                            GlassEffectContainer(spacing: 4) { tools() }
                        } else {
                            tools()
                        }
                        deviceList
                    }
                    .transition(.opacity)
                }
            }
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.15), value: page)
        }
        .onChange(of: page) { if $0 == .devices { onShowDevices() } }
        .onChange(of: saved.isEmpty) { empty in
            if empty { query = ""; device = nil; status = nil }
        }
        .padding(.horizontal, 10).padding(.bottom, 8)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private func heading(_ title: String, _ count: Int) -> some View {
        HStack(spacing: 6) {
            Text(title).font(.system(size: 13, weight: .semibold))
            Text("\(count)").font(.caption.weight(.medium)).monospacedDigit()
                .padding(.horizontal, 6).frame(height: 17)
                .background(Color.primary.opacity(0.065), in: Capsule())
        }
    }

    private var deviceList: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                if live > 0 {
                    heading("监控中", live).foregroundStyle(XPin.brand).padding(.horizontal, 9)
                    liveRows()
                    Divider().padding(8)
                }
                if !message.isEmpty {
                    Label(message, systemImage: "exclamationmark.triangle")
                        .font(.caption).foregroundStyle(XPin.muted)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 9).padding(.vertical, 5)
                }
                if !recentFirst || devices.count > 0 || (devices.discovered == 0 && peerCount == 0) {
                    heading(devices.title, devices.count)
                        .foregroundStyle(XPin.muted).padding(.horizontal, 9)
                    onlineRows()
                    if let emptyMessage = devices.emptyMessage {
                        Text(emptyMessage)
                            .font(.callout).foregroundStyle(XPin.muted)
                            .lineLimit(1).minimumScaleFactor(0.9).padding(9)
                    }
                    if !recentFirst || devices.discovered > 0 || peerCount > 0 { Divider().padding(8) }
                }
                if devices.discovered > 0 {
                    heading("已发现", devices.discovered)
                        .foregroundStyle(XPin.muted).padding(.horizontal, 9)
                    discoveryRows()
                    if peerCount > 0 { Divider().padding(8) }
                }
                if !recentFirst || peerCount > 0 {
                    HStack {
                        if recentFirst {
                            heading("最近使用", peerCount).foregroundStyle(XPin.muted)
                        } else {
                            Button { expanded.toggle() } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: expanded ? "chevron.down" : "chevron.right")
                                        .font(.caption.weight(.semibold)).frame(width: 12)
                                    heading("已知设备", peerCount)
                                }
                            }.foregroundStyle(XPin.muted).accessibilityValue(expanded ? "已展开" : "已折叠")
                        }
                        Spacer()
                        Button("查看全部") { showHistory = true }
                            .font(.caption).foregroundStyle(XPin.brand)
                            .popover(isPresented: $showHistory) { browser() }
                    }
                    .buttonStyle(.plain).padding(.horizontal, 9)
                    if recentFirst || expanded {
                        ForEach(visiblePeers) { peerRow($0) }
                    }
                }
            }.padding(.vertical, 5).padding(.horizontal, 1)
        }.scrollIndicators(.never)
    }

    private var filterSummary: String {
        (device ?? "全部设备") + " · " + (status?.rawValue ?? "全部状态")
    }

    private func filters(names: [String]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("筛选记录").font(.headline)
                Spacer()
                Button("重置") { device = nil; status = nil }
                    .buttonStyle(.plain).foregroundStyle(XPin.brand)
                    .disabled(device == nil && status == nil)
            }
            LabeledContent("设备") {
                Picker("设备", selection: $device) {
                    Text("全部设备").tag(String?.none)
                    ForEach(names, id: \.self) { Text($0).tag(Optional($0)) }
                }.xpinFilterMenu(device ?? "全部设备")
            }
            LabeledContent("导出状态") {
                Picker("导出状态", selection: $status) {
                    Text("全部状态").tag(SidebarExport?.none)
                    ForEach(SidebarExport.allCases.filter { state in saved.contains { $0.status == state } || status == state }, id: \.self) {
                        Text($0.rawValue).tag(Optional($0))
                    }
                }.xpinFilterMenu(status?.rawValue ?? "全部状态")
            }
        }
        .labelsHidden().padding(16).frame(width: 288).xpinPanelSurface()
    }

    private var recordList: some View {
        let names = Set(saved.flatMap(\.devices)).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let filtered = saved.filter { $0.matches(query: text, device: device, status: status) }
        let lines = RecordLine.grouped(filtered)
        let deleting = previousCount == saved.count + 1
        let animateDeletion: Bool
        if #available(macOS 14, *) {
            animateDeletion = deleting && !reduceMotion
        } else {
            animateDeletion = false
        }
        let closeGap = Animation.easeInOut(duration: 0.20).delay(0.16)
        return VStack(spacing: 10) {
            HStack(spacing: 6) {
                let apps = saved.contains { !$0.keywords.isEmpty }
                XPinSearchField(apps ? "搜索应用或设备" : "搜索设备", text: $query)
                    .help(apps ? "搜索应用、包名或设备" : "搜索设备")
                let active = device != nil || status != nil
                Button { showingFilters.toggle() } label: {
                    Image(systemName: active ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                        .font(.system(size: 18)).foregroundStyle(active ? XPin.brand : XPin.muted)
                        .frame(width: 30, height: 32).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("筛选记录")
                .accessibilityValue(filterSummary)
                .help("筛选记录 · " + filterSummary)
                .popover(isPresented: $showingFilters, arrowEdge: .trailing) {
                    filters(names: names)
                }
            }
            .onChange(of: names) { list in
                if let device, !list.contains(device) { self.device = nil }
            }
            ScrollViewReader { reader in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        if filtered.isEmpty {
                            Text(saved.isEmpty ? "暂无测试记录" : "没有匹配的记录")
                                .font(.callout).foregroundStyle(XPin.muted)
                                .frame(maxWidth: .infinity).padding(.top, 24)
                            if !saved.isEmpty {
                                Button("清除筛选") { query = ""; device = nil; status = nil }
                                    .buttonStyle(.plain).foregroundStyle(XPin.brand)
                                    .frame(maxWidth: .infinity).padding(.top, 5)
                            }
                        }
                        ForEach(lines) { line in
                            VStack(alignment: .leading, spacing: 0) {
                                switch line {
                                case .day(let day):
                                    HStack(spacing: 8) {
                                        Text(dayLabel(day)).font(.caption.weight(.semibold)).foregroundStyle(XPin.muted)
                                        Rectangle().fill(XPin.line).frame(height: 1)
                                    }
                                    .padding(.horizontal, 9).padding(.top, 8).padding(.bottom, 3)
                                case .record(let entry):
                                    savedRow(entry.item)
                                }
                            }
                            .recordGeometry()
                        }
                    }
                    .animation(animateDeletion ? closeGap : nil, value: saved.count)
                    .padding(.horizontal, 1).padding(.bottom, 5)
                }
                .scrollIndicators(.never)
                .recordLayout(lines.map(\.id), animateDeletion: animateDeletion)
                .onAppear {
                    previousCount = saved.count
                    if let selection { reader.scrollTo(RecordLine<Item>.ID.record(selection)) }
                }
                .onChange(of: saved.count) { previousCount = $0 }
                .onChange(of: selection) { id in
                    if !deleting, let id, filtered.contains(where: { $0.id == id }) {
                        reader.scrollTo(RecordLine<Item>.ID.record(id))
                    }
                }
            }
        }
    }

    private func dayLabel(_ date: Date) -> String {
        if Calendar.current.isDateInToday(date) { return "今天" }
        if Calendar.current.isDateInYesterday(date) { return "昨天" }
        return date.formatted(.dateTime.year().month().day())
    }
}
private struct SidebarHighlight: ViewModifier {
    let selected: Bool
    @SidebarState private var hovered = false
    func body(content: Content) -> some View {
        content
            .background(selected ? XPin.brand.opacity(0.11) : Color.primary.opacity(hovered ? 0.05 : 0),
                        in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(selected ? XPin.brand.opacity(0.29) : .clear))
            .motion(selected)
            .motion(hovered, duration: 0.1)
            .onHover { hovered = $0 }
    }
}

public extension View {
    func sidebarHighlight(selected: Bool = false) -> some View {
        modifier(SidebarHighlight(selected: selected))
    }

    func sidebarTransition() -> some View {
        transition(.asymmetric(insertion: .opacity.combined(with: .offset(x: -10)),
                               removal: .opacity.combined(with: .offset(x: 10))))
    }
}

public struct DeviceHistorySearch<Row: View>: View {
    private let peers: [WirelessPeer]
    private let row: (WirelessPeer) -> Row
    @SidebarState private var query = ""

    public init(peers: [WirelessPeer], @ViewBuilder row: @escaping (WirelessPeer) -> Row) {
        self.peers = peers
        self.row = row
    }

    public var body: some View {
        let matches = peers.filter { $0.matches(query.trimmingCharacters(in: .whitespaces)) }
        VStack(alignment: .leading, spacing: 12) {
            Text("已知设备 · \(matches.count)").font(.headline)
            XPinSearchField("搜索设备名称、平台或地址", text: $query)
            ScrollView {
                LazyVStack(spacing: 5) {
                    if matches.isEmpty { Text("暂无匹配的离线设备").foregroundStyle(XPin.muted) }
                    ForEach(matches) { peer in
                        row(peer).help(peer.platform == .iPhone ? peer.name : peer.address)
                    }
                }
            }
        }
    }
}
