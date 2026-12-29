import SwiftUI

private typealias ThermalState<Value> = SwiftUI.State<Value>

/// Compact controls deliberately observe the camera independently of the phone
/// dashboard. A new thermal frame must not redraw all the phone's charts.
public struct ThermalControl: View {
    @ObservedObject private var session: ThermalSession
    private let testing: Bool
    private let configurable: Bool
    @ThermalState private var presenting = false

    public init(_ session: ThermalSession, testing: Bool, configurable: Bool = true) {
        self.session = session
        self.testing = testing
        self.configurable = configurable
    }

    public var body: some View {
        HStack(spacing: 8) {
            if !testing, let file = session.record { ThermalHistoryButton(file) }
            if configurable && (!testing || session.enabled) {
                Button { presenting = true } label: {
                    HStack(spacing: 5) {
                        Image(systemName: session.problem != nil ? "exclamationmark.triangle" : "viewfinder")
                        if testing {
                            Text(session.problem != nil ? "热像异常" : session.state == .paused ? "热像暂停" :
                                    session.latest == nil ? "连接热像" : "热像 · \(session.boxes.count) 框")
                        } else {
                            Text(session.enabled ? "热像 · \(session.boxes.count) 框" : "热像")
                        }
                    }
                    .foregroundStyle(session.problem != nil ? XPin.warning : session.enabled ? XPin.brand : .primary)
                    .lineLimit(1)
                }
                .buttonStyle(XPinButton())
                .help(session.problem ?? (testing ? "查看 C200 Pro 的实时热像和各框读数" : "预览热像、画框或关闭同步录制"))
                .sheet(isPresented: $presenting) {
                    if testing { ThermalLiveView(session: session) }
                    else { ThermalEditor(session: session) }
                }
            }
        }.fixedSize(horizontal: true, vertical: false)
    }
}

public struct ThermalLayoutButton: View {
    @StateObject private var session = ThermalSession()
    @ThermalState private var presenting = false
    public init() {}
    public var body: some View {
        Button { presenting = true } label: { Label("设置测温框", systemImage: "viewfinder") }
            .buttonStyle(XPinButton())
            .help("只需连接热像仪即可预览和画框，布局可在性能、充电测试中复用")
            .sheet(isPresented: $presenting) { ThermalEditor(session: session, layoutOnly: true) }
    }
}

public struct ThermalHistoryButton: View {
    let file: ThermalRecord
    @ThermalState private var showing = false
    let initialUS: Int64
    public init(_ file: ThermalRecord) { self.init(file, initialUS: 0) }
    init(_ file: ThermalRecord, initialUS: Int64) {
        self.file = file
        self.initialUS = initialUS
    }
    public var body: some View {
        Button { showing = true } label: { Label("热像回放", systemImage: "play.rectangle") }
            .fixedSize().buttonStyle(XPinButton()).help("查看完整热像、重新测温或导出 MP4 和温度表")
            .sheet(isPresented: $showing) { ThermalReplayView(file: file, initialUS: initialUS) }
    }
}

public struct ThermalReadouts: View {
    @ObservedObject private var session: ThermalSession
    public init(_ session: ThermalSession) { self.session = session }

    public var body: some View {
        if let issue = session.problem {
            HStack(spacing: 8) {
                Label(issue, systemImage: "exclamationmark.triangle").lineLimit(2).help(issue)
                if session.active, session.state == .unavailable {
                    Button("重试", action: session.retry).buttonStyle(.link)
                }
            }.font(.caption).foregroundStyle(XPin.warning)
        } else if session.recording, let update = session.latest {
            HStack(spacing: 12) {
                Label("框内最高", systemImage: "record.circle").font(.caption.weight(.medium)).foregroundStyle(XPin.brand)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 15) {
                        ForEach(Array(session.boxes.enumerated()), id: \.element.id) { i, zone in
                            HStack(spacing: 5) {
                                ThermalBadge(zone: zone)
                                Text(zone.name).lineLimit(1).frame(maxWidth: 108).help(zone.name)
                                if update.values.indices.contains(i) {
                                    Text(degrees(update.values[i].maxC) + " ℃").fontWeight(.semibold).monospacedDigit()
                                }
                            }
                        }
                    }
                }.frame(height: 23)
            }.font(.system(size: 12))
        }
    }
}

private struct ThermalEditor: View {
    @ObservedObject var session: ThermalSession
    var layoutOnly = false

    var body: some View {
        ThermalRegionEditor(layout: session.layout, layoutOnly: layoutOnly, selected: session.boxes,
                            frame: session.latest?.frame.reading, problem: session.problem,
                            retry: session.retry, apply: session.configure)
            .onAppear { session.preview() }
            .onDisappear { session.closePreview() }
    }
}
