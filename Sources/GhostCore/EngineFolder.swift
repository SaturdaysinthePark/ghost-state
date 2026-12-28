import Foundation

/// Ghost State's own copies of programs the person added, in a folder of each engine's own, so what was
/// downloaded can be cleared away. The original is never changed or removed.
public struct EngineFolder: Sendable {
    public let root: String
    public init(root: String = GhostPaths.appsRoot + "/engines") { self.root = root }

    private var waiting: String { root + "/.new" }
    public func folder(_ id: String) -> String { root + "/" + id }
    /// Whether a program is a copy kept here for this engine.
    public func keeps(_ e: CustomEngine) -> Bool { !e.id.isEmpty && e.program.hasPrefix(folder(e.id) + "/") }

    /// Where a project's download waits until it is added, unpacked in a folder of its own.
    func downloads(_ repo: String) -> String { root + "/.downloads/" + repo.replacingOccurrences(of: "/", with: "--") }
    /// The waiting download a program is part of.
    private func download(of program: String) -> String? {
        let base = root + "/.downloads/"
        guard program.hasPrefix(base), let name = program.dropFirst(base.count).split(separator: "/").first else { return nil }
        return base + name
    }
    public func isDownloaded(_ program: String) -> Bool { download(of: program) != nil }

    /// Copies a program to try it as it will be kept. The same copy is used until the original changes, so
    /// allowing it in System Settings once is enough.
    func prepare(_ program: String) throws -> String {
        if isDownloaded(program) { return program }
        let from = (program as NSString).resolvingSymlinksInPath, to = waiting + "/" + (from as NSString).lastPathComponent
        if FileManager.default.contentsEqual(atPath: from, andPath: to) { return to }
        clearWaiting()
        try FileManager.default.createDirectory(atPath: waiting, withIntermediateDirectories: true)
        try FileManager.default.copyItem(atPath: from, toPath: to)
        return to
    }

    /// Keeps the prepared copy as the engine's own. `trash` takes the one it replaces.
    func keep(_ program: String, id: String, trash: (URL) throws -> URL?) throws -> String {
        // A download is kept whole: a program may need what came with it.
        if let whole = download(of: program) {
            try discard(id, trash: trash)
            try FileManager.default.moveItem(atPath: whole, toPath: folder(id))
            return folder(id) + program.dropFirst(whole.count)
        }
        let copy = try prepare(program), name = (copy as NSString).lastPathComponent
        try discard(id, trash: trash)
        try FileManager.default.moveItem(atPath: waiting, toPath: folder(id))
        return folder(id) + "/" + name
    }

    func discard(_ id: String, trash: (URL) throws -> URL?) throws {
        guard id.hasPrefix(CustomEngine.prefix), FileManager.default.fileExists(atPath: folder(id)) else { return }
        _ = try trash(URL(fileURLWithPath: folder(id)))
    }

    /// A copy made for a try that was never added.
    func clearDownloads() { try? FileManager.default.removeItem(atPath: root + "/.downloads") }
    func clearWaiting() { try? FileManager.default.removeItem(atPath: waiting) }

    /// Places people clear out, where a program is better copied from.
    public static func isPassing(_ program: String, home: String = NSHomeDirectory()) -> Bool {
        ["/Downloads/", "/Desktop/"].contains { program.hasPrefix(home + $0) } || program.hasPrefix("/tmp/") || program.hasPrefix("/private/tmp/") || program.hasPrefix("/Volumes/")
    }
}
