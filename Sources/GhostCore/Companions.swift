import Foundation

/// Models split into numbered files: NAME-00001-of-00003.gguf, NAME-00002-of-00003.gguf…
public enum Shards {
    public struct Info: Sendable, Hashable { public var name: String; public var index: Int; public var count: Int }

    static let pattern = try! NSRegularExpression(pattern: #"^(.*)-(\d{5})-of-(\d{5})\.gguf$"#)

    public static func parse(_ path: String) -> Info? {
        let file = (path as NSString).lastPathComponent
        guard let m = pattern.firstMatch(in: file, range: NSRange(file.startIndex..., in: file)),
              let name = Range(m.range(at: 1), in: file), let i = Range(m.range(at: 2), in: file),
              let n = Range(m.range(at: 3), in: file), let index = Int(file[i]), let count = Int(file[n]),
              index >= 1, count >= 1, index <= count else { return nil }
        return Info(name: String(file[name]), index: index, count: count)
    }

    /// Every shard of the model `path` belongs to, in order, that exists on disk.
    public static func siblings(of path: String) -> [String] {
        guard let info = parse(path) else { return [path] }
        let dir = (path as NSString).deletingLastPathComponent
        return (1...info.count).map { String(format: "%@/%@-%05d-of-%05d.gguf", dir, info.name, $0, info.count) }
            .filter { Files.isFile(atPath: $0) }
    }
}

/// Matches models with the files that go with them: engram tables, vision projectors and drafts.
public enum Companions {
    static func attach(_ models: inout [ModelRecord]) {
        let snapshot = models
        for i in models.indices where models[i].kind == .text {
            var c = ModelCompanions()
            let m = models[i]
            if m.format == .gguf, Files.isFile(atPath: m.path), m.sourceKind != .ollama {
                c.engram = LlamaCppAdapter.companionEngram(for: m.path).flatMap { $0 == m.path ? nil : $0 }
                c.visionProjector = visionProjector(for: m.path, name: m.name)
            }
            c.draftIDs = drafts(for: m, in: snapshot).map(\.id)
            models[i].companions = c
        }
    }

    /// The mmproj file in the model's folder: the only one, or the one whose name matches the model.
    public static func visionProjector(for modelPath: String, name: String) -> String? {
        let dir = (modelPath as NSString).deletingLastPathComponent
        let candidates = Files.sortedEntries(dir).filter { $0.lowercased().hasPrefix("mmproj") && $0.hasSuffix(".gguf") }
        if candidates.count == 1 { return dir + "/" + candidates[0] }
        let target = ModelInspector.baseName(name)
        let best = candidates.max { score($0, target) < score($1, target) }
        guard let best, score(best, target) > 0 else { return nil }
        return dir + "/" + best
    }

    /// Length of the shared start of the projector's model name and the target's.
    static func score(_ mmproj: String, _ target: String) -> Int {
        var base = ModelInspector.baseName(Registry.stripExtension(mmproj))
        if base.hasPrefix("mmproj-") { base.removeFirst(7) }
        return zip(base, target).prefix { $0 == $1 }.count >= 4 ? zip(base, target).prefix { $0 == $1 }.count : 0
    }

    /// Drafts that can speed up `target`: same family, same vocabulary, far smaller.
    /// DFlash / EAGLE drafts are trained for one model size, so their size label must match too.
    public static func drafts(for target: ModelRecord, in all: [ModelRecord]) -> [ModelRecord] {
        guard target.kind == .text else { return [] }
        // A draft shipped beside the model ("dflash-<model>.gguf" in the same repository) is its own.
        let dir = (target.path as NSString).deletingLastPathComponent
        let base = Registry.stripExtension((target.path as NSString).lastPathComponent).lowercased()
        let bundled = all.filter { d in
            d.kind == .draft && d.id != target.id && (d.path as NSString).deletingLastPathComponent == dir
                && Self.draftStem(Registry.stripExtension((d.path as NSString).lastPathComponent).lowercased()) == base
        }
        guard let vocab = target.vocabSize else { return bundled }
        let family = familyToken(target.group)
        let targetSize = ModelInspector.parameterLabel(in: target.name)
        return all.filter { d in
            guard d.id != target.id, d.kind == .draft || d.kind == .text, d.vocabSize == vocab,
                  d.sizeBytes * 6 <= target.sizeBytes, familyToken(d.group) == family else { return false }
            if d.kind == .draft {
                let label = ModelInspector.parameterLabel(in: d.name)
                return label.isEmpty || label == targetSize
            }
            return true
        }
        .sorted { $0.sizeBytes < $1.sizeBytes }
        .reduce(into: bundled) { acc, d in if !acc.contains(where: { $0.id == d.id }) { acc.append(d) } }
    }

    /// "dflash-Muse-Glimmer-1.5-30B-INT4-Q4_K" → "muse-glimmer-1.5-30b-int4-q4_k".
    static func draftStem(_ name: String) -> String {
        for p in ["dflash-", "dflash2-", "eagle3-", "eagle-", "draft-"] where name.hasPrefix(p) { return String(name.dropFirst(p.count)) }
        return name
    }

    /// "qwen4-35b-a3b-fable" → "qwen4"; "llama-3.1-8b" → "llama-3.1".
    static func familyToken(_ group: String) -> String {
        let parts = group.split(separator: "-")
        guard let first = parts.first else { return group }
        if first.contains(where: \.isNumber) || parts.count == 1 { return String(first) }
        return parts.count > 1 && parts[1].first?.isNumber == true && !parts[1].hasSuffix("b") ? "\(first)-\(parts[1])" : String(first)
    }
}
