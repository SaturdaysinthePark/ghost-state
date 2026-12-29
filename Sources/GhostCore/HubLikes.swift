import Foundation

/// The models a person has liked on Hugging Face. Likes are public, so a username is all this takes.
public struct HubLikes: Codable, Sendable, Equatable {
    public struct Like: Codable, Sendable, Equatable {
        public var repo: String
        public var date: Date
        public init(repo: String, date: Date) { self.repo = repo; self.date = date }
    }

    public var user: String
    /// Every model liked, newest like first (names and dates only: Hugging Face's list says no more).
    public var likes: [Like]
    /// How many of them match what was searched for.
    public var matching: Int
    /// What Hugging Face says about the newest of those that match.
    public var models: [HubModel]
    /// Liked models that are gone from Hugging Face, or private now, among the ones asked about.
    public var gone: [String]
    public var checkedAt: Date

    /// Letters, digits, "-", "_" and ".": what a Hugging Face username can hold.
    public static func validUser(_ s: String) -> Bool {
        !s.isEmpty && s.count <= 100 && s != "." && s != ".." && s.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "-_.".contains($0)) }
    }

    /// The username in what someone typed: "pat", "@pat" or "https://huggingface.co/pat".
    public static func user(fromInput raw: String) -> String? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        for p in ["https://", "http://", "www."] where s.lowercased().hasPrefix(p) { s = String(s.dropFirst(p.count)) }
        for p in ["huggingface.co/", "hf.co/", "@"] where s.lowercased().hasPrefix(p) { s = String(s.dropFirst(p.count)) }
        while s.hasSuffix("/") { s = String(s.dropLast()) }
        return validUser(s) ? s : nil
    }
}

/// Fetches likes, remembering them for a few minutes: Hugging Face allows 500 requests in five minutes,
/// and each liked model takes one.
public actor HubLikesReader {
    private let base: URL
    private var lists: [String: (likes: [HubLikes.Like], at: Date)] = [:]
    private var details: [String: (model: HubModel?, at: Date)] = [:]   // nil: gone
    private static let listAge: TimeInterval = 300, detailAge: TimeInterval = 3600

    public init(base: URL = Hub.defaultBase) { self.base = base }

    public func read(user: String, query: String = "", limit: Int = 100, refresh: Bool = false) async throws -> HubLikes {
        let key = user.lowercased()
        if refresh || lists[key].map({ Date().timeIntervalSince($0.at) > Self.listAge }) != false {
            lists[key] = (try await Self.list(user: user, base: base), Date())
        }
        guard let list = lists[key] else { throw HubError.cancelled }
        let words = query.lowercased().split(separator: " ")
        let matching = list.likes.filter { l in words.allSatisfy { l.repo.lowercased().contains($0) } }
        let wanted = matching.prefix(max(0, limit)).map(\.repo)
        let stale = wanted.filter { r in details[r].map { Date().timeIntervalSince($0.at) > Self.detailAge } != false }
        for (repo, found) in await Self.facts(of: stale, base: base) { details[repo] = (found, Date()) }

        var likes = list.likes, models: [HubModel] = [], gone: [String] = []
        for repo in wanted {
            guard let known = details[repo] else { models.append(HubModel(id: repo)); continue }   // not reached: listed by name alone
            guard let m = known.model else { gone.append(repo); continue }
            // Renamed since: the like goes by its new name.
            if m.id != repo { for i in likes.indices where likes[i].repo == repo { likes[i].repo = m.id } }
            models.append(m)
        }
        return HubLikes(user: user, likes: likes, matching: matching.count, models: models, gone: gone, checkedAt: list.at)
    }

    /// Every liked model, from as many pages as it takes (a thousand likes of any kind to a page).
    private static func list(user: String, base: URL) async throws -> [HubLikes.Like] {
        struct Entry: Decodable {
            struct Repo: Decodable { var name: String; var type: String }
            var createdAt: String; var repo: Repo
        }
        let dates = ISO8601DateFormatter(); dates.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        var next = URL(string: "\(base.absoluteString)/api/users/\(user)/likes?limit=1000"), all: [HubLikes.Like] = []
        for _ in 0..<10 {
            guard let url = next else { break }
            let (data, link) = try await Hub.page(url)
            all += try JSONDecoder().decode([Entry].self, from: data).filter { $0.repo.type == "model" }
                .map { .init(repo: $0.repo.name, date: dates.date(from: $0.createdAt) ?? ISO8601DateFormatter().date(from: $0.createdAt) ?? .distantPast) }
            // Only ever to the same server.
            next = link.flatMap { $0.host == base.host && $0.scheme == base.scheme ? $0 : nil }
        }
        var seen = Set<String>()
        return all.sorted { $0.date > $1.date }.filter { seen.insert($0.repo).inserted }
    }

    /// Each repository's facts, eight at a time; nil for one that is gone. One that could not be reached is left out.
    private static func facts(of repos: [String], base: URL) async -> [(String, HubModel?)] {
        await withTaskGroup(of: (String, HubModel??).self) { group in
            var waiting = repos.makeIterator(), out: [(String, HubModel?)] = []
            func add() {
                guard let r = waiting.next() else { return }
                group.addTask {
                    do { return (r, .some(try await Hub.facts(repo: r, base: base))) }
                    catch HubError.http(let s, _) where [401, 403, 404].contains(s) { return (r, .some(nil)) }
                    catch { return (r, nil) }
                }
            }
            for _ in 0..<8 { add() }
            for await (repo, found) in group {
                if let found { out.append((repo, found)) }
                add()
            }
            return out
        }
    }
}

