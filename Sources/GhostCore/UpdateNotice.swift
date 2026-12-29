import Foundation

/// What Check for Updates… says, and which buttons it offers.
public struct UpdateNotice: Equatable, Sendable {
    public enum Action: Equatable, Sendable {
        case install, whatsNew, copyCommand(String), download, later, ok
        public var title: String {
            switch self {
            case .install: return "Install and Reopen"
            case .whatsNew: return "What's New"
            case .copyCommand: return "Copy Command"
            case .download: return "Download"
            case .later: return "Later"
            case .ok: return "OK"
            }
        }
    }
    public let title: String
    public let detail: String
    /// The first is the default button.
    public let actions: [Action]

    /// After GitHub answered. `release` is the latest published one, or nil when there is none.
    public init(release: UpdateCheck.Release?, way: SelfUpdate.Way, current: String = ghostStateVersion) {
        guard let release, UpdateCheck.isNewer(release.version, than: current) else {
            title = "You're up to date"
            detail = release == nil ? "No version has been published yet. You have \(current)." : "Ghost State \(current) is the latest version."
            actions = [.ok]
            return
        }
        let version = release.version.hasPrefix("v") ? String(release.version.dropFirst()) : release.version
        title = "Ghost State \(version) is out"
        let have = "You have \(current)."
        switch way {
        case .install where release.downloadURL != nil:
            detail = "\(have) Models keep running while Ghost State reopens."
            actions = [.install, .whatsNew, .later]
        case .install:
            detail = have
            actions = [.whatsNew, .later]
        case .homebrew(let command):
            detail = "\(have) Homebrew installed this copy. To update it, run: \(command)"
            actions = [.copyCommand(command), .whatsNew, .later]
        case .manual(let why):
            detail = "\(have) \(why)"
            actions = [.download, .whatsNew, .later]
        }
    }

    /// GitHub didn't answer.
    public init(failure: String) {
        title = "Couldn't check for updates"
        detail = failure
        actions = [.ok]
    }
}
