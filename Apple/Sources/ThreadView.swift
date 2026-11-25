import SwiftUI
#if os(iOS)
import WebKit
#endif

struct ThreadView: View {
    @Environment(InboxModel.self) private var model
    @State private var loaded: (id: Int, entries: [Entry])?
    @State private var error: String?
    @State private var position = ScrollPosition(idType: Int.self)
    @State private var geometry: ScrollGeometry?
    @State private var entryIndex = 0

    var body: some View {
        Group {
            if let row = model.selectedRow {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        HStack(alignment: .firstTextBaseline) {
                            Text(row.subject)
                                .font(.system(size: 15, weight: .semibold))
                                .textSelection(.enabled)
                            Spacer()
                            if let url = row.appURL {
                                OpenInBrowserButton(url: url, label: "Open in Browser")
                            }
                        }
                        .padding(.bottom, 8)
                        if let loaded, loaded.id == row.id {
                            ForEach(loaded.entries) { entry in
                                EntryView(entry: entry)
                                    .id(entry.id)
                            }
                        } else if let error {
                            Text(error).foregroundStyle(.red)
                        } else {
                            ProgressView().controlSize(.small)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                }
                .scrollPosition($position)
                .onScrollGeometryChange(for: ScrollGeometry.self) { $0 } action: { _, new in
                    geometry = new
                }
            } else {
                Text("Select a thread")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: model.selection) { await load(model.selection) }
        .onChange(of: model.threadCommand) { _, event in
            if let event { perform(event.command) }
        }
    }

    private func load(_ topicID: Int?) async {
        error = nil
        entryIndex = 0
        position.scrollTo(edge: .top)
        guard let topicID else { return }
        // Wait until the selection settles, so pressing j repeatedly doesn't lay out every thread along the way.
        try? await Task.sleep(for: .milliseconds(70))
        if Task.isCancelled { return }
        let cached = await model.diskEntries(for: topicID)
        if Task.isCancelled { return }
        if let cached {
            loaded = (topicID, cached.entries)
        }
        model.prefetchNeighbors(of: topicID)
        if cached?.fresh == true { return }
        do {
            let entries = try await model.entries(for: topicID)
            if Task.isCancelled { return }
            loaded = (topicID, entries)
        } catch {
            if !Task.isCancelled && cached == nil { self.error = error.localizedDescription }
        }
    }

    private func perform(_ command: ThreadCommand) {
        switch command {
        case .nextEntry, .previousEntry:
            guard let entries = loaded?.entries, !entries.isEmpty else { return }
            let delta = command == .nextEntry ? 1 : -1
            entryIndex = min(max(entryIndex + delta, 0), entries.count - 1)
            withAnimation(.easeOut(duration: 0.12)) {
                position.scrollTo(id: entries[entryIndex].id, anchor: .top)
            }
        case .pageDown, .pageUp:
            guard let g = geometry else { return }
            let step = g.containerSize.height * 0.9 * (command == .pageDown ? 1 : -1)
            let maxY = max(0, g.contentSize.height - g.containerSize.height)
            withAnimation(.easeOut(duration: 0.12)) {
                position.scrollTo(y: min(max(g.contentOffset.y + step, 0), maxY))
            }
        }
    }
}

struct EntryView: View {
    let entry: Entry
    #if os(iOS)
    @State private var showsHTML = false
    #endif

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Divider().padding(.bottom, 4)
            HStack(alignment: .top) {
                Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 1) {
                    header("From", entry.sender, bold: true)
                    if let to = entry.recipients?.to, !to.isEmpty {
                        header("To", to.map(\.display).joined(separator: ", "))
                    }
                    if let cc = entry.recipients?.cc, !cc.isEmpty {
                        header("Cc", cc.map(\.display).joined(separator: ", "))
                    }
                    header("Date", HeyDate.long(entry.date))
                    if let kind = entry.kind, kind != "message" {
                        header("Kind", kind)
                    }
                }
                .font(.system(size: 11))
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    if let url = entry.webURL {
                        OpenInBrowserButton(url: url, label: "Open This Email")
                    }
                    if let html = entry.html {
                        Button {
                            #if os(macOS)
                            Self.openHTML(html, entryID: entry.id)
                            #else
                            showsHTML = true
                            #endif
                        } label: {
                            Label("Open HTML", systemImage: "doc.richtext")
                                .font(.system(size: 11))
                        }
                        .buttonStyle(.borderless)
                    }
                }
            }
            BodyView(rendered: entry.rendered ?? .plain(entry.summary ?? ""))
                .foregroundStyle(entry.kind == "message" || entry.kind == nil ? .primary : .secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 6)
                .padding(.bottom, 14)
        }
        #if os(iOS)
        .sheet(isPresented: $showsHTML) {
            NavigationStack {
                HTMLView(html: entry.html ?? "")
                    .ignoresSafeArea(edges: .bottom)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { showsHTML = false }
                        }
                    }
            }
        }
        #endif
    }

    #if os(macOS)
    /// Writes the HTML to a temporary file and opens it in the default browser.
    static func openHTML(_ html: String, entryID: Int) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("hey-gui", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("entry-\(entryID).html")
        let page = "<!doctype html><html><head><meta charset=\"utf-8\"></head><body>\(html)</body></html>"
        if (try? page.write(to: url, atomically: true, encoding: .utf8)) != nil {
            openExternal(url)
        }
    }
    #endif

    private func header(_ label: String, _ value: String, bold: Bool = false) -> some View {
        GridRow {
            Text(verbatim: label).foregroundStyle(.secondary)
            Text(value)
                .fontWeight(bold ? .semibold : .regular)
                .textSelection(.enabled)
        }
    }
}

struct OpenInBrowserButton: View {
    let url: URL
    let label: LocalizedStringKey

    var body: some View {
        Button {
            openExternal(url)
        } label: {
            Label(label, systemImage: "safari")
                .font(.system(size: 11))
        }
        .buttonStyle(.borderless)
        .help(url.absoluteString)
    }
}

#if os(iOS)
/// Shows an email's HTML as the sender laid it out. Links open in the browser.
struct HTMLView: UIViewRepresentable {
    let html: String

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> WKWebView {
        let view = WKWebView()
        view.navigationDelegate = context.coordinator
        let page = "<!doctype html><html><head><meta charset=\"utf-8\"><meta name=\"viewport\" content=\"width=device-width, initial-scale=1\"></head><body>\(html)</body></html>"
        view.loadHTMLString(page, baseURL: nil)
        return view
    }

    func updateUIView(_ view: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKNavigationDelegate {
        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            if action.navigationType == .linkActivated, let url = action.request.url {
                await openExternal(url)
                return .cancel
            }
            return .allow
        }
    }
}
#endif
