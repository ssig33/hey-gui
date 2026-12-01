import SwiftUI

#if os(macOS)
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}
#endif

@main
struct HeyGUIApp: App {
    #if os(macOS)
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    #endif
    @State private var model = InboxModel()

    #if os(iOS)
    init() {
        WatchLink.shared.activate()
    }
    #endif

    var body: some Scene {
        #if os(macOS)
        Window("HEY Imbox", id: "main") {
            ContentView()
                .environment(model)
                .frame(minWidth: 700, minHeight: 400)
                .background(WindowFrameAutosave(name: "MainWindow"))
        }
        .defaultSize(width: 1200, height: 800)
        #else
        WindowGroup {
            MobileView()
                .environment(model)
        }
        #endif
    }
}

#if os(macOS)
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
#endif
