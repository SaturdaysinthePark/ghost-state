import Foundation

/// Disk space on one volume that holds models.
public struct VolumeUsage: Codable, Sendable, Hashable {
    public var path: String
    public var name: String
    public var totalBytes: Int64
    public var freeBytes: Int64
    /// Bytes of models found on this volume.
    public var modelBytes: Int64
    public init(path: String, name: String, totalBytes: Int64, freeBytes: Int64, modelBytes: Int64) {
        self.path = path; self.name = name; self.totalBytes = totalBytes; self.freeBytes = freeBytes; self.modelBytes = modelBytes
    }
}

public struct LibrarySummary: Codable, Sendable, Hashable {
    public var modelCount: Int
    public var totalBytes: Int64
    /// Bytes per model kind, keyed by `ModelKind.rawValue`.
    public var bytesByKind: [String: Int64]
    public var volumes: [VolumeUsage]
    public init(modelCount: Int, totalBytes: Int64, bytesByKind: [String: Int64], volumes: [VolumeUsage]) {
        self.modelCount = modelCount; self.totalBytes = totalBytes; self.bytesByKind = bytesByKind; self.volumes = volumes
    }
}

public struct TrashResult: Codable, Sendable, Hashable {
    public var modelID: String
    public var trashedPath: String
    /// Where the item went in the Trash, so the user can put it back.
    public var trashLocation: String?
    public var freedBytes: Int64

    enum CodingKeys: String, CodingKey { case modelID = "modelId", trashedPath, trashLocation, freedBytes }
    public init(modelID: String, trashedPath: String, trashLocation: String?, freedBytes: Int64) {
        self.modelID = modelID; self.trashedPath = trashedPath; self.trashLocation = trashLocation; self.freedBytes = freedBytes
    }
}

public enum LibraryError: Error, LocalizedError, Sendable, Equatable {
    case inUse(engine: String)
    case outsideLibrary(String)
    case missing(String)
    case confirmationMismatch
    case trashFailed(String)

    public var errorDescription: String? {
        switch self {
        case .inUse(let e): return "This model is running on \(e). Stop it before moving it to the Trash."
        case .outsideLibrary(let p): return "\(p) is not inside a model folder Ghost State scans, so it will not be touched."
        case .missing(let p): return "\(p) no longer exists. Refresh the model list."
        case .confirmationMismatch: return "Confirmation did not match the model name."
        case .trashFailed(let why): return "Could not move to the Trash: \(why)"
        }
    }
}

public enum Library {
    /// What to move to the Trash for a model. A Hugging Face model is the whole `models--OWNER--REPO`
    /// folder, because its snapshot only holds links into the shared blob store beside it.
    public static func trashTarget(for model: ModelRecord) -> String {
        if model.sourceKind == .huggingface {
            let snapshots = (model.path as NSString).deletingLastPathComponent
            let repo = (snapshots as NSString).deletingLastPathComponent
            if (snapshots as NSString).lastPathComponent == "snapshots",
               (repo as NSString).lastPathComponent.hasPrefix("models--") { return repo }
        }
        return model.path
    }

    /// True when `path` is strictly inside one of `roots` (after resolving symlinks).
    public static func isInside(_ path: String, roots: [String]) -> Bool {
        let real = Files.realPath(path)
        return roots.contains { root in
            guard !root.isEmpty else { return false }
            let r = Files.realPath(root)
            let prefix = r.hasSuffix("/") ? r : r + "/"
            return real.hasPrefix(prefix) && real.count > prefix.count
        }
    }

    /// Checks everything that could make deleting this model a mistake, then moves it to the Trash.
    /// - Parameters:
    ///   - confirmName: must equal the model's name, so a stray request cannot delete anything.
    ///   - running: models currently loaded, as (model path, engine name).
    public static func moveToTrash(_ model: ModelRecord, confirmName: String, roots: ScanRoots,
                                   running: [(path: String, engine: String)],
                                   mover: (URL) throws -> URL? = Library.systemTrash) throws -> TrashResult {
        guard confirmName == model.name else { throw LibraryError.confirmationMismatch }
        let target = trashTarget(for: model)
        if let r = running.first(where: { Files.realPath($0.path) == Files.realPath(model.path)
            || isInside($0.path, roots: [target]) }) {
            throw LibraryError.inUse(engine: r.engine)
        }
        // Ollama shares blobs between models; deleting one safely is Ollama's job (`ollama rm`).
        if model.sourceKind == .ollama { throw LibraryError.outsideLibrary("Ollama models are removed with Ollama (ollama rm \(model.name))") }
        let allowed = roots.allFolders
        // The link itself must sit in a model folder; following it could reach anywhere.
        let parent = Files.realPath((target as NSString).deletingLastPathComponent)
        let parentAllowed = allowed.contains { root in
            guard !root.isEmpty else { return false }
            let r = Files.realPath(root)
            return parent == r || parent.hasPrefix(r.hasSuffix("/") ? r : r + "/")
        }
        guard parentAllowed else {
            throw LibraryError.outsideLibrary(target)
        }
        guard FileManager.default.fileExists(atPath: target) else { throw LibraryError.missing(target) }
        // A split model goes as a whole: every shard.
        let shards = model.parts.filter { (($0 as NSString).deletingLastPathComponent) == ((target as NSString).deletingLastPathComponent) }
        let size = Files.size(atPath: target) + shards.reduce(0) { $0 + Files.size(atPath: $1) }
        let resulting: URL?
        do {
            resulting = try mover(URL(fileURLWithPath: target))
            for s in shards where FileManager.default.fileExists(atPath: s) { _ = try mover(URL(fileURLWithPath: s)) }
        } catch { throw LibraryError.trashFailed(error.localizedDescription) }
        return TrashResult(modelID: model.id, trashedPath: target, trashLocation: resulting?.path, freedBytes: size)
    }

    /// Moves an item to the user's Trash and returns where it landed.
    public static func systemTrash(_ url: URL) throws -> URL? {
        var resulting: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &resulting)
        return resulting as URL?
    }

    public static func summary(models: [ModelRecord], roots: ScanRoots) -> LibrarySummary {
        var byKind: [String: Int64] = [:]
        for m in models { byKind[m.kind.rawValue, default: 0] += m.sizeBytes }

        var volumes: [String: VolumeUsage] = [:]
        let folders = roots.allFolders
        for folder in folders where Files.isDirectory(atPath: folder) {
            guard let v = volume(of: folder), volumes[v.path] == nil else { continue }
            volumes[v.path] = v
        }
        for m in models {
            guard let v = volume(of: m.path) else { continue }
            volumes[v.path, default: v].modelBytes += m.sizeBytes
        }
        return LibrarySummary(modelCount: models.count, totalBytes: models.reduce(0) { $0 + $1.sizeBytes },
                              bytesByKind: byKind, volumes: volumes.values.sorted { $0.path < $1.path })
    }

    public static func volume(of path: String) -> VolumeUsage? {
        let url = URL(fileURLWithPath: Files.realPath(path))
        let keys: Set<URLResourceKey> = [.volumeURLKey, .volumeNameKey, .volumeTotalCapacityKey,
                                         .volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey]
        guard let v = try? url.resourceValues(forKeys: keys), let root = v.volume else { return nil }
        let free = v.volumeAvailableCapacityForImportantUsage ?? Int64(v.volumeAvailableCapacity ?? 0)
        return VolumeUsage(path: root.path, name: v.volumeName ?? root.lastPathComponent,
                           totalBytes: Int64(v.volumeTotalCapacity ?? 0), freeBytes: free, modelBytes: 0)
    }
}
