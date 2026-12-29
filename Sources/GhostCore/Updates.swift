import Foundation

/// Checks GitHub Releases for a newer Ghost State. It only reports; installing is the user's step.
public enum UpdateCheck {
    public static let repository = "SaturdaysinthePark/ghost-state"

    public struct Release: Sendable, Hashable, Codable {
        public var version: String
        public var pageURL: String
        /// The .dmg asset, when the release has one.
        public var downloadURL: String?
        public var isNewer: Bool
        public init(version: String, pageURL: String, downloadURL: String?, isNewer: Bool) {
            self.version = version; self.pageURL = pageURL; self.downloadURL = downloadURL; self.isNewer = isNewer
        }
    }

    /// Compares dotted versions numerically ("0.10.0" > "0.9.1"); a pre-release suffix sorts lower,
    /// and later betas sort above earlier ones ("0.3.0-beta.2" > "0.3.0-beta.1").
    public static func isNewer(_ candidate: String, than current: String) -> Bool {
        func parts(_ v: String) -> ([Int], String?) {
            let trimmed = v.hasPrefix("v") ? String(v.dropFirst()) : v
            let core = trimmed.split(separator: "-", maxSplits: 1)
            return (core[0].split(separator: ".").map { Int($0) ?? 0 }, core.count > 1 ? String(core[1]) : nil)
        }
        let (a, aPre) = parts(candidate), (b, bPre) = parts(current)
        for i in 0..<max(a.count, b.count) {
            let x = i < a.count ? a[i] : 0, y = i < b.count ? b[i] : 0
            if x != y { return x > y }
        }
        switch (aPre, bPre) {
        case (nil, .some): return true
        case (.some(let x), .some(let y)): return x.compare(y, options: .numeric) == .orderedDescending
        default: return false
        }
    }

    /// "0.3.5-beta.4" is a preview; "0.3.5" is a main release.
    public static func isPreview(_ version: String) -> Bool { version.contains("-") }

    /// The newest published release, or nil when there is none yet. Without `previews`, only main releases count.
    public static func latest(previews: Bool, repository: String = repository, current: String = ghostStateVersion,
                              base: URL = URL(string: "https://api.github.com")!) async throws -> Release? {
        let page = base.appendingPathComponent("repos/\(repository)/releases")
        // GitHub's "latest" leaves pre-releases out; the list has everything, newest first.
        let url = previews ? page.appending(queryItems: [URLQueryItem(name: "per_page", value: "30")]) : page.appendingPathComponent("latest")
        var req = URLRequest(url: url, timeoutInterval: 15)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("GhostState/\(current)", forHTTPHeaderField: "User-Agent")
        let (data, resp) = try await URLSession.shared.data(for: req)
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if status == 404 { return nil }
        guard status == 200, let json = try? JSONDecoder().decode(JSONValue.self, from: data) else { throw EngineError.requestFailed("GitHub answered HTTP \(status)") }
        return newest(in: json, previews: previews, current: current)
    }

    /// The highest version in what GitHub sent: one release, or a list of them.
    public static func newest(in json: JSONValue, previews: Bool, current: String) -> Release? {
        var all = [json]
        if case .array(let list) = json { all = list }
        let releases = all.compactMap { r -> Release? in
            guard let tag = r["tag_name"]?.stringValue, r["draft"]?.boolValue != true, previews || !isPreview(tag) else { return nil }
            var dmg: String?
            if case .array(let assets)? = r["assets"] {
                dmg = assets.first { $0["name"]?.stringValue?.hasSuffix(".dmg") == true }?["browser_download_url"]?.stringValue
            }
            return Release(version: tag, pageURL: r["html_url"]?.stringValue ?? "https://github.com/\(repository)/releases",
                           downloadURL: dmg, isNewer: isNewer(tag, than: current))
        }
        return releases.max { isNewer($1.version, than: $0.version) }
    }

    /// What earlier checks found, kept between launches: a newer version stays on offer until it is
    /// installed, and a check that failed is tried again sooner than one that worked.
    public struct Memory: Codable, Sendable, Equatable {
        /// When GitHub last answered, and when it was last asked.
        public var answered: Date?
        public var asked: Date?
        public var release: Release?
        /// The version the person has been told about, by a notification or by asking.
        public var told: String?
        public init(answered: Date? = nil, asked: Date? = nil, release: Release? = nil) {
            self.answered = answered; self.asked = asked; self.release = release
        }

        /// Once a day, and an hour after a check that failed. A date in the future (the clock was changed) doesn't count.
        public func isDue(now: Date = Date()) -> Bool {
            func within(_ seconds: TimeInterval, of date: Date?) -> Bool {
                guard let date else { return false }
                let age = now.timeIntervalSince(date)
                return age >= 0 && age < seconds
            }
            return !within(86_400, of: answered) && !within(3_600, of: asked)
        }

        /// The release to send a notification about, once for each version.
        public func news(previews: Bool, current: String = ghostStateVersion) -> Release? {
            offer(previews: previews, current: current).flatMap { $0.version == told ? nil : $0 }
        }

        /// The release to offer: only one newer than the version running now, and a preview only to those who want them.
        public func offer(previews: Bool, current: String = ghostStateVersion) -> Release? {
            guard var r = release, previews || !UpdateCheck.isPreview(r.version), UpdateCheck.isNewer(r.version, than: current) else { return nil }
            r.isNewer = true
            return r
        }
    }
}
