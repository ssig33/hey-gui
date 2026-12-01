import SwiftUI
#if os(macOS)
import AppKit
#elseif os(iOS)
import UIKit
#endif

#if !os(watchOS)
/// Opens a URL in the default browser.
@MainActor
func openExternal(_ url: URL) {
    #if os(macOS)
    NSWorkspace.shared.open(url)
    #else
    UIApplication.shared.open(url)
    #endif
}
#endif

extension Color {
    static var separatorLine: Color {
        #if os(macOS)
        Color(nsColor: .separatorColor)
        #elseif os(iOS)
        Color(uiColor: .separator)
        #else
        Color.gray.opacity(0.5)
        #endif
    }

    static var codeBackground: Color {
        #if os(macOS)
        Color(nsColor: .quaternarySystemFill)
        #elseif os(iOS)
        Color(uiColor: .quaternarySystemFill)
        #else
        Color.white.opacity(0.12)
        #endif
    }
}

extension View {
    /// Lets the person select the text, where the platform supports it.
    @ViewBuilder
    func selectableText() -> some View {
        #if os(watchOS)
        self
        #else
        textSelection(.enabled)
        #endif
    }
}
