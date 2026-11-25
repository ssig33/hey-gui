import AuthenticationServices
import CryptoKit
import Network
import SwiftUI

/// OAuth tokens, saved in Application Support.
struct Credentials: Codable, Sendable {
    var accessToken: String
    var refreshToken: String
    var expiresAt: Date
}

enum HeyAuth {
    static let baseURL = URL(string: "https://app.hey.com")!
    /// The public OAuth client of the hey CLI. It has no client secret; PKCE takes the secret's place.
    static let clientID = "khMWSVDVSq78oyKA3KtxmYRv"

    private static let directory: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent(Bundle.main.bundleIdentifier ?? "HeyGUI", isDirectory: true)
    }()

    private static var credentialsURL: URL { directory.appendingPathComponent("credentials.json") }

    static func loadCredentials() -> Credentials? {
        guard let data = try? Data(contentsOf: credentialsURL) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(Credentials.self, from: data)
    }

    static func saveCredentials(_ credentials: Credentials) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(credentials) else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? data.write(to: credentialsURL, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: credentialsURL.path)
    }

    static func deleteCredentials() {
        try? FileManager.default.removeItem(at: credentialsURL)
    }

    /// Identifies this installation to HEY. It is generated once and kept across sign-outs.
    static let installID: String = {
        let url = directory.appendingPathComponent("install_id")
        if let text = try? String(contentsOf: url, encoding: .utf8) {
            let id = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !id.isEmpty { return id }
        }
        let id = UUID().uuidString.lowercased()
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? (id + "\n").write(to: url, atomically: true, encoding: .utf8)
        return id
    }()

    static let userAgent: String = {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
        let os = ProcessInfo.processInfo.operatingSystemVersion
        #if arch(arm64)
        let arch = "arm64"
        #else
        let arch = "x86_64"
        #endif
        return "HeyGUI/\(version) (macOS \(os.majorVersion).\(os.minorVersion) \(arch))"
    }()

    private static func randomString(_ count: Int) -> String {
        var bytes = [UInt8](repeating: 0, count: count)
        _ = SecRandomCopyBytes(kSecRandomDefault, count, &bytes)
        return base64URL(Data(bytes))
    }

    private static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    /// Posts a grant to the token endpoint. A dead grant is `HeyError.notLoggedIn`.
    static func requestToken(_ form: [String: String]) async throws -> Credentials {
        var form = form
        form["client_id"] = clientID
        form["install_id"] = installID
        var components = URLComponents()
        components.queryItems = form.map { URLQueryItem(name: $0.key, value: $0.value) }
        // URLComponents leaves + unescaped, which a form body reads as a space.
        let body = (components.percentEncodedQuery ?? "").replacingOccurrences(of: "+", with: "%2B")
        var request = URLRequest(url: baseURL.appendingPathComponent("oauth/tokens"))
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.httpBody = Data(body.utf8)
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        struct Body: Decodable {
            let accessToken: String?
            let refreshToken: String?
            let expiresIn: Double?
            let error: String?
        }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let decoded = try? decoder.decode(Body.self, from: data)
        if status == 200, let access = decoded?.accessToken {
            return Credentials(accessToken: access, refreshToken: decoded?.refreshToken ?? "",
                               expiresAt: Date().addingTimeInterval(decoded?.expiresIn ?? 0))
        }
        if (400..<500).contains(status), decoded?.error == "invalid_grant" {
            throw HeyError.notLoggedIn
        }
        throw HeyError.http(status: status, path: "/oauth/tokens")
    }

    /// Runs the OAuth authorization code flow with PKCE: opens HEY's authorization page in the
    /// browser and waits for the redirect to a loopback listener.
    static func signIn() async throws -> Credentials {
        let server = try LoopbackServer()
        defer { server.stop() }
        let port = try await server.start()
        let redirect = "http://127.0.0.1:\(port)/callback"
        let verifier = randomString(32)
        let challenge = base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
        let state = randomString(16)
        var components = URLComponents(url: baseURL.appendingPathComponent("oauth/authorizations/new"), resolvingAgainstBaseURL: false)!
        components.queryItems = [
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "grant_type", value: "authorization_code"),
            URLQueryItem(name: "redirect_uri", value: redirect),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "code_challenge", value: challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "install_id", value: installID),
        ]
        let authURL = components.url!
        #if os(iOS)
        // The app has to stay in front for the loopback listener to answer, so sign-in runs in
        // an in-app browser sheet rather than Safari.
        let sheet = await WebSignIn(url: authURL) { server.stop() }
        defer { Task { @MainActor in sheet.close() } }
        #else
        await openExternal(authURL)
        #endif

        let code = try await server.waitForCallback { query in
            if let error = query["error"] {
                return .failure(HeyError.signIn(error))
            }
            guard query["state"] == state, let code = query["code"], !code.isEmpty else {
                return .failure(HeyError.signIn("invalid callback"))
            }
            return .success(code)
        }
        return try await requestToken([
            "grant_type": "authorization_code",
            "code": code,
            "redirect_uri": redirect,
            "code_verifier": verifier,
        ])
    }
}

