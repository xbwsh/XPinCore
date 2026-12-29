import SwiftUI

@MainActor
final class HostDelegate: NSObject, NSApplicationDelegate {
    let model = HostModel()

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        model.requestQuit()
    }
}

@main
struct ThermalApp: App {
    @NSApplicationDelegateAdaptor(HostDelegate.self) private var delegate

    var body: some Scene {
        Window("XPin Thermal", id: "thermal") {
            HostView(model: delegate.model)
                .onOpenURL { url in
                    if url.isFileURL && url.pathExtension.lowercased() == "xthermal" { delegate.model.open(url) }
                }
        }
        .defaultSize(width: 958, height: 794)
        .windowResizability(.contentMinSize)
    }
}
