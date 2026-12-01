import SwiftUI

@main
struct HeyGUIWatchApp: App {
    @State private var model = WatchModel()
    @Environment(\.scenePhase) private var scenePhase

    init() {
        PhoneLink.shared.activate()
    }

    var body: some Scene {
        WindowGroup {
            UnreadListView()
                .environment(model)
                .onAppear {
                    let model = model
                    PhoneLink.shared.onToken = { Task { @MainActor in await model.refresh() } }
                }
                .onChange(of: scenePhase, initial: true) { _, phase in
                    if phase == .active { Task { await model.refresh() } }
                }
        }
    }
}

/// The unread threads of the Imbox, newest first.
struct UnreadListView: View {
    @Environment(WatchModel.self) private var model

    var body: some View {
        NavigationStack {
            List {
                if let error = model.error {
                    Text(verbatim: error)
                        .font(.footnote)
                        .foregroundStyle(.red)
                }
                if model.rows.isEmpty {
                    if model.isLoading {
                        ProgressView()
                    } else if model.error == nil {
                        Text("No unread threads")
                            .foregroundStyle(.secondary)
                    }
                }
                ForEach(model.rows) { row in
                    NavigationLink(value: row.id) {
                        WatchRowView(row: row)
                    }
                }
            }
            .navigationTitle(Text("Unread"))
            .navigationDestination(for: Int.self) { id in
                WatchThreadView(topicID: id)
            }
            .refreshable { await model.refresh() }
        }
    }
}

struct WatchRowView: View {
    let row: Row

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(row.sender)
                .font(.headline)
                .lineLimit(1)
            Text(row.subject)
                .font(.footnote)
                .lineLimit(2)
            Text(HeyDate.short(row.date))
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }
}

struct WatchThreadView: View {
    @Environment(WatchModel.self) private var model
    let topicID: Int

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                if let row = model.rows.first(where: { $0.id == topicID }) {
                    Text(row.subject)
                        .font(.headline)
                }
                if let entries = model.shownEntries(for: topicID) {
                    ForEach(entries) { entry in
                        Divider()
                        Text(entry.sender)
                            .font(.footnote.weight(.semibold))
                        Text(HeyDate.short(entry.date))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        if let rendered = entry.rendered {
                            BodyView(rendered: rendered)
                                .foregroundStyle(entry.kind == "message" || entry.kind == nil ? .primary : .secondary)
                        }
                    }
                } else if let error = model.threadErrors[topicID] {
                    Text(verbatim: error)
                        .foregroundStyle(.red)
                } else {
                    ProgressView()
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .task { await model.open(topicID) }
    }
}
