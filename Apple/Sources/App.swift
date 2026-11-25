import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

@main
struct HeyGUIApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var model = InboxModel()

    var body: some Scene {
        Window("HEY Imbox", id: "main") {
            ContentView()
                .environment(model)
                .frame(minWidth: 700, minHeight: 400)
                .background(WindowFrameAutosave(name: "MainWindow"))
        }
        .defaultSize(width: 1200, height: 800)
    }
}

/// Saves the window position and size to UserDefaults and restores them on the next launch.
struct WindowFrameAutosave: NSViewRepresentable {
    let name: String

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async {
            guard let window = view.window else { return }
            window.setFrameUsingName(name)
            window.setFrameAutosaveName(name)
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}
