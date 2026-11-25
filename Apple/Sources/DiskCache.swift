import Foundation

/// The Imbox and threads kept in ~/Library/Caches so the list and threads show instantly on the next launch.
enum DiskCache {
    private static let root: URL = {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent(Bundle.main.bundleIdentifier ?? "HeyGUI", isDirectory: true)
    }()

    private static var threadsDir: URL { root.appendingPathComponent("threads", isDirectory: true) }
    private static var imboxURL: URL { root.appendingPathComponent("imbox.json") }

    static func loadImbox() -> [Posting]? {
        guard let data = try? Data(contentsOf: imboxURL) else { return nil }
        return try? HeyAPI.decoder().decode(CachedImbox.self, from: data).postings
    }

    static func saveImbox(_ postings: [Posting]) {
        guard let data = try? HeyAPI.encoder().encode(CachedImbox(postings: postings)) else { return }
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try? data.write(to: imboxURL, options: .atomic)
    }

    /// One thread's entries, tagged with the list version they were fetched for.
    struct Thread: Codable {
        let version: String?
        let entries: [Entry]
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

    /// Deletes cached threads that are no longer in the Imbox.
    static func pruneThreads(keeping topicIDs: Set<Int>) {
        let files = (try? FileManager.default.contentsOfDirectory(at: threadsDir, includingPropertiesForKeys: nil)) ?? []
        for file in files {
            if let id = Int(file.deletingPathExtension().lastPathComponent), !topicIDs.contains(id) {
                try? FileManager.default.removeItem(at: file)
            }
        }
    }
}
