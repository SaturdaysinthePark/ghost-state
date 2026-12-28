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

    /// Copies a program to try it as it will be kept. The same copy is used until the original changes, so
    /// allowing it in System Settings once is enough.
    func prepare(_ program: String) throws -> String {
        let from = (program as NSString).resolvingSymlinksInPath, to = waiting + "/" + (from as NSString).lastPathComponent
        if FileManager.default.contentsEqual(atPath: from, andPath: to) { return to }
        clearWaiting()
        try FileManager.default.createDirectory(atPath: waiting, withIntermediateDirectories: true)
        try FileManager.default.copyItem(atPath: from, toPath: to)
        return to
    }

    /// Keeps the prepared copy as the engine's own. `trash` takes the one it replaces.
    func keep(_ program: String, id: String, trash: (URL) throws -> URL?) throws -> String {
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
    func clearWaiting() { try? FileManager.default.removeItem(atPath: waiting) }

    /// Places people clear out, where a program is better copied from.
    public static func isPassing(_ program: String, home: String = NSHomeDirectory()) -> Bool {
        ["/Downloads/", "/Desktop/"].contains { program.hasPrefix(home + $0) } || program.hasPrefix("/tmp/") || program.hasPrefix("/private/tmp/") || program.hasPrefix("/Volumes/")
    }
}
