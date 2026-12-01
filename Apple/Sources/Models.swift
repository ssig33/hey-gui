import Foundation

/// A box. Some responses nest it under a "box" key.
struct BoxPage: Decodable {
    let postings: [Posting]
    let nextHistoryUrl: String?

    private struct Inner: Decodable {
        let postings: [Posting]?
        let nextHistoryUrl: String?
    }

    private enum CodingKeys: String, CodingKey { case postings, nextHistoryUrl, box }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let box = try c.decodeIfPresent(Inner.self, forKey: .box) {
            postings = box.postings ?? []
            nextHistoryUrl = box.nextHistoryUrl
        } else {
            postings = try c.decodeIfPresent([Posting].self, forKey: .postings) ?? []
            nextHistoryUrl = try c.decodeIfPresent(String.self, forKey: .nextHistoryUrl)
        }
    }
}

struct Contact: Codable, Hashable {
    let name: String?
    let emailAddress: String?

    var display: String {
        let name = self.name ?? "", email = emailAddress ?? ""
        switch (name.isEmpty, email.isEmpty) {
        case (false, false): return "\(name) <\(email)>"
        case (false, true): return name
        case (true, false): return email
        case (true, true): return "?"
        }
    }
}

struct Posting: Codable {
    let id: Int
    let name: String?
    let summary: String?
    let creator: Contact?
    let alternativeSenderName: String?
    let activeAt: String?
    let visibleEntryCount: Int?
    let appUrl: String?
    let appBundleUrl: String?
    let seen: Bool?

    /// The thread this posting opens, read out of its URL: app_url, or app_bundle_url for a
    /// bundle. Nil when neither names a topic.
    var topicId: Int? {
        Self.topicID(in: appUrl) ?? Self.topicID(in: appBundleUrl)
    }

    static func topicID(in url: String?) -> Int? {
        guard let url, let range = url.range(of: "/topics/", options: .backwards) else { return nil }
        return Int(url[range.upperBound...].prefix { $0.isNumber })
    }
}

/// How the Imbox is kept on disk.
struct CachedImbox: Codable {
    let postings: [Posting]
}

struct Recipients: Codable, Hashable {
    let to: [Contact]?
    let cc: [Contact]?
}

/// The part of GET /messages/{id} the thread view uses.
struct Message: Decodable {
    struct Addressed: Decodable {
        let directly: [Contact]?
        let copied: [Contact]?
    }

    let content: String?
    let addressed: Addressed?
}

struct Entry: Codable, Identifiable, Hashable {
    let id: Int
    let createdAt: String?
    let creator: Contact?
    let alternativeSenderName: String?
    let kind: String?
    let summary: String?
    var recipients: Recipients?
    let appUrl: String?
    /// What the entries list carries, used only when the entry has no message.
    var content: String?
    /// The body, with Trix attachments expanded.
    var html: String?
    /// The body converted for display.
    var rendered: RenderedBody?

    private enum CodingKeys: String, CodingKey {
        case id, createdAt, creator, alternativeSenderName, kind, summary, recipients, appUrl, content, html
    }

    var sender: String {
        if let alt = alternativeSenderName, !alt.isEmpty, alt != creator?.name {
            return Contact(name: alt, emailAddress: creator?.emailAddress).display
        }
        return creator?.display ?? "?"
    }

    var date: Date? { HeyDate.parse(createdAt) }
}

struct SearchResult: Decodable {
    let matches: [SearchMatch]?
}

struct SearchMatch: Decodable {
    struct Topic: Decodable {
        let id: Int
        let name: String?
        let updatedAt: String?
        let appUrl: String?
    }

    struct Entry: Decodable {
        let alternativeSenderName: String?
        let creator: Contact?
        let appUrl: String?
    }

    let postingId: Int?
    let topic: Topic
    let entries: [Entry]?
}

/// One row of the list, with display and filter values precomputed from a decoded posting.
struct Row: Identifiable, Hashable {
    let id: Int // topic_id
    /// The posting ID that marks the thread as seen. Nil for search results; it is looked up from the list instead.
    let postingID: Int?
    let subject: String
    let summary: String
    let sender: String
    let date: Date?
    let count: Int
    let appURL: URL?
    let unread: Bool
    let searchText: String

    init(id: Int, postingID: Int?, subject: String, summary: String, sender: String, email: String, date: Date?, count: Int, appURL: URL?, unread: Bool) {
        self.id = id
        self.postingID = postingID
        self.subject = subject
        self.summary = summary
        self.sender = sender
        self.date = date
        self.count = count
        self.appURL = appURL
        self.unread = unread
        searchText = [subject, summary, sender, email].joined(separator: "\n").lowercased()
    }

    /// Changes when the thread gets new entries; used to tell whether a cached thread is current.
    var version: String {
        "\(Int(date?.timeIntervalSince1970 ?? 0))-\(count)"
    }

    init?(posting p: Posting) {
        guard let topicID = p.topicId else { return nil }
        self.init(
            id: topicID,
            postingID: p.id,
            subject: p.name.nonEmpty ?? String(localized: "(No subject)"),
            summary: p.summary ?? "",
            sender: p.alternativeSenderName.nonEmpty ?? p.creator?.name.nonEmpty ?? p.creator?.emailAddress.nonEmpty ?? "?",
            email: p.creator?.emailAddress ?? "",
            date: HeyDate.parse(p.activeAt),
            count: max(p.visibleEntryCount ?? 1, 1),
            appURL: URL(string: Posting.topicID(in: p.appUrl) != nil ? p.appUrl! : "https://app.hey.com/topics/\(topicID)"),
            unread: p.seen != true
        )
    }

    init(hit: SearchMatch) {
        let first = hit.entries?.first
        self.init(
            id: hit.topic.id,
            postingID: nil,
            subject: hit.topic.name.nonEmpty ?? String(localized: "(No subject)"),
            summary: "",
            sender: first?.alternativeSenderName.nonEmpty ?? first?.creator?.name.nonEmpty ?? first?.creator?.emailAddress.nonEmpty ?? "?",
            email: first?.creator?.emailAddress ?? "",
            date: HeyDate.parse(hit.topic.updatedAt),
            count: max(hit.entries?.count ?? 1, 1),
            appURL: URL(string: first?.appUrl ?? hit.topic.appUrl ?? "https://app.hey.com/topics/\(hit.topic.id)"),
            unread: false
        )
    }
}

private extension Optional where Wrapped == String {
    /// The string, or nil when it is nil or empty, so `??` also skips empty values.
    var nonEmpty: String? {
        guard let s = self, !s.isEmpty else { return nil }
        return s
    }
}

enum HeyDate {
    private static let fractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    private static let plain = ISO8601DateFormatter()

    static func parse(_ string: String?) -> Date? {
        guard let string else { return nil }
        return fractional.date(from: string) ?? plain.date(from: string)
    }

    private static let sameYear: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "MM/dd HH:mm"
        return f
    }()

    private static let otherYear: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yy/MM/dd"
        return f
    }()

    private static let full: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy/MM/dd (EEE) HH:mm"
        return f
    }()

    static func short(_ date: Date?) -> String {
        guard let date else { return "" }
        let cal = Calendar.current
        let f = cal.component(.year, from: date) == cal.component(.year, from: .now) ? sameYear : otherYear
        return f.string(from: date)
    }

    static func long(_ date: Date?) -> String {
        date.map(full.string(from:)) ?? ""
    }
}
