import Foundation

/// The part of a thread the watch shows: the last few entries with bodies, the rest with only a header.
struct WatchEntry: Codable, Identifiable, Hashable {
    let id: Int
    let sender: String
    let date: Date?
    let kind: String?
    /// Nil for entries shown without a body.
    let rendered: RenderedBody?
}

/// Calls the HEY API with access tokens from the iPhone.
enum WatchAPI {
    static let baseURL = URL(string: "https://app.hey.com")!
    /// How many pages of the Imbox are read for unread threads.
    static let imboxPages = 2
    /// How many of the newest entries of a thread are fetched with their bodies.
    static let entriesWithBody = 3

    static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return decoder
    }()

    private static let userAgent: String = {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
        let os = ProcessInfo.processInfo.operatingSystemVersion
        return "HeyGUI/\(version) (watchOS \(os.majorVersion).\(os.minorVersion))"
    }()

    /// GETs a path, asking the iPhone for a new token once if HEY rejects the current one.
    private static func get(_ path: String) async throws -> Data {
        var renew = false
        while true {
            let token = try await PhoneLink.shared.accessToken(renew: renew)
            var request = URLRequest(url: URL(string: path, relativeTo: baseURL)!)
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
            let (data, response) = try await URLSession.shared.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if status == 401 && !renew {
                renew = true
                continue
            }
            guard (200..<300).contains(status) else { throw WatchError.http(status: status, path: path) }
            return data
        }
    }

    private static func query(_ name: String, _ value: String) -> String {
        var components = URLComponents()
        components.queryItems = [URLQueryItem(name: name, value: value)]
        return (components.percentEncodedQuery ?? "").replacingOccurrences(of: "+", with: "%2B")
    }

    /// The unread postings of the first pages of the Imbox.
    static func unreadPostings() async throws -> [Posting] {
        var postings: [Posting] = []
        var cursor: String?
        for _ in 0..<imboxPages {
            let path = cursor.map { "/imbox.json?" + query("page", $0) } ?? "/imbox.json"
            let page = try decoder.decode(BoxPage.self, from: try await get(path))
            postings += page.postings
            cursor = page.nextHistoryUrl.flatMap { URLComponents(string: $0)?.queryItems?.first { $0.name == "page" }?.value }
            if cursor == nil || page.postings.isEmpty { break }
        }
        return postings.filter { $0.seen != true }
    }

    /// The newest page of a thread's entries, oldest first. Only the last few carry bodies.
    /// Reading does not mark the thread as seen.
    static func thread(topicID: Int) async throws -> [WatchEntry] {
        let entries = try decoder.decode([Entry].self, from: try await get("/topics/\(topicID)/entries")).reversed()
        var result: [WatchEntry] = []
        for (i, entry) in entries.enumerated() {
            var rendered: RenderedBody?
            if i >= entries.count - entriesWithBody {
                var html = entry.content ?? HTMLBody.escape(entry.summary ?? "")
                do {
                    let message = try decoder.decode(Message.self, from: try await get("/messages/\(entry.id)"))
                    html = HTMLBody.expand(message.content ?? "")
                } catch WatchError.http(status: 404, _) {
                    // An entry can have no message; it shows what the entry itself carries.
                }
                rendered = RenderedBody.make(html: html, summary: entry.summary)
            }
            result.append(WatchEntry(id: entry.id, sender: entry.sender, date: entry.date, kind: entry.kind, rendered: rendered))
        }
        return result
    }
}
