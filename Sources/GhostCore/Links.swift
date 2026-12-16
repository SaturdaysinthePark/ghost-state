import Foundation

/// `ghoststate://` links, for web pages, scripts and other apps:
///
///     ghoststate://discover?repo=unsloth/Qwen3-0.6B-GGUF    open a model's card in Discover
///     ghoststate://discover?q=qwen3 coder                    search Discover
///     ghoststate://start?model=Qwen3-0.6B-Q8_0               ask to start a model (the app confirms)
///     ghoststate://overview, models, chat, compare, connect, engines, activity, settings
///
/// A link can only navigate or ask: anything that starts, downloads or deletes is confirmed in the app.
public enum GhostLink: Equatable, Sendable {
    case screen(String)
    case discover(query: String?, repo: String?)
    case start(model: String)

    public static let screens = ["overview", "models", "discover", "chat", "compare", "connect", "engines", "activity", "settings"]

    public init?(_ url: URL) {
        guard url.scheme?.lowercased() == "ghoststate" else { return nil }
        let host = (url.host ?? url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))).lowercased()
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func q(_ name: String) -> String? {
            items.first { $0.name == name }?.value.flatMap { $0.isEmpty ? nil : String($0.prefix(200)) }
        }
        switch host {
        case "discover":
            let repo = q("repo").flatMap { r in
                r.range(of: #"^[A-Za-z0-9][A-Za-z0-9._-]{0,95}/[A-Za-z0-9][A-Za-z0-9._-]{0,95}$"#, options: .regularExpression) != nil ? r : nil
            }
            self = .discover(query: q("q"), repo: repo)
        case "start":
            guard let m = q("model") else { return nil }
            self = .start(model: m)
        case let s where Self.screens.contains(s):
            self = .screen(s)
        default:
            return nil
        }
    }
}
