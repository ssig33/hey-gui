import Observation
import SwiftUI

enum AuthState: Equatable {
    case checking
    case loggedIn
    case loggedOut
    case signingIn
    case error(String)
}

enum ThreadCommand {
    case nextEntry, previousEntry, pageDown, pageUp
}

struct ThreadCommandEvent: Equatable {
    let command: ThreadCommand
    let seq: Int
}

@Observable
@MainActor
final class InboxModel {
    var auth: AuthState = .checking
    var isLoading = false
    /// True from the start of a reload until it finishes. Marking threads as seen is refused meanwhile.
    var isReloading = false
    var loadError: String?

    var rows: [Row] = [] { didSet { refilter() } }
    var serverResults: [Row]? { didSet { refilter() } }
    var isSearchingServer = false
    private var searchGeneration = 0
    var query = "" { didSet { if query != oldValue { refilter() } } }
    var newestFirst: Bool = UserDefaults.standard.object(forKey: "newestFirst") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(newestFirst, forKey: "newestFirst")
            refilter()
        }
    }

    var unreadOnly: Bool = UserDefaults.standard.bool(forKey: "unreadOnly") {
        didSet {
            UserDefaults.standard.set(unreadOnly, forKey: "unreadOnly")
            refilter()
        }
    }
    /// topic_ids of unread threads. Removed when marked as seen.
    private(set) var unread: Set<Int> = []
    private var postingIDs: [Int: Int] = [:]

    private(set) var visibleRows: [Row] = []
    var selection: Int? {
        didSet { if selection != oldValue { selectionChanged() } }
    }
    /// The thread whose entries the thread view shows. It follows the selection once the
    /// selection settles, so pressing j repeatedly doesn't lay out every thread along the way.
    private(set) var shown: Int?
    /// Why a thread that has nothing to show could not be read.
    private(set) var threadErrors: [Int: String] = [:]
    private var settleTask: Task<Void, Never>?

    /// Requests from key handling to views. Views react whenever a value changes.
    var threadCommand: ThreadCommandEvent?
    var focusSearchToken = 0
    var focusListToken = 0
    private var seq = 0

    private var api: HeyAPI?
    private var signInTask: Task<Void, Never>?
    private var loadGeneration = 0

    /// Threads in memory, tagged with the list version they were fetched for.
    private var threads: [Int: (version: String?, entries: [Entry])] = [:]
    private var inFlight: [Int: Task<[Entry], Error>] = [:]
    /// Version of each thread in the list: changes when a thread gets new entries.
    private var versions: [Int: String] = [:]

    private var prefetchQueue: [Int] = []
    private var prefetchRunning = 0
    private let prefetchLimit = 3

    var selectedRow: Row? {
        guard let selection else { return nil }
        return visibleRows.first { $0.id == selection }
    }

    // MARK: - Loading

    func reload() async {
        loadGeneration += 1
        let generation = loadGeneration
        isReloading = true
        defer { if generation == loadGeneration { isReloading = false } }
        loadError = nil
        prefetchQueue = []
        var cached: [Posting] = []
        if rows.isEmpty, let postings = await Task.detached(operation: { DiskCache.loadImbox() }).value, !postings.isEmpty {
            // Show the list from the last launch while fetching the latest one.
            cached = postings
            setRows(postings)
            auth = .loggedIn
        }
        if rows.isEmpty { auth = .checking }
        if api == nil {
            guard let credentials = HeyAuth.loadCredentials() else {
                auth = .loggedOut
                return
            }
            await TokenStore.shared.set(credentials)
            api = HeyAPI()
        }
        guard let api else { return }
        #if os(iOS)
        WatchLink.shared.sendToken()
        #endif
        auth = .loggedIn

        // The Imbox comes a page at a time: show the list once 100 postings have arrived and load the rest afterwards.
        isLoading = rows.isEmpty
        do {
            var all: [Posting] = []
            var cursor: String?
            var shown = false
            for _ in 0..<HeyAPI.maxPages {
                let page = try await api.imboxPage(cursor: cursor)
                guard generation == loadGeneration else { return }
                all += page.postings
                guard let next = page.next, !page.postings.isEmpty else { break }
                cursor = next
                if !shown && all.count >= 100 {
                    shown = true
                    // Until the rest arrives, keep the older cached postings below the first 100.
                    let firstIDs = Set(all.compactMap(\.topicId))
                    setRows(all + cached.filter { !firstIDs.contains($0.topicId ?? 0) })
                    prefetchList()
                    isLoading = false
                }
            }
            setRows(all)
            prefetchList()
            let ids = Set(rows.map(\.id))
            let postings = all
            Task.detached(priority: .background) {
                DiskCache.saveImbox(postings)
                DiskCache.pruneThreads(keeping: ids)
            }
        } catch {
            guard generation == loadGeneration else { return }
            failed(error)
        }
        isLoading = false
    }

    /// Opens HEY's sign-in page in the browser and reloads once it redirects back.
    func signIn() {
        guard auth != .signingIn else { return }
        auth = .signingIn
        signInTask = Task {
            do {
                let credentials = try await HeyAuth.signIn()
                HeyAuth.saveCredentials(credentials)
                await TokenStore.shared.set(credentials)
                api = HeyAPI()
                signInTask = nil
                await reload()
            } catch is CancellationError {
                signInTask = nil
                auth = .loggedOut
            } catch {
                signInTask = nil
                auth = .error(error.localizedDescription)
            }
        }
    }

    func cancelSignIn() {
        signInTask?.cancel()
    }

    /// Records an error from the API. One that says the sign-in is gone asks to sign in again.
    private func failed(_ error: Error) {
        if case HeyError.notLoggedIn = error {
            api = nil
            auth = .loggedOut
        } else {
            loadError = error.localizedDescription
        }
    }

    private func setRows(_ postings: [Posting]) {
        var seen = Set<Int>()
        let list = postings.compactMap(Row.init(posting:)).filter { seen.insert($0.id).inserted }
        unread = Set(list.filter(\.unread).map(\.id))
        postingIDs = Dictionary(list.compactMap { row in row.postingID.map { (row.id, $0) } }, uniquingKeysWith: { a, _ in a })
        versions = Dictionary(list.map { ($0.id, $0.version) }, uniquingKeysWith: { a, _ in a })
        rows = list
        if selection == nil || !visibleRows.contains(where: { $0.id == selection }) {
            #if os(macOS)
            selection = visibleRows.first?.id
            #else
            // On iPhone, selecting a row opens its thread, so a new list selects nothing.
            if selection != nil { selection = nil }
            #endif
        }
    }

    // MARK: - Threads

    /// A thread already in memory, and whether it matches the current list.
    func cachedEntries(for topicID: Int) -> (entries: [Entry], fresh: Bool)? {
        guard let thread = threads[topicID] else { return nil }
        return (thread.entries, isFresh(thread.version, topicID))
    }

    private func isFresh(_ version: String?, _ topicID: Int) -> Bool {
        version != nil && version == versions[topicID]
    }

    private func selectionChanged() {
        settleTask?.cancel()
        guard let id = selection else { return }
        settleTask = Task {
            try? await Task.sleep(for: .milliseconds(70))
            guard !Task.isCancelled, selection == id else { return }
            await show(id)
        }
    }

    /// Shows a thread: the disk copy at once, even if out of date, then the latest.
    private func show(_ topicID: Int) async {
        threadErrors[topicID] = nil
        let cached = await diskEntries(for: topicID)
        shown = topicID
        prefetchNeighbors(of: topicID)
        if cached?.fresh == true { return }
        do {
            _ = try await entries(for: topicID)
        } catch {
            if cachedEntries(for: topicID) == nil { threadErrors[topicID] = error.localizedDescription }
        }
    }

    /// Reads a thread from the disk cache even if it is out of date, to show while fetching the latest.
    private func diskEntries(for topicID: Int) async -> (entries: [Entry], fresh: Bool)? {
        if let memory = cachedEntries(for: topicID) { return memory }
        let stored = await Task.detached(priority: .userInitiated) { () -> (String?, [Entry])? in
            guard let thread = DiskCache.loadThread(topicID), !thread.entries.isEmpty else { return nil }
            return (thread.version, Self.rendered(thread.entries))
        }.value
        guard let (version, entries) = stored else { return nil }
        if threads[topicID] == nil { threads[topicID] = (version, entries) }
        return cachedEntries(for: topicID)
    }

    /// The latest entries of a thread: from memory or disk if they match the current list, otherwise from HEY.
    func entries(for topicID: Int, priority: TaskPriority = .userInitiated) async throws -> [Entry] {
        if let cached = cachedEntries(for: topicID), cached.fresh { return cached.entries }
        if let task = inFlight[topicID] { return try await task.value }
        let version = versions[topicID]
        let api = api
        let task = Task.detached(priority: priority) { () -> [Entry] in
            if let version, let thread = DiskCache.loadThread(topicID), thread.version == version, !thread.entries.isEmpty {
                return Self.rendered(thread.entries)
            }
            guard let api else { throw HeyError.notLoggedIn }
            let entries = try await api.thread(topicID: topicID)
            DiskCache.saveThread(topicID, .init(version: version, entries: entries))
            return Self.rendered(entries)
        }
        inFlight[topicID] = task
        defer { inFlight[topicID] = nil }
        let entries = try await task.value
        threads[topicID] = (version, entries)
        return entries
    }

    /// Converts each entry's body for display.
    nonisolated private static func rendered(_ entries: [Entry]) -> [Entry] {
        entries.map { entry in
            var entry = entry
            entry.rendered = RenderedBody.make(html: entry.html, summary: entry.summary)
            return entry
        }
    }

    /// Prefetches the threads around the selected one ahead of the rest of the queue.
    func prefetchNeighbors(of topicID: Int) {
        guard let index = visibleRows.firstIndex(where: { $0.id == topicID }) else { return }
        let since = prefetchSince()
        let around = [1, 2, 3, 4, 5, -1, -2].map { index + $0 }.filter(visibleRows.indices.contains)
            .map { visibleRows[$0] }.filter { shouldPrefetch($0, since: since) }
        enqueuePrefetch(around.map(\.id), front: true)
    }

    /// Prefetches unread threads and threads active since yesterday in the background.
    private func prefetchList() {
        let since = prefetchSince()
        enqueuePrefetch(visibleRows.filter { shouldPrefetch($0, since: since) }.map(\.id), front: false)
    }

    /// The start of yesterday in local time.
    private func prefetchSince() -> Date {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: .now)
        return calendar.date(byAdding: .day, value: -1, to: today) ?? today
    }

    /// Whether a thread is loaded ahead of time: it is unread, or it was active since `since`.
    private func shouldPrefetch(_ row: Row, since: Date) -> Bool {
        unread.contains(row.id) || (row.date.map { $0 >= since } ?? false)
    }

    private func enqueuePrefetch(_ ids: [Int], front: Bool) {
        var seen = Set<Int>()
        let ids = ids.filter { seen.insert($0).inserted && cachedEntries(for: $0)?.fresh != true }
        prefetchQueue.removeAll(where: seen.contains)
        if front {
            prefetchQueue.insert(contentsOf: ids, at: 0)
        } else {
            prefetchQueue.append(contentsOf: ids)
        }
        pumpPrefetch()
    }

    private func pumpPrefetch() {
        while prefetchRunning < prefetchLimit, api != nil, !prefetchQueue.isEmpty {
            let id = prefetchQueue.removeFirst()
            if cachedEntries(for: id)?.fresh == true || inFlight[id] != nil { continue }
            prefetchRunning += 1
            Task {
                _ = try? await entries(for: id, priority: .utility)
                prefetchRunning -= 1
                pumpPrefetch()
            }
        }
    }

    // MARK: - Search and sorting

    private func refilter() {
        var list: [Row]
        if let serverResults {
            list = serverResults
        } else {
            let q = query.trimmingCharacters(in: .whitespaces).lowercased()
            list = q.isEmpty ? rows : rows.filter { $0.searchText.contains(q) }
        }
        if unreadOnly {
            list = list.filter { unread.contains($0.id) }
        }
        let newest = newestFirst
        list.sort { a, b in
            let da = a.date ?? .distantPast, db = b.date ?? .distantPast
            return newest ? da > db : da < db
        }
        visibleRows = list
    }

    func searchServer() async {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty, let api else { return }
        searchGeneration += 1
        let generation = searchGeneration
        isSearchingServer = true
        // A replaced search must not end the newer one's progress indicator.
        defer { if generation == searchGeneration { isSearchingServer = false } }
        do {
            let hits = try await api.search(q)
            guard q == query.trimmingCharacters(in: .whitespaces) else { return }
            var seen = Set<Int>()
            serverResults = hits.map(Row.init(hit:)).filter { seen.insert($0.id).inserted }
            selection = visibleRows.first?.id
        } catch {
            failed(error)
        }
    }

    func clearSearch() {
        query = ""
        serverResults = nil
    }

    // MARK: - Key commands

    func move(_ delta: Int) {
        guard !visibleRows.isEmpty else { return }
        let index = visibleRows.firstIndex { $0.id == selection } ?? (delta > 0 ? -1 : visibleRows.count)
        let next = min(max(index + delta, 0), visibleRows.count - 1)
        selection = visibleRows[next].id
    }

    func isUnread(_ row: Row) -> Bool { unread.contains(row.id) }

    var unreadCount: Int { unread.count }

    /// Marks the selected thread as seen and moves to the next one.
    func markSeenAndAdvance() {
        guard !isReloading else { return }
        guard let row = selectedRow,
              let index = visibleRows.firstIndex(where: { $0.id == row.id }) else { return }
        let nextID = visibleRows.indices.contains(index + 1) ? visibleRows[index + 1].id
            : (index > 0 ? visibleRows[index - 1].id : nil)
        markSeen(row)
        selection = nextID
    }

    /// Marks a thread as seen.
    func markSeen(_ row: Row) {
        guard !isReloading, unread.contains(row.id), let postingID = row.postingID ?? postingIDs[row.id], let api else { return }
        unread.remove(row.id)
        if unreadOnly { refilter() }
        Task {
            do {
                try await api.markSeen(postingIDs: [postingID])
            } catch {
                unread.insert(row.id)
                if unreadOnly { refilter() }
                loadError = String(localized: "Couldn't mark as seen: \(error.localizedDescription)")
            }
        }
    }

    func selectFirst() { selection = visibleRows.first?.id }
    func selectLast() { selection = visibleRows.last?.id }

    func send(_ command: ThreadCommand) {
        seq += 1
        threadCommand = ThreadCommandEvent(command: command, seq: seq)
    }

    func openInBrowser() {
        if let url = selectedRow?.appURL {
            openExternal(url)
        }
    }
}
