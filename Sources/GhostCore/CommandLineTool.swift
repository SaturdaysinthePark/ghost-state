import Foundation

/// Putting the `ghoststate` command on PATH for someone who installed the app from its disk image:
/// a symlink at /usr/local/bin/ghoststate (on every shell's PATH on macOS, through /etc/paths) to
/// the copy inside the app. The tool finds its helper from its real file (HelperLocator), so the
/// link works from any folder.
public enum CommandLineTool {
    public static let defaultLink = "/usr/local/bin/ghoststate"

    public enum Status: Equatable, Sendable {
        /// Nothing at the link's place.
        case notInstalled
        /// The link points at this app's tool.
        case installed
        /// The link points at another Ghost State's tool (an older copy, a moved app): Install updates it.
        case otherCopy(String)
        /// Something that is not Ghost State's is there: left alone.
        case occupied(String)
    }

    /// The tool inside an app bundle.
    public static func bundled(in appBundle: String) -> String { appBundle + "/Contents/MacOS/ghoststate" }

    /// What is at `link` now, compared with `tool`.
    public static func status(link: String = defaultLink, tool: String) -> Status {
        let fm = FileManager.default
        guard let dest = try? fm.destinationOfSymbolicLink(atPath: link) else {
            // Not a link: nothing there, or a file of someone else's.
            return fm.fileExists(atPath: link) || (try? fm.attributesOfItem(atPath: link)) != nil ? .occupied(link) : .notInstalled
        }
        let absolute = dest.hasPrefix("/") ? dest : ((link as NSString).deletingLastPathComponent as NSString).appendingPathComponent(dest)
        if Files.realPath(absolute) == Files.realPath(tool) || absolute == tool { return .installed }
        return isGhostStateTool(absolute) ? .otherCopy(absolute) : .occupied(absolute)
    }

    /// A `ghoststate` inside some Ghost State app, or a development build of it.
    static func isGhostStateTool(_ path: String) -> Bool {
        (path as NSString).lastPathComponent == "ghoststate"
            && (path.contains(".app/Contents/MacOS/") || path.contains("/.build/"))
    }

    /// Makes or replaces the link, when the folder is writable without asking. Throws otherwise:
    /// then `privilegedScript` does it through macOS's administrator prompt.
    public static func install(link: String = defaultLink, tool: String) throws {
        if case .occupied(let what) = status(link: link, tool: tool) { throw ToolError.occupied(what) }
        let fm = FileManager.default
        try fm.createDirectory(atPath: (link as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        if (try? fm.destinationOfSymbolicLink(atPath: link)) != nil { try fm.removeItem(atPath: link) }
        try fm.createSymbolicLink(atPath: link, withDestinationPath: tool)
    }

    /// Removes the link, only when it is Ghost State's.
    public static func remove(link: String = defaultLink, tool: String) throws {
        switch status(link: link, tool: tool) {
        case .notInstalled: return
        case .occupied(let what): throw ToolError.occupied(what)
        case .installed, .otherCopy: try FileManager.default.removeItem(atPath: link)
        }
    }

    /// AppleScript that does the same as `install` or `remove` as an administrator: macOS asks for
    /// the password itself. Paths are passed with AppleScript's `quoted form of`, never spliced in.
    public static func privilegedScript(installing: Bool, link: String = defaultLink, tool: String) -> String {
        let folder = (link as NSString).deletingLastPathComponent
        let command = installing
            ? "\"mkdir -p \" & quoted form of \(appleScriptString(folder)) & \" && ln -sfn \" & quoted form of \(appleScriptString(tool)) & \" \" & quoted form of \(appleScriptString(link))"
            : "\"rm -f \" & quoted form of \(appleScriptString(link))"
        return "do shell script \(command) with administrator privileges"
    }

    /// A string literal for AppleScript.
    static func appleScriptString(_ s: String) -> String {
        "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    public enum ToolError: Error, LocalizedError, Equatable {
        case occupied(String)
        public var errorDescription: String? {
            switch self {
            case .occupied(let what): return "\(what) belongs to another program, so it was left alone. Remove or rename it first."
            }
        }
    }
}
