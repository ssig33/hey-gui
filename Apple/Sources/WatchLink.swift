#if os(iOS)
import WatchConnectivity

/// Hands access tokens to the Apple Watch app. Only the iPhone refreshes tokens; the watch
/// asks for a new access token when its own is about to expire.
final class WatchLink: NSObject, WCSessionDelegate, @unchecked Sendable {
    static let shared = WatchLink()

    func activate() {
        guard WCSession.isSupported() else { return }
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    /// Sends the current access token to the watch app, to read when it next runs.
    func sendToken() {
        let session = WCSession.default
        guard WCSession.isSupported(), session.activationState == .activated, session.isWatchAppInstalled else { return }
        Task {
            guard let token = try? await TokenStore.shared.token() else { return }
            try? session.updateApplicationContext(Self.message(token))
        }
    }

    private static func message(_ token: (accessToken: String, expiresAt: Date)) -> [String: Any] {
        ["accessToken": token.accessToken, "expiresAt": token.expiresAt.timeIntervalSince1970]
    }

    func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: Error?) {
        if state == .activated { sendToken() }
    }

    func sessionDidBecomeInactive(_ session: WCSession) {}

    func sessionDidDeactivate(_ session: WCSession) {
        session.activate()
    }

    /// The watch asks for an access token; reply with one valid for at least five more minutes.
    func session(_ session: WCSession, didReceiveMessage message: [String: Any], replyHandler: @escaping ([String: Any]) -> Void) {
        nonisolated(unsafe) let reply = replyHandler
        Task {
            do {
                reply(Self.message(try await TokenStore.shared.token()))
            } catch HeyError.notLoggedIn {
                reply(["error": "notLoggedIn"])
            } catch {
                reply(["error": error.localizedDescription])
            }
        }
    }
}
#endif
