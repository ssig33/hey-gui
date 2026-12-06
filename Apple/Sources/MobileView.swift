#if os(iOS)
import SwiftUI

/// The iPhone and iPad layout. On a compact width, such as an iPhone or a folded iPhone Duo,
/// the list and the thread are shown one at a time; on a regular width they are side by side.
struct MobileView: View {
    @Environment(InboxModel.self) private var model

    var body: some View {
        Group {
            switch model.auth {
            case .checking:
                status(String(localized: "Loading Imbox…"), progress: true)
            case .signingIn:
                status(String(localized: "Waiting for sign-in in the browser…"), progress: true) {
                    Button("Cancel") { model.cancelSignIn() }
                }
            case .loggedOut:
                status(HeyError.notLoggedIn.localizedDescription) {
                    Button("Sign In with HEY") { model.signIn() }
                        .buttonStyle(.borderedProminent)
                }
            case let .error(text):
                status(text) {
                    Button("Sign In with HEY") { model.signIn() }
                        .buttonStyle(.borderedProminent)
                }
            case .loggedIn:
                inbox
            }
        }
        .task { await model.reload() }
    }

    private var inbox: some View {
        @Bindable var model = model
        return NavigationSplitView {
            List(model.visibleRows, selection: $model.selection) { row in
                PostingRow(row: row, unread: model.isUnread(row))
                    .swipeActions(edge: .leading) {
                        if model.isUnread(row) && !model.isReloading {
                            Button("Mark as Seen", systemImage: "envelope.open") { model.markSeen(row) }
                                .tint(.blue)
                        }
                    }
            }
            .listStyle(.plain)
            .navigationTitle(Text(verbatim: "Imbox"))
            .navigationSubtitle(subtitle)
            .searchable(text: $model.query, prompt: Text("Search"))
            .onSubmit(of: .search) { Task { await model.searchServer() } }
            .onChange(of: model.query) { _, query in
                if query.isEmpty { model.clearSearch() }
            }
            .refreshable { await model.reload() }
            .overlay {
                if model.isLoading { ProgressView() }
            }
            .safeAreaInset(edge: .top) {
                if let error = model.loadError {
                    Text(error)
                        .font(.footnote)
                        .foregroundStyle(.red)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal)
                        .padding(.vertical, 6)
                        .background(.bar)
                }
            }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Reload", systemImage: "arrow.clockwise") { Task { await model.reload() } }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Picker("Sort", selection: $model.newestFirst) {
                            Text("Newest first").tag(true)
                            Text("Oldest first").tag(false)
                        }
                        Toggle("Unread only", isOn: $model.unreadOnly)
                    } label: {
                        Label("Sort", systemImage: "line.3.horizontal.decrease.circle")
                    }
                }
            }
        } detail: {
            ThreadView()
                .toolbar {
                    // Toolbar items move to the side bar on iPhone Duo, so the thread actions stay off the body.
                    if let row = model.selectedRow {
                        ToolbarItemGroup(placement: .primaryAction) {
                            Button("Mark as Seen & Next", systemImage: "envelope.open") { model.markSeenAndAdvance() }
                                .disabled(!model.isUnread(row) || model.isReloading)
                            Button("Next Thread", systemImage: "chevron.down") { model.move(1) }
                                .disabled(!canMove(1))
                            Button("Previous Thread", systemImage: "chevron.up") { model.move(-1) }
                                .disabled(!canMove(-1))
                        }
                        if let url = row.appURL {
                            ToolbarItem(placement: .secondaryAction) {
                                Button("Open in Browser", systemImage: "safari") { openExternal(url) }
                            }
                        }
                    }
                }
        }
    }

    private func canMove(_ delta: Int) -> Bool {
        guard let index = model.visibleRows.firstIndex(where: { $0.id == model.selection }) else { return false }
        return model.visibleRows.indices.contains(index + delta)
    }

    private var subtitle: Text {
        let unread = Text("Unread \(model.unreadCount)")
        if model.isReloading {
            return unread + Text(verbatim: " · ") + Text("Reloading…")
        }
        return unread
    }

    private func status(_ text: String, progress: Bool = false, @ViewBuilder button: () -> some View = { EmptyView() }) -> some View {
        VStack(spacing: 16) {
            if progress { ProgressView() }
            Text(verbatim: text)
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
            button()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding()
    }
}
#endif
