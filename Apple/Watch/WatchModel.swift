import Foundation
import Observation

/// The watch's state: the unread threads of the Imbox, newest first, and the threads read so far.
@Observable
@MainActor
final class WatchModel {
    private(set) var rows: [Row] = []
    private(set) var isLoading = false
    private(set) var error: String?
    private(set) var threadErrors: [Int: String] = [:]

    private var threads: [Int: WatchCache.Thread] = [:]
    private var versions: [Int: String] = [:]
    /// The thread opened last. It stays loaded even if it is no longer unread, since it may be on screen.
    private var lastOpenedID: Int?
    private var inFlight: [Int: Task<[WatchEntry], Error>] = [:]
    private var prefetchTask: Task<Void, Never>?

    /// How many unread threads from the top are loaded ahead of time.
    private let prefetchCount = 5

    init() {
        if let postings = WatchCache.loadImbox() { setRows(postings) }
    }

    private func setRows(_ postings: [Posting]) {
        var seen = Set<Int>()
        let list = postings.compactMap(Row.init(posting:)).filter { $0.unread && seen.insert($0.id).inserted }
        versions = Dictionary(list.map { ($0.id, $0.version) }, uniquingKeysWith: { a, _ in a })
        rows = list.sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
    }

    func refresh() async {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            let postings = try await WatchAPI.unreadPostings()
            error = nil
            setRows(postings)
            let ids = Set(rows.map(\.id))
            threads = threads.filter { ids.contains($0.key) || $0.key == lastOpenedID }
            Task.detached(priority: .background) {
                WatchCache.saveImbox(postings)
                WatchCache.pruneThreads(keeping: ids)
            }
            prefetch()
        } catch {
            self.error = error.localizedDescription
        }
    }

    /// Loads the top unread threads one at a time.
    private func prefetch() {
        prefetchTask?.cancel()
        let ids = rows.prefix(prefetchCount).map(\.id)
        prefetchTask = Task {
            for id in ids {
                guard !Task.isCancelled else { return }
                _ = try? await entries(for: id)
            }
        }
    }

    /// A thread already loaded, even if out of date.
    func shownEntries(for topicID: Int) -> [WatchEntry]? {
        threads[topicID]?.entries
    }

    /// Shows a thread: the cached copy at once, then the latest if the cached one is out of date.
    func open(_ topicID: Int) async {
        lastOpenedID = topicID
        threadErrors[topicID] = nil
        if threads[topicID] == nil, let cached = WatchCache.loadThread(topicID) {
            threads[topicID] = cached
        }
        do {
            _ = try await entries(for: topicID)
        } catch {
            if threads[topicID] == nil { threadErrors[topicID] = error.localizedDescription }
        }
    }

    private func entries(for topicID: Int) async throws -> [WatchEntry] {
        let version = versions[topicID]
        if let thread = threads[topicID] ?? WatchCache.loadThread(topicID), version != nil, thread.version == version {
            threads[topicID] = thread
            return thread.entries
        }
        if let task = inFlight[topicID] { return try await task.value }
        let task = Task.detached(priority: .utility) {
            let entries = try await WatchAPI.thread(topicID: topicID)
            WatchCache.saveThread(topicID, .init(version: version, entries: entries))
            return entries
        }
        inFlight[topicID] = task
        defer { inFlight[topicID] = nil }
        let entries = try await task.value
        threads[topicID] = .init(version: version, entries: entries)
        return entries
    }
}

/// The unread list and loaded threads kept in Caches, so they show at once on the next launch.
/// Threads are stored already converted for display, without their HTML.
enum WatchCache {
    struct Thread: Codable {
        let version: String?
        let entries: [WatchEntry]
    }

    private static let root: URL = {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent(Bundle.main.bundleIdentifier ?? "HeyGUIWatch", isDirectory: true)
    }()

    private static var threadsDir: URL { root.appendingPathComponent("threads", isDirectory: true) }
    private static var imboxURL: URL { root.appendingPathComponent("imbox.json") }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        return encoder
    }()

    static func loadImbox() -> [Posting]? {
        guard let data = try? Data(contentsOf: imboxURL) else { return nil }
        return try? WatchAPI.decoder.decode(CachedImbox.self, from: data).postings
    }

    static func saveImbox(_ postings: [Posting]) {
        guard let data = try? encoder.encode(CachedImbox(postings: postings)) else { return }
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try? data.write(to: imboxURL, options: .atomic)
    }

    private static func threadURL(_ topicID: Int) -> URL {
        threadsDir.appendingPathComponent("\(topicID).plist")
    }

    static func loadThread(_ topicID: Int) -> Thread? {
        guard let data = try? Data(contentsOf: threadURL(topicID)) else { return nil }
        return try? PropertyListDecoder().decode(Thread.self, from: data)
    }

    static func saveThread(_ topicID: Int, _ thread: Thread) {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        guard let data = try? encoder.encode(thread) else { return }
        try? FileManager.default.createDirectory(at: threadsDir, withIntermediateDirectories: true)
        try? data.write(to: threadURL(topicID), options: .atomic)
    }

    /// Deletes cached threads that are no longer unread.
    static func pruneThreads(keeping topicIDs: Set<Int>) {
        let files = (try? FileManager.default.contentsOfDirectory(at: threadsDir, includingPropertiesForKeys: nil)) ?? []
        for file in files {
            if let id = Int(file.deletingPathExtension().lastPathComponent), !topicIDs.contains(id) {
                try? FileManager.default.removeItem(at: file)
            }
        }
    }
}
