import AppKit
import SwiftUI

/// One assertion per active recording. Finishing one recording cannot release another's assertion.
public final class CaptureWakeLock {
    private let token = ProcessInfo.processInfo.beginActivity(
        options: [.userInitiated, .idleSystemSleepDisabled],
        reason: "正在采集设备数据，防止系统空闲休眠"
    )
    public init() {}
    deinit { ProcessInfo.processInfo.endActivity(token) }
}

/// Process-local coordination only. Keep the SwiftUI window and its tasks alive while hidden.
@MainActor
public final class CaptureBackground: ObservableObject {
    public static let shared = CaptureBackground()
    public enum Phase { case idle, running, paused, saving }
    @Published public private(set) var phase: Phase = .idle
    public private(set) var hidden = false
    fileprivate weak var window: NSWindow?
    fileprivate var content: () -> AnyView = { AnyView(EmptyView()) }
    private var quitting = false

    public func menu<Content: View>(@ViewBuilder _ make: @escaping () -> Content) {
        content = { AnyView(make()) }
    }

    public func update(_ next: Phase) {
        guard !quitting, phase != next else { return }
        phase = next
        if next == .idle && hidden {
            hidden = false
            // Never activate over another app. The dashboard shows the save result.
            window?.orderFront(nil)
            NSApp.requestUserAttention(.informationalRequest)
        }
    }

    @discardableResult public func reopen() -> Bool {
        guard let window else { return false }
        hidden = false
        NSApp.unhide(nil)
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        return true
    }

    fileprivate func close(_ sender: NSWindow) {
        if phase == .idle {
            NSApp.terminate(nil)
        } else {
            hidden = true
            sender.orderOut(nil)
        }
    }

    // AppKit can enter a modal run loop before a main-actor Task gets to execute.
    // Capture UI state synchronously, then wait off the main thread for I/O.
    public func terminate(after prepare: () -> Task<Void, Never>) -> NSApplication.TerminateReply {
        guard !quitting else { return .terminateLater }
        quitting = true
        let cleanup = prepare()
        Task.detached {
            await cleanup.value
            RunLoop.main.perform(inModes: [.modalPanel, .common, .default]) {
                MainActor.assumeIsolated { NSApp.reply(toApplicationShouldTerminate: true) }
            }
        }
        return .terminateLater
    }

    public func confirmQuit(title: String, message: String, action: String) -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: action)
        alert.addButton(withTitle: "取消").keyEquivalent = "\u{1b}"
        return alert.runModal() == .alertFirstButtonReturn
    }
}

@MainActor
public struct CaptureMenu: Scene {
    @ObservedObject private var background = CaptureBackground.shared
    private let title: String
    private let symbol: String

    public init(_ title: String, systemImage: String) {
        self.title = title
        self.symbol = systemImage
    }

    public var body: some Scene {
        MenuBarExtra(isInserted: .constant(background.phase != .idle)) {
            CapturePanel(title: title, symbol: symbol, background: background)
        } label: {
            Label(title, systemImage: symbol)
        }
        .menuBarExtraStyle(.window)
    }
}

private struct CapturePanel: View {
    let title: String
    let symbol: String
    @ObservedObject var background: CaptureBackground
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label(title, systemImage: symbol).font(.headline)
                Spacer()
                Text(background.phase == .paused ? "已暂停" : background.phase == .saving ? "保存中" : "采集中")
                    .foregroundStyle(background.phase == .paused ? XPin.warning : XPin.brand)
            }
            Divider()
            background.content()
                .disabled(background.phase == .saving || background.phase == .idle)
            Divider()
            HStack {
                Button("打开主窗口") { dismiss(); background.reopen() }
                Spacer()
                Button("退出应用") { dismiss(); NSApp.terminate(nil) }
            }
        }
        .padding(16).frame(width: 324)
    }
}

public struct CaptureMenuRow: View {
    let title: String
    let detail: String
    let stop: (() -> Void)?
    public init(_ title: String, detail: String, stop: (() -> Void)? = nil) {
        self.title = title
        self.detail = detail
        self.stop = stop
    }
    public var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).fontWeight(.medium).lineLimit(2)
                Text(detail).font(.callout).monospacedDigit().foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            if let stop {
                Button("停止", action: stop).accessibilityLabel("停止采集" + title)
            }
        }
    }
}

// Intercept closing before SwiftUI tears down the single Window scene.
public struct CaptureWindowHandler: NSViewRepresentable {
    public init() {}
    public func makeNSView(context: Context) -> Host { Host() }
    public func updateNSView(_ view: Host, context: Context) {}

    public final class Host: NSView {
        private let closeDelegate = CloseDelegate()

        public override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window, window.delegate !== closeDelegate else { return }
            CaptureBackground.shared.window = window
            closeDelegate.original = window.delegate
            window.delegate = closeDelegate
        }

        public override func viewWillMove(toWindow newWindow: NSWindow?) {
            if let window, window.delegate === closeDelegate { window.delegate = closeDelegate.original }
            super.viewWillMove(toWindow: newWindow)
        }
    }

    final class CloseDelegate: NSObject {
        weak var original: NSWindowDelegate?

        // Preserve SwiftUI's sizing, fullscreen and window restoration hooks.
        override func responds(to selector: Selector!) -> Bool {
            super.responds(to: selector) || original?.responds(to: selector) == true
        }

        override func forwardingTarget(for selector: Selector!) -> Any? {
            original
        }
    }
}

extension CaptureWindowHandler.CloseDelegate: NSWindowDelegate {
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        CaptureBackground.shared.close(sender)
        return false
    }
}