extension Hub {
    static let factFields = ["downloads", "likes", "pipeline_tag", "tags", "gated", "lastModified", "library_name", "createdAt"] + Hub.sizeFields

    /// One repository's facts without its list of files.
    static func facts(repo: String, base: URL = defaultBase) async throws -> HubModel {
        var c = URLComponents(url: base.appendingPathComponent("api/models/\(repo)"), resolvingAgainstBaseURL: false)!
        c.queryItems = factFields.map { .init(name: "expand[]", value: $0) }
        return try JSONDecoder().decode(HubModel.self, from: try await get(c.url!))
    }

    /// One page of a list, and the address of the next one.
    static func page(_ url: URL) async throws -> (Data, next: URL?) {
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        req.setValue("GhostState/\(ghostStateVersion)", forHTTPHeaderField: "User-Agent")
        let (data, resp) = try await URLSession.shared.data(for: req)
        let http = resp as? HTTPURLResponse
        guard http?.statusCode == 200 else { throw HubError.http(http?.statusCode ?? 0, url.path) }
        let link = http?.value(forHTTPHeaderField: "Link").flatMap { h in
            h.split(separator: ",").first { $0.contains("rel=\"next\"") }.flatMap { part -> URL? in
                guard let a = part.firstIndex(of: "<"), let b = part.firstIndex(of: ">"), a < b else { return nil }
                return URL(string: String(part[part.index(after: a)..<b]))
            }
        }
        return (data, link)
    }

    /// Copies of `repo` that Ghost State can run, by what their publishers say they were made from: the
    /// publisher's own first, then the most downloaded, with safety-removed repacks last.
    public static func copies(of repo: String, base: URL = defaultBase) async throws -> [HubModel] {
        func from(_ library: String) async throws -> [HubModel] {
            var c = URLComponents(url: base.appendingPathComponent("api/models"), resolvingAgainstBaseURL: false)!
            c.queryItems = [.init(name: "filter", value: "base_model:quantized:\(repo)"), .init(name: "filter", value: library),
                            .init(name: "sort", value: "downloads"), .init(name: "direction", value: "-1"), .init(name: "limit", value: "30")]
                + factFields.map { .init(name: "expand[]", value: $0) }
            return try JSONDecoder().decode([HubModel].self, from: try await get(c.url!))
        }
        async let gguf = from("gguf"); async let mlx = from("mlx"); async let mflux = from("mflux")
        // GGUF speech and voice models are for other programs' own engines.
        let found = try await gguf.filter { !$0.isAudio && $0.runnable == .gguf } + mlx.filter { [.mlx, .mflux].contains($0.runnable) } + mflux.filter { $0.runnable == .mflux }
        return ordered(found, of: repo)
    }

    /// The order copies are offered in, each once.
    public static func ordered(_ copies: [HubModel], of repo: String) -> [HubModel] {
        let owner = (repo.split(separator: "/").first.map(String.init) ?? "") + "/"
        var seen: Set<String> = [repo]
        func rank(_ m: HubModel) -> Int { m.id.hasPrefix(owner) ? 0 : HubOpening.isUncensored(m.id) && !HubOpening.isUncensored(repo) ? 2 : 1 }
        return copies.filter { seen.insert($0.id).inserted }
            .sorted { rank($0) != rank($1) ? rank($0) < rank($1) : ($0.downloads ?? 0) > ($1.downloads ?? 0) }
    }
}
