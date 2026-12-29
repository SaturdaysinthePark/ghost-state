import Foundation

/// The person's Hugging Face sign-in: a token they make on huggingface.co, kept where Hugging Face's
/// own tools keep it (~/.cache/huggingface/token), so a sign-in made here or with `hf auth login` is one
/// and the same. Needed only for gated models, whose licence is accepted on their page.
public enum HubAccount {
    public enum Status: Equatable, Sendable {
        case signedOut
        /// The account's name. `fixed`: the token comes from HF_TOKEN, which Ghost State can't change.
        case signedIn(name: String, fixed: Bool)
        /// There is a token, but Hugging Face refuses it (revoked or expired).
        case refused
        /// There is a token, and Hugging Face could not be reached to check it.
        case unchecked
    }

    /// Whether this Mac's account may download a gated repository.
    public enum Access: Equatable, Sendable { case granted, signInNeeded, licenceNeeded, unknown }

    /// Where to make a token: read access is all Ghost State needs.
    public static let newTokenPage = URL(string: "https://huggingface.co/settings/tokens/new?tokenType=read")!

    public static func file(environment: [String: String] = ProcessInfo.processInfo.environment, home: String = NSHomeDirectory()) -> URL {
        URL(fileURLWithPath: (environment["HF_HOME"].flatMap { $0.isEmpty ? nil : $0 } ?? home + "/.cache/huggingface") + "/token")
    }

    public static func status(environment: [String: String] = ProcessInfo.processInfo.environment, home: String = NSHomeDirectory(),
                              base: URL = Hub.defaultBase) async -> Status {
        guard let token = Hub.storedToken(environment: environment, home: home) else { return .signedOut }
        do { return .signedIn(name: try await name(of: token, base: base), fixed: environment["HF_TOKEN"]?.isEmpty == false) }
        catch HubError.http(let s, _) where s == 401 || s == 403 { return .refused }
        catch { return .unchecked }
    }

    /// Checks a token with Hugging Face, then keeps it. Returns the account's name; a token
    /// Hugging Face refuses is not kept.
    public static func signIn(token raw: String, environment: [String: String] = ProcessInfo.processInfo.environment, home: String = NSHomeDirectory(),
                              base: URL = Hub.defaultBase) async throws -> String {
        let token = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard token.hasPrefix("hf_"), token.count > 10, token.allSatisfy({ $0.isASCII && !$0.isWhitespace }) else { throw SignInError.notAToken }
        let name: String
        do { name = try await self.name(of: token, base: base) }
        catch HubError.http(let s, _) where s == 401 || s == 403 { throw SignInError.refused }
        let file = file(environment: environment, home: home)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        // Made private before the token goes in, then moved into place.
        let temp = file.deletingLastPathComponent().appendingPathComponent(".token-\(UUID().uuidString)")
        guard FileManager.default.createFile(atPath: temp.path, contents: Data(token.utf8), attributes: [.posixPermissions: 0o600]) else { throw SignInError.notSaved(file.path) }
        guard rename(temp.path, file.path) == 0 else { try? FileManager.default.removeItem(at: temp); throw SignInError.notSaved(file.path) }
        return name
    }

    public static func signOut(environment: [String: String] = ProcessInfo.processInfo.environment, home: String = NSHomeDirectory()) throws {
        try FileManager.default.removeItem(at: file(environment: environment, home: home))
    }

    static func name(of token: String, base: URL) async throws -> String {
        let data = try await Hub.get(base.appendingPathComponent("api/whoami-v2"), token: token)
        return (try? JSONDecoder().decode(JSONValue.self, from: data))?["name"]?.stringValue ?? "your account"
    }

    /// Asks Hugging Face whether a gated repository's files are open to this account.
    public static func access(repo: String, token: String? = Hub.storedToken(), base: URL = Hub.defaultBase) async -> Access {
        guard let url = URL(string: "\(base.absoluteString)/api/models/\(repo)/auth-check") else { return .unknown }
        do { _ = try await Hub.get(url, token: token); return .granted }
        catch HubError.http(let s, _) where s == 401 { return .signInNeeded }
        catch HubError.http(let s, _) where s == 403 { return token == nil ? .signInNeeded : .licenceNeeded }
        catch { return .unknown }
    }

    public enum SignInError: Error, LocalizedError, Equatable {
        case notAToken, refused, notSaved(String)
        public var errorDescription: String? {
            switch self {
            case .notAToken: return "That isn't a Hugging Face token. Tokens start with hf_."
            case .refused: return "Hugging Face doesn't accept this token. Make a new one and paste all of it."
            case .notSaved(let path): return "The token could not be saved to \(path)."
            }
        }
    }
}
