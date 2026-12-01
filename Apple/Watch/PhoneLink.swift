import Foundation
import WatchConnectivity

enum WatchError: LocalizedError {
    case signInOnPhone
    case phoneUnreachable
    case http(status: Int, path: String)

    var errorDescription: String? {
        switch self {
        case .signInOnPhone:
            return String(localized: "Sign in with HEY in the iPhone app.")
        case .phoneUnreachable:
            return String(localized: "Can't reach your iPhone.")
        case let .http(status, path):
            return String(localized: "HEY returned HTTP \(status): \(path)")
        }
    }
}

/// Gets access tokens from the iPhone app. The watch never refreshes tokens itself, so the
/// iPhone's refresh token stays valid.
final class PhoneLink: NSObject, WCSessionDelegate, @unchecked Sendable {
    static let shared = PhoneLink()

    private struct Token: Codable {
        let accessToken: String
        let expiresAt: Date
    }

    private let lock = NSLock()
    private var token: Token?
    /// Runs when the iPhone sends a token on its own.
    var onToken: (@Sendable () -> Void)?

    private static let defaultsKey = "token"

    override init() {
        if let data = UserDefaults.standard.data(forKey: Self.defaultsKey) {
            token = try? JSONDecoder().decode(Token.self, from: data)
        }
        super.init()
    }

    func activate() {
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    private func store(_ message: [String: Any]) -> Token? {
        guard let access = message["accessToken"] as? String, let expires = message["expiresAt"] as? Double else { return nil }
        let token = Token(accessToken: access, expiresAt: Date(timeIntervalSince1970: expires))
        lock.withLock { self.token = token }
        UserDefaults.standard.set(try? JSONEncoder().encode(token), forKey: Self.defaultsKey)
        return token
    }

    private func clear() {
        lock.withLock { token = nil }
        UserDefaults.standard.removeObject(forKey: Self.defaultsKey)
    }

    /// An access token: the stored one while it has five minutes left, otherwise a new one from
    /// the iPhone. `renew` asks the iPhone even if the stored one looks valid.
    func accessToken(renew: Bool = false) async throws -> String {
        let current = lock.withLock { token }
        if !renew, let current, current.expiresAt.timeIntervalSinceNow > 5 * 60 { return current.accessToken }
        do {
            return try await requestToken().accessToken
        } catch WatchError.phoneUnreachable {
            // Without the iPhone, use the stored token as long as it has not expired.
            if !renew, let current, current.expiresAt > .now { return current.accessToken }
            throw WatchError.phoneUnreachable
        }
    }

    private func requestToken() async throws -> Token {
        let session = WCSession.default
        for _ in 0..<30 where session.activationState != .activated {
            try await Task.sleep(for: .milliseconds(100))
        }
        guard session.activationState == .activated, session.isReachable else { throw WatchError.phoneUnreachable }
        let reply: [String: Any] = try await withCheckedThrowingContinuation { continuation in
            session.sendMessage(["request": "token"]) { reply in
                nonisolated(unsafe) let reply = reply
                continuation.resume(returning: reply)
            } errorHandler: { _ in
                continuation.resume(throwing: WatchError.phoneUnreachable)
            }
        }
        if reply["error"] as? String == "notLoggedIn" {
            clear()
            throw WatchError.signInOnPhone
        }
        guard let token = store(reply) else { throw WatchError.phoneUnreachable }
        return token
    }

    func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: Error?) {
        if state == .activated, !session.receivedApplicationContext.isEmpty {
            receive(session.receivedApplicationContext)
        }
    }

    func session(_ session: WCSession, didReceiveApplicationContext context: [String: Any]) {
        receive(context)
    }

    private func receive(_ context: [String: Any]) {
        let expires = context["expiresAt"] as? Double ?? 0
        let current = lock.withLock { token?.expiresAt.timeIntervalSince1970 } ?? 0
        guard expires > current, store(context) != nil else { return }
        onToken?()
    }
}
