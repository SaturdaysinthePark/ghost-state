import Foundation
import Security

/// Installs a newer Ghost State over the running one: downloads the release's disk image, checks that
/// the app inside is signed by the same developer as this one, and swaps it in. A build without a
/// developer's signature can't tell a real update from a fake one, so it never installs anything.
public struct SelfUpdate: Sendable {
    public enum Way: Equatable, Sendable {
        /// This app can replace itself.
        case install
        /// Homebrew installed it, and keeps track of it: this command updates it.
        case homebrew(command: String)
        /// Neither (a build of one's own, an app run from the disk image, a folder this user can't write): why.
        case manual(String)
    }

    public static let bundleID = "app.ghoststate.GhostState"
    let app: URL
    /// What the new app's signature must satisfy (Apple's code requirement language).
    let requirement: String
    let current: String

    public init(app: URL, requirement: String, current: String = ghostStateVersion) { self.app = app; self.requirement = requirement; self.current = current }

    /// How the app at `app` is updated.
    public static func way(app: URL, caskrooms: [String] = ["/opt/homebrew/Caskroom", "/usr/local/Caskroom"]) -> Way {
        if caskrooms.contains(where: { Files.isDirectory(atPath: $0 + "/ghost-state") }) { return .homebrew(command: "brew upgrade --cask ghost-state") }
        guard team(of: app) != nil else { return .manual("This build isn't signed by a developer, so it can't check that an update is genuine. Download it from the release page.") }
        if app.path.contains("/AppTranslocation/") || app.path.hasPrefix("/Volumes/") { return .manual("Move Ghost State to Applications first; then it can update itself.") }
        guard FileManager.default.isWritableFile(atPath: app.deletingLastPathComponent().path), FileManager.default.isWritableFile(atPath: app.path) else {
            return .manual("Ghost State can't change the folder it is in. Download the update and replace the app yourself.")
        }
        return .install
    }

    /// The updater for a signed app; nil when it has no developer's signature.
    public static func updater(for app: URL) -> SelfUpdate? {
        guard let team = team(of: app) else { return nil }
        return SelfUpdate(app: app, requirement: "identifier \"\(bundleID)\" and anchor apple generic and certificate leaf[subject.OU] = \"\(team)\"")
    }

    /// The developer team that signed an app; nil for one signed ad hoc or not at all.
    static func team(of app: URL) -> String? {
        var code: SecStaticCode?, info: CFDictionary?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code,
              SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let team = (info as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] as? String,
              team.count == 10, team.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else { return nil }
        return team
    }

    public enum Failure: Error, LocalizedError, Equatable {
        case download(String), image, notGenuine, notNewer(String), replace(String)
        public var errorDescription: String? {
            switch self {
            case .download(let why): return "The update could not be downloaded: \(why)"
            case .image: return "The update's disk image could not be opened."
            case .notGenuine: return "The update isn't signed by Ghost State's developer, so it was not installed."
            case .notNewer(let v): return "The update holds version \(v), which isn't newer than this one."
            case .replace(let why): return "The new version could not be put in place: \(why) The old one is unchanged."
            }
        }
    }

    /// Downloads and checks an update, leaving it beside the app, ready to swap in. The app itself is untouched.
    public func prepare(from image: URL) async throws -> URL {
        let fm = FileManager.default
        let work = fm.temporaryDirectory.appendingPathComponent("ghoststate-update-\(UUID().uuidString)")
        try fm.createDirectory(at: work, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: work) }
        let dmg = work.appendingPathComponent("update.dmg")
        do {
            let (file, response) = try await URLSession.shared.download(from: image)
            if let status = (response as? HTTPURLResponse)?.statusCode, status != 200 { throw Failure.download("the server answered HTTP \(status).") }
            try fm.moveItem(at: file, to: dmg)
        } catch let e as Failure { throw e } catch { throw Failure.download(error.localizedDescription) }

        let mount = work.appendingPathComponent("mount")
        try fm.createDirectory(at: mount, withIntermediateDirectories: true)
        let attached = try await Exec.run("/usr/bin/hdiutil", ["attach", dmg.path, "-nobrowse", "-readonly", "-noautoopen", "-mountpoint", mount.path], timeout: 120)
        guard attached.code == 0 else { throw Failure.image }
        // Copied out before checking, so what is checked is what is installed.
        let staged = app.deletingLastPathComponent().appendingPathComponent(".Ghost State.update-\(UUID().uuidString.prefix(8)).app")
        let source = mount.appendingPathComponent("Ghost State.app")
        let copied = Files.isDirectory(atPath: source.path) ? try? await Exec.run("/usr/bin/ditto", [source.path, staged.path], timeout: 120) : nil
        _ = try? await Exec.run("/usr/bin/hdiutil", ["detach", mount.path, "-force"], timeout: 60)
        guard copied?.code == 0 else { try? fm.removeItem(at: staged); throw Failure.image }
        do { try check(staged) } catch { try? fm.removeItem(at: staged); throw error }
        return staged
    }

    /// Genuine (every file as signed, by the right developer) and newer.
    public func check(_ new: URL) throws {
        var code: SecStaticCode?, wanted: SecRequirement?
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSCheckNestedCode | kSecCSStrictValidate)
        guard SecStaticCodeCreateWithPath(new as CFURL, [], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(requirement as CFString, [], &wanted) == errSecSuccess, let wanted,
              SecStaticCodeCheckValidity(code, flags, wanted) == errSecSuccess else { throw Failure.notGenuine }
        let info = NSDictionary(contentsOf: new.appendingPathComponent("Contents/Info.plist"))
        let version = info?["CFBundleVersion"] as? String ?? ""
        guard !version.isEmpty, UpdateCheck.isNewer(version, than: current) else { throw Failure.notNewer(version.isEmpty ? "unknown" : version) }
    }

    /// Puts a prepared update in the app's place. The old app is kept until the new one is in.
    public func install(_ staged: URL) throws {
        do { _ = try FileManager.default.replaceItemAt(app, withItemAt: staged) }
        catch { try? FileManager.default.removeItem(at: staged); throw Failure.replace(error.localizedDescription) }
    }

    /// Opens the app again once this process has gone. Models keep running meanwhile.
    public func reopenAfterExit() throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "while kill -0 \"$1\" 2>/dev/null; do sleep 0.2; done; exec /usr/bin/open \"$2\"", "sh", String(getpid()), app.path]
        try p.run()
    }
}
