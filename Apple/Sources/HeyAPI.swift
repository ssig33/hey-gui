import Foundation

enum HeyError: LocalizedError {
    case notLoggedIn
    case http(status: Int, path: String)
    case signIn(String)

    var errorDescription: String? {
        switch self {
        case .notLoggedIn:
            return String(localized: "Not signed in.")
        case let .http(status, path):
            return String(localized: "HEY returned HTTP \(status): \(path)")
        case let .signIn(reason):
            return String(localized: "Sign-in failed: \(reason)")
        }
    }
}

/// The OAuth tokens of the app, shared by the API client and the Apple Watch link so that
/// only one of them refreshes at a time.
actor TokenStore {
    static let shared = TokenStore()

    private var credentials: Credentials?
    private var refreshing: Task<Credentials, Error>?

    func set(_ credentials: Credentials) {
        self.credentials = credentials
    }

    /// An access token valid for at least five more minutes, refreshed if needed, and when it expires.
    func token() async throws -> (accessToken: String, expiresAt: Date) {
        if credentials == nil { credentials = HeyAuth.loadCredentials() }
        guard let current = credentials else { throw HeyError.notLoggedIn }
        if current.expiresAt.timeIntervalSinceNow > 5 * 60 { return (current.accessToken, current.expiresAt) }
        let task = refreshing ?? Task {
            var fresh = try await HeyAuth.requestToken(["grant_type": "refresh_token", "refresh_token": current.refreshToken])
            if fresh.refreshToken.isEmpty { fresh.refreshToken = current.refreshToken }
            return fresh
        }
        refreshing = task
        defer { refreshing = nil }
        do {
            let fresh = try await task.value
            credentials = fresh
            HeyAuth.saveCredentials(fresh)
            return (fresh.accessToken, fresh.expiresAt)
        } catch HeyError.notLoggedIn {
            credentials = nil
            HeyAuth.deleteCredentials()
            throw HeyError.notLoggedIn
        }
    }
}

/// Calls the HEY API with the access token of `TokenStore`.
actor HeyAPI {
    /// Every paged listing stops after this many pages, as the hey CLI does for --all.
    static let maxPages = 101

    private func accessToken() async throws -> String {
        try await TokenStore.shared.token().accessToken
    }

    /// Sends a request, retrying 429 and 503 with exponential backoff up to `attempts` times.
    private func send(_ method: String, _ path: String, body: Data? = nil, attempts: Int = 3) async throws -> (Data, HTTPURLResponse) {
        var attempt = 0
        while true {
            let token = try await accessToken()
            var request = URLRequest(url: URL(string: path, relativeTo: HeyAuth.baseURL)!)
            request.httpMethod = method
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            request.setValue(HeyAuth.userAgent, forHTTPHeaderField: "User-Agent")
            if let body {
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                request.httpBody = body
            }
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw HeyError.http(status: 0, path: path) }
            switch http.statusCode {
            case 401:
                throw HeyError.notLoggedIn
            case 429 where attempt + 1 < attempts, 503 where attempt + 1 < attempts:
                try await Task.sleep(for: .seconds(1 << attempt))
                attempt += 1
                continue
            case 300...:
                throw HeyError.http(status: http.statusCode, path: path)
            default:
                return (data, http)
            }
        }
    }

    static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return decoder
    }

    static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        return encoder
    }

    private static func query(_ items: [String: String]) -> String {
        var components = URLComponents()
        components.queryItems = items.map { URLQueryItem(name: $0.key, value: $0.value) }
        return (components.percentEncodedQuery ?? "").replacingOccurrences(of: "+", with: "%2B")
    }

    /// One page of the Imbox and the cursor of the next, nil at the end.
    func imboxPage(cursor: String?) async throws -> (postings: [Posting], next: String?) {
        let path = cursor.map { "/imbox.json?" + Self.query(["page": $0]) } ?? "/imbox.json"
        let (data, _) = try await send("GET", path)
        let page = try Self.decoder().decode(BoxPage.self, from: data)
        let next = page.nextHistoryUrl.flatMap { URLComponents(string: $0)?.queryItems?.first { $0.name == "page" }?.value }
        return (page.postings, next)
    }

    /// Every entry of a thread, oldest first, with each message's body and recipients.
    /// Reading does not mark the thread as seen.
    func thread(topicID: Int) async throws -> [Entry] {
        var entries: [Entry] = []
        var cursor: String?
        for _ in 0..<Self.maxPages {
            var path = "/topics/\(topicID)/entries"
            if let cursor { path += "?" + Self.query(["page": cursor]) }
            let (data, response) = try await send("GET", path)
            let page = try Self.decoder().decode([Entry].self, from: data)
            entries += page
            cursor = Self.nextPage(link: response.value(forHTTPHeaderField: "Link"))
            if cursor == nil || page.isEmpty { break }
        }
        entries.reverse()

        let bodies = try await withThrowingTaskGroup(of: (Int, Message?).self) { group in
            var result: [Int: Message?] = [:]
            var pending = entries.indices.makeIterator()
            func add() {
                guard let i = pending.next() else { return }
                let id = entries[i].id
                group.addTask {
                    do {
                        let (data, _) = try await self.send("GET", "/messages/\(id)")
                        return (i, try Self.decoder().decode(Message.self, from: data))
                    } catch HeyError.http(status: 404, _) {
                        // An entry can have no message; it shows what the entry itself carries.
                        return (i, nil)
                    }
                }
            }
            for _ in 0..<4 { add() }
            while let (i, message) = try await group.next() {
                result[i] = message
                add()
            }
            return result
        }
        for i in entries.indices {
            if let message = bodies[i] ?? nil {
                entries[i].html = HTMLBody.expand(message.content ?? "")
                let to = message.addressed?.directly ?? [], cc = message.addressed?.copied ?? []
                if !to.isEmpty || !cc.isEmpty { entries[i].recipients = Recipients(to: to, cc: cc) }
            } else {
                entries[i].html = entries[i].content ?? HTMLBody.escape(entries[i].summary ?? "")
            }
            entries[i].content = nil
        }
        return entries
    }

    /// The page parameter of the rel="next" URL in a Link header.
    static func nextPage(link: String?) -> String? {
        for part in (link ?? "").split(separator: ",") where part.contains(#"rel="next""#) {
            guard let start = part.firstIndex(of: "<"), let end = part.firstIndex(of: ">"), start < end else { continue }
            let url = String(part[part.index(after: start)..<end])
            return URLComponents(string: url)?.queryItems?.first { $0.name == "page" }?.value
        }
        return nil
    }

    func search(_ query: String) async throws -> [SearchMatch] {
        let (data, _) = try await send("GET", "/advanced_search.json?" + Self.query(["q": query, "refine[in]": "imbox"]))
        return try Self.decoder().decode(SearchResult.self, from: data).matches ?? []
    }

    func markSeen(postingIDs: [Int]) async throws {
        let body = try JSONSerialization.data(withJSONObject: ["posting_ids": postingIDs])
        _ = try await send("POST", "/postings/seen.json", body: body, attempts: 2)
    }
}
