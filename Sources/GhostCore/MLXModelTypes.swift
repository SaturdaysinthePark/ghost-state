import Foundation

/// The kinds of model the MLX engines here can load. mlx-lm and mlx-vlm keep one file or folder per kind,
/// so their own install says; an MLX model of another kind is for its maker's own app.
public enum MLXModelTypes {
    private static let cache = LockedBox<(at: Date, types: Set<String>)?>(nil)

    /// Nil when neither is installed: then nothing can be said.
    public static func known() -> Set<String>? {
        if let c = cache.get(), Date().timeIntervalSince(c.at) < 60 { return c.types.isEmpty ? nil : c.types }
        let path = ProcessInfo.processInfo.environment["PATH"] ?? ""
        var found = Set<String>()
        for (tool, package) in [("mlx_lm.server", "mlx_lm"), ("mlx_vlm.server", "mlx_vlm")] {
            guard let exe = Supervisor.resolve(tool, path: path) else { continue }
            found.formUnion(types(python: ((Files.realPath(exe) as NSString).deletingLastPathComponent as NSString).deletingLastPathComponent, package: package))
        }
        cache.set((Date(), found))
        return found.isEmpty ? nil : found
    }

    /// The kinds `package` has, in the Python environment at `root`.
    public static func types(python root: String, package: String) -> Set<String> {
        let fm = FileManager.default
        for python in (try? fm.contentsOfDirectory(atPath: root + "/lib")) ?? [] where python.hasPrefix("python3") {
            let home = "\(root)/lib/\(python)/site-packages/\(package)"
            guard let entries = try? fm.contentsOfDirectory(atPath: home + "/models") else { continue }
            var out = Set(entries.map { $0.hasSuffix(".py") ? String($0.dropLast(3)) : $0 }.filter { !$0.hasPrefix("_") })
            // Kinds loaded under another's name: MODEL_REMAPPING = { "kimi_k2": "deepseek_v3", … }
            if let text = try? String(contentsOfFile: home + "/utils.py", encoding: .utf8), let start = text.range(of: "MODEL_REMAPPING = {"),
               let end = text.range(of: "}", range: start.upperBound..<text.endIndex) {
                for m in text[start.upperBound..<end.lowerBound].matches(of: /"([^"]+)"\s*:/) { out.insert(String(m.output.1)) }
            }
            return out
        }
        return []
    }

    /// Whether an MLX engine here loads `type`; true when it can't be told.
    public static func loads(_ type: String?, known: Set<String>? = known()) -> Bool {
        guard let type, let known else { return true }
        return known.contains(type) || known.contains(type.replacingOccurrences(of: "-", with: "_"))
    }

    public static func reason(_ type: String) -> String {
        "MLX has no support for this kind of model (\u{201C}\(type)\u{201D}). It is probably meant for its maker's own app."
    }
}
