import SwiftUI

private typealias SidebarState<T> = SwiftUI.State<T>

/// Only view state is shared. Clients keep their own transports and capture lifetimes.
public struct DeviceSections<Online: View, Peer: View, Browser: View, Live: View, Saved: View, Tools: View>: View {
    private enum Kind { case connected, recording, saved }
    private let connected, checking, live, saved: [String]
    private let peers: [WirelessPeer]
    private let selection: String?
    private let message: String
    private let onlineRows: () -> Online
    private let peerRow: (WirelessPeer) -> Peer
    private let browser: () -> Browser
    private let liveRows: () -> Live
    private let savedRows: () -> Saved
    private let tools: () -> Tools
    @Binding private var showHistory: Bool

    public init(connected: [String], checking: [String] = [], peers: [WirelessPeer],
                live: [String], saved: [String], selection: String? = nil, message: String,
                showHistory: Binding<Bool>,
                @ViewBuilder online: @escaping () -> Online,
                @ViewBuilder peer: @escaping (WirelessPeer) -> Peer,
                @ViewBuilder browser: @escaping () -> Browser,
                @ViewBuilder monitoring: @escaping () -> Live,
                @ViewBuilder records: @escaping () -> Saved,
                @ViewBuilder tools: @escaping () -> Tools) {
        self.connected = connected
        self.checking = checking
        self.peers = peers
        self.live = live
        self.saved = saved
        self.selection = selection
        self.message = message
        _showHistory = showHistory
        onlineRows = online
        peerRow = peer
        self.browser = browser
        liveRows = monitoring
        savedRows = records
        self.tools = tools
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @SidebarState private var contentHeights: [Kind: CGFloat] = [:]

    private var connectionAnimation: Animation? {
        reduceMotion ? nil : .easeInOut(duration: 0.24)
    }

    public var body: some View {
        GeometryReader { geometry in
            let peerHeight = peers.isEmpty ? CGFloat.zero : min(height(min(5, peers.count)), max(60, geometry.size.height * 0.19))
            // The headings stay visible even with a large lab of phones.
            // Leave at least one full row in each list at the minimum height.
            let hasSaved = !saved.isEmpty
            let compact = !peers.isEmpty && geometry.size.height < 600
            let spacing: CGFloat = compact ? 10 : 16
            let inset: CGFloat = compact ? 14 : 24
            let sections: CGFloat = hasSaved ? 4 : 3
            let headings = sections * 26 + (sections - 1) * (2 * spacing + 1)
            let rowSpace = max(174, geometry.size.height - inset * 2 - headings - peerHeight)
            let savedHeight = hasSaved ? min(max(height(saved.count), contentHeights[.saved] ?? 0), rowSpace * 0.25) : 0
            let remaining = rowSpace - savedHeight
            let connectedHeight = height(connected.count + checking.count)
                + (checking.isEmpty ? 0 : 26)
                + (message.isEmpty ? 0 : 38)
            let liveHeight = max(height(live.count), contentHeights[.recording] ?? 0)
            let first = min(max(connectedHeight, contentHeights[.connected] ?? 0), remaining - min(liveHeight, remaining * 0.48))
            VStack(alignment: .leading, spacing: spacing) {
                group("已连接", connected, type: .connected, height: first,
                      empty: "暂无已连接设备")
                Divider().padding(.horizontal, 8)
                historySection(peers, height: peerHeight)
                Divider().padding(.horizontal, 8)
                group("监控中", live, type: .recording,
                      height: min(liveHeight, remaining - first), empty: "暂无监控任务")
                if hasSaved {
                    Divider().padding(.horizontal, 8)
                    group("测试记录", saved, type: .saved, height: max(savedHeight, rowSpace - first - liveHeight))
                        .sidebarTransition()
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, inset)
            // Key transitions to membership, not polling, hover, or live samples.
            .animation(connectionAnimation, value: connected)
            .animation(connectionAnimation, value: checking)
            .animation(connectionAnimation, value: peers.prefix(5).map(\.id))
            .animation(connectionAnimation, value: live)
            .animation(connectionAnimation, value: saved)
            .animation(connectionAnimation, value: message.isEmpty)
            .animation(connectionAnimation, value: first)
        }
    }

    private func historySection(_ peers: [WirelessPeer], height: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 6) {
                Text("历史设备").font(.system(size: 13, weight: .semibold))
                Text("\(peers.count)").font(.system(size: 11, weight: .semibold, design: .rounded))
                    .padding(.horizontal, 6).frame(height: 17)
                    .background(Color.primary.opacity(0.065), in: Capsule())
                Spacer(minLength: 2)
                Button("查看全部") { showHistory = true }
                    .buttonStyle(.plain).font(.caption).foregroundStyle(XPin.brand)
                    .popover(isPresented: $showHistory) { browser() }
            }
            .foregroundStyle(XPin.muted)
            .padding(.horizontal, 9)
            if !peers.isEmpty {
                ScrollView {
                    VStack(spacing: 5) {
                        ForEach(Array(peers.prefix(5))) { peer in
                            peerRow(peer)
                                .sidebarTransition()
                        }
                    }
                }
                .scrollIndicators(.never, axes: .vertical)
                .frame(height: height)
                .sidebarTransition()
            }
        }
    }

    private func height(_ count: Int) -> CGFloat {
        count == 0 ? 32 : CGFloat(count) * 63 - 5
    }

    private func group(_ title: String, _ monitors: [String], type: Kind,
                       height: CGFloat, empty: String = "") -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 7) {
                Text(title).font(.system(size: 13, weight: .semibold))
                Text("\(monitors.count)").font(.system(size: 11, weight: .semibold, design: .rounded))
                    .padding(.horizontal, 6).frame(height: 17)
                    .background(Color.primary.opacity(0.065), in: Capsule())
                Spacer()
                if type == .connected {
                    tools()
                }
            }
            .foregroundStyle(type == .recording && !monitors.isEmpty ? XPin.brand : XPin.muted)
            .padding(.horizontal, 9)

            ScrollViewReader { reader in
                ScrollView {
                    VStack(alignment: .leading, spacing: 5) {
                        if monitors.isEmpty && (type != .connected || checking.isEmpty) {
                            Text(empty)
                                .font(.system(size: 12)).foregroundStyle(XPin.muted.opacity(0.78))
                                .padding(.horizontal, 9).frame(height: 32)
                        }
                        switch type {
                        case .connected:
                            onlineRows()
                            if !message.isEmpty {
                                Text(message).font(.caption).foregroundStyle(XPin.muted)
                                    .fixedSize(horizontal: false, vertical: true).padding(.horizontal, 9)
                            }
                        case .recording: liveRows()
                        case .saved: savedRows()
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background {
                        GeometryReader { content in
                            Color.clear
                                .onAppear { contentHeights[type] = content.size.height }
                                .onChange(of: content.size.height) { contentHeights[type] = $0 }
                        }
                    }
                }
                .scrollIndicators(type == .saved ? .never : .automatic, axes: .vertical)
                .frame(height: height)
                .onAppear {
                    if let id = selection { reader.scrollTo(id) }
                }
                .onChange(of: selection) { id in
                    if let id { reader.scrollTo(id) }
                }
                .onChange(of: monitors) { _ in
                    if let id = selection { reader.scrollTo(id) }
                }
            }
        }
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
            Text("历史设备 · \(matches.count)").font(.headline)
            TextField("搜索设备名称、平台或地址", text: $query)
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
