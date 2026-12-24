// Run in a separate macOS process. No device discovery or access to app data.
import AppKit
import SwiftUI
import XPinCore

@main
struct BackgroundProbe: App {
    @NSApplicationDelegateAdaptor(Delegate.self) var delegate

    var body: some Scene {
        Window("Capture window test", id: "dashboard") {
            Text("模拟采集").frame(width: 230, height: 100)
                .background(CaptureWindowHandler())
                .task {
                    while !Task.isCancelled {
                        delegate.ticks += 1
                        try? await Task.sleep(for: .milliseconds(40))
                    }
                }
        }
        .windowStyle(.hiddenTitleBar)
        CaptureMenu("模拟测试", systemImage: "bolt.fill")
    }
}

@MainActor
final class Delegate: NSObject, NSApplicationDelegate {
    var ticks = 0
    private var done = false

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        CaptureBackground.shared.phase == .idle
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Task { @MainActor in
            let background = CaptureBackground.shared
            background.menu { CaptureMenuRow("模拟设备", detail: "60 fps") }
            func wait() async { try? await Task.sleep(for: .milliseconds(400)) }
            await wait()
            guard let window = NSApp.windows.first(where: { $0.title == "Capture window test" }) else { exit(2) }
            background.update(.running)
            await wait()
            window.performClose(nil)
            await wait()
            let before = ticks
            await wait()
            guard ticks > before, !window.isVisible, background.hidden else { exit(3) }
            background.update(.paused)
            await wait()
            guard background.reopen(), window.isVisible else { exit(4) }
            window.performClose(nil)
            await wait()
            guard !window.isVisible, background.hidden else { exit(5) }
            background.update(.saving)
            await wait()
            guard !window.isVisible else { exit(6) }
            background.update(.idle)
            await wait()
            guard window.isVisible, !background.hidden else { exit(7) }
            done = true
            window.performClose(nil)
            await wait()
            exit(8)
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if !done { exit(9) }
        // Cap the test even if a modal run loop stops servicing the main actor.
        DispatchQueue.global().asyncAfter(deadline: .now() + 5) { exit(10) }
        return CaptureBackground.shared.terminate {
            Task.detached {
                try? await Task.sleep(for: .milliseconds(50))
                print("PASS hidden tasks, reopen, pause, save, idle close, deferred cleanup")
            }
        }
    }
}
