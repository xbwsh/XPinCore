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

/// A device-free preview uses the shared layout and never starts a phone test.
public struct ThermalLayoutPage: View {
    @StateObject private var session = ThermalSession()
    private let back: () -> Void

    public init(back: @escaping () -> Void) { self.back = back }

    public var body: some View {
        ThermalEditor(session: session, layoutOnly: true,
                      page: ThermalPageContext(backTitle: "返回连接", back: back, target: "测温框预览"))
    }
}

/// The phone monitor owns the recording. Navigating away only ends a preview.
public struct ThermalCapturePage: View {
    @ObservedObject private var session: ThermalSession
    private let testing: Bool
    private let page: ThermalPageContext

    public init(_ session: ThermalSession, testing: Bool, target: String, deviceName: String? = nil,
                otherDevices: [(name: String, session: ThermalSession)] = [],
                canRecord: Bool = true, back: @escaping () -> Void) {
        self.session = session
        self.testing = testing
        page = ThermalPageContext(backTitle: "返回性能", back: back, target: target, canRecord: canRecord,
                                  deviceName: deviceName, otherDevices: otherDevices.map { ($0.name, $0.session.boxes) })
    }

    public var body: some View {
        if !testing {
            ThermalEditor(session: session, page: page)
        } else if session.enabled {
            ThermalLiveView(session: session, page: page)
        } else {
            VStack(spacing: 14) {
                Image(systemName: "viewfinder").font(.system(size: 38)).foregroundStyle(XPin.brand)
                Text("本次性能测试未启用温枪采集").font(.title2.weight(.semibold))
                Text(page.target ?? "").lineLimit(1).foregroundStyle(XPin.muted)
                Text("下次测试前，请在「温枪采集」中勾选并绑定测温框。")
                Button(page.backTitle, action: page.back)
                    .buttonStyle(XPinButton()).keyboardShortcut(.cancelAction)
            }.padding(22).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

private struct ThermalReplayAction: EnvironmentKey {
    static let defaultValue: ((ThermalRecord, Int64) -> Void)? = nil
}

public extension View {
    /// Hosts with a dedicated workspace can route both record and analysis
    /// buttons to it, preserving the position selected on the analysis chart.
    func onThermalReplay(_ open: @escaping (ThermalRecord, Int64) -> Void) -> some View {
        environment(\.thermalReplayAction, open)
    }
}

private extension EnvironmentValues {
    var thermalReplayAction: ((ThermalRecord, Int64) -> Void)? {
        get { self[ThermalReplayAction.self] }
        set { self[ThermalReplayAction.self] = newValue }
    }
}

public struct ThermalReplayPage: View {
    private let file: ThermalRecord
    private let initialUS: Int64
    private let page: ThermalPageContext

    public init(_ file: ThermalRecord, initialUS: Int64 = 0, backTitle: String, deviceName: String? = nil,
                back: @escaping () -> Void) {
        self.file = file
        self.initialUS = initialUS
        page = ThermalPageContext(backTitle: backTitle, back: back, target: deviceName, deviceName: deviceName)
    }

    public var body: some View {
        ThermalReplayView(file: file, initialUS: initialUS, page: page)
    }
}

public struct ThermalHistoryButton: View {
    let file: ThermalRecord
    @Environment(\.thermalReplayAction) private var open
    @ThermalState private var showing = false
    let initialUS: Int64
    public init(_ file: ThermalRecord) { self.init(file, initialUS: 0) }
    init(_ file: ThermalRecord, initialUS: Int64) {
        self.file = file
        self.initialUS = initialUS
    }
    public var body: some View {
        Button {
            if let open { open(file, initialUS) } else { showing = true }
        } label: { Label(open == nil ? "热像回放" : "温枪回放", systemImage: "play.rectangle") }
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
        } else if session.recording, session.latest != nil {
            let temperatures = session.samplingPeaks ? session.sampledPeaks : session.latest?.values.map(\.maxC)
            HStack(spacing: 12) {
                Label(session.samplingPeaks ? "每秒最高" : "框内最高", systemImage: "record.circle")
                    .font(.caption.weight(.medium)).foregroundStyle(XPin.brand)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 15) {
                        ForEach(Array(session.boxes.enumerated()), id: \.element.id) { i, zone in
                            HStack(spacing: 5) {
                                ThermalBadge(zone: zone)
                                Text(zone.name).lineLimit(1).frame(maxWidth: 108).help(zone.name)
                                if let temperatures, temperatures.indices.contains(i) {
                                    Text(degrees(temperatures[i]) + " ℃").fontWeight(.semibold).monospacedDigit()
                                } else {
                                    Text("—").foregroundStyle(XPin.muted)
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
    var page: ThermalPageContext?

    var body: some View {
        ThermalRegionEditor(layout: session.layout, layoutOnly: layoutOnly, selected: session.boxes,
                            frame: session.latest?.frame.reading, problem: session.problem,
                            retry: session.retry, page: page, apply: session.configure)
            .onAppear { session.preview() }
            .onDisappear { session.closePreview() }
    }
}