#if os(iOS)
/// Shows HEY's sign-in page in an in-app browser sheet. The redirect to the loopback listener
/// loads inside the sheet; the sheet is closed once the listener has the code.
@MainActor
private final class WebSignIn: NSObject, ASWebAuthenticationPresentationContextProviding {
    private var session: ASWebAuthenticationSession?

    /// `onCancel` runs when the person closes the sheet.
    init(url: URL, onCancel: @escaping @Sendable () -> Void) {
        super.init()
        let session = ASWebAuthenticationSession(url: url, callback: .customScheme("heygui")) { _, error in
            if error != nil { onCancel() }
        }
        session.presentationContextProvider = self
        self.session = session
        session.start()
    }

    func close() {
        session?.cancel()
        session = nil
    }

    nonisolated func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        MainActor.assumeIsolated {
            let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            return scenes.flatMap(\.windows).first(where: \.isKeyWindow) ?? ASPresentationAnchor()
        }
    }
}
#endif

/// Listens on a free loopback port for the OAuth redirect.
private final class LoopbackServer: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "HeyGUI.LoopbackServer")
    private var callback: CheckedContinuation<String, Error>?
    private var check: (([String: String]) -> Result<String, Error>)?

    init() throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        listener = try NWListener(using: parameters)
    }

    func start() async throws -> UInt16 {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<UInt16, Error>) in
            // The handler runs on the serial queue, so the flag needs no lock.
            final class Flag: @unchecked Sendable { var resumed = false }
            let flag = Flag()
            listener.stateUpdateHandler = { [listener] state in
                guard !flag.resumed else { return }
                switch state {
                case .ready:
                    flag.resumed = true
                    continuation.resume(returning: listener.port?.rawValue ?? 0)
                case let .failed(error):
                    flag.resumed = true
                    continuation.resume(throwing: error)
                case .cancelled:
                    flag.resumed = true
                    continuation.resume(throwing: CancellationError())
                default:
                    break
                }
            }
            listener.newConnectionHandler = { [weak self] connection in self?.handle(connection) }
            listener.start(queue: queue)
        }
    }

    /// Waits for a request to /callback; `check` turns its query into the code or an error.
    func waitForCallback(_ check: @escaping ([String: String]) -> Result<String, Error>) async throws -> String {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                queue.async {
                    self.check = check
                    self.callback = continuation
                }
            }
        } onCancel: {
            queue.async { self.finish(.failure(CancellationError())) }
        }
    }

    func stop() {
        listener.cancel()
        queue.async { self.finish(.failure(CancellationError())) }
    }

    private func finish(_ result: Result<String, Error>) {
        guard let callback else { return }
        self.callback = nil
        callback.resume(with: result)
    }

    private func handle(_ connection: NWConnection) {
        connection.start(queue: queue)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, _, _ in
            guard let self else { return }
            let request = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
            let target = request.split(separator: "\r\n").first?.split(separator: " ").dropFirst().first.map(String.init) ?? ""
            let components = URLComponents(string: target)
            guard components?.path == "/callback", let check, callback != nil else {
                self.respond(connection, status: "404 Not Found", message: "Not Found")
                return
            }
            var query: [String: String] = [:]
            for item in components?.queryItems ?? [] { query[item.name] = item.value ?? "" }
            let result = check(query)
            let message: String
            switch result {
            case .success: message = String(localized: "Signed in to HEY. You can close this tab.")
            case let .failure(error): message = error.localizedDescription
            }
            self.respond(connection, status: "200 OK", message: message)
            self.finish(result)
        }
    }

    private func respond(_ connection: NWConnection, status: String, message: String) {
        let escaped = message.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
        let body = "<!doctype html><html><head><meta charset=\"utf-8\"><title>HEY Imbox</title></head>"
            + "<body style=\"font-family: sans-serif; text-align: center; margin-top: 4em\"><p>\(escaped)</p></body></html>"
        let bytes = Data(body.utf8)
        let head = "HTTP/1.1 \(status)\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(bytes.count)\r\nConnection: close\r\n\r\n"
        connection.send(content: Data(head.utf8) + bytes, completion: .contentProcessed { _ in connection.cancel() })
    }
}
