import SwiftUI

final class Delegate: NSObject, NSApplicationDelegate {
    @MainActor static let model = Model()
    func applicationShouldTerminateAfterLastWindowClosed(_: NSApplication) -> Bool { false }  // downloads go on; click the Dock icon to return
    func applicationWillTerminate(_: Notification) { MainActor.assumeIsolated { Self.model.shutdown() } }
}

@main struct PullboxApp: App {
    @NSApplicationDelegateAdaptor(Delegate.self) var delegate
    var body: some Scene {
        Window("Pullbox", id: "main") {
            Root().environmentObject(Delegate.model).frame(minWidth: 680, minHeight: 520)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 900, height: 720)
    }
}
