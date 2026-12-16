import Foundation

/// Reads Ollama's model store without needing Ollama installed or running.
public enum OllamaStore {
    public struct Entry: Sendable, Hashable {
        public var namespace: String
        public var model: String
        public var tag: String
        public var manifestPath: String
        /// The GGUF blob holding the weights, for reading metadata.
        public var weightsPath: String?
        public var sizeBytes: Int64
        /// The name Ollama uses: "qwen3:8b", or "user/model:tag" outside the library.
        public var name: String { (namespace == "library" ? model : "\(namespace)/\(model)") + ":" + tag }
    }

    private struct Manifest: Decodable {
        struct Layer: Decodable { var mediaType: String; var digest: String; var size: Int64 }
        var layers: [Layer]
    }

    public static func models(in store: String) -> [Entry] {
        let manifests = store + "/manifests"
        var out: [Entry] = []
        for registry in Files.sortedEntries(manifests) {
            for namespace in Files.sortedEntries("\(manifests)/\(registry)") {
                for model in Files.sortedEntries("\(manifests)/\(registry)/\(namespace)") {
                    let dir = "\(manifests)/\(registry)/\(namespace)/\(model)"
                    for tag in Files.sortedEntries(dir) {
                        let path = "\(dir)/\(tag)"
                        guard Files.isFile(atPath: path), Files.size(atPath: path) < 1_000_000,
                              let data = FileManager.default.contents(atPath: path),
                              let m = try? JSONDecoder().decode(Manifest.self, from: data) else { continue }
                        let weights = m.layers.first { $0.mediaType.hasSuffix(".model") }
                            .map { "\(store)/blobs/" + $0.digest.replacingOccurrences(of: ":", with: "-") }
                        out.append(Entry(namespace: namespace, model: model, tag: tag, manifestPath: path,
                                         weightsPath: weights, sizeBytes: m.layers.reduce(0) { $0 + $1.size }))
                    }
                }
            }
        }
        return out
    }
}

/// Where ComfyUI lives on this Mac: a Comfy Desktop install, or a ComfyUI checkout.
public struct ComfyUIInstall: Sendable, Hashable {
    /// Folder holding ComfyUI's main.py.
    public var directory: String
    /// The Python that has ComfyUI's dependencies.
    public var python: String

    /// Model folders by role. Checkpoints and diffusion models are what you pick to make images;
    /// everything else is used alongside them.
    public static let folderKinds: [(String, ModelKind)] = [
        ("checkpoints", .image), ("diffusion_models", .image), ("unet", .image),
        ("loras", .component), ("vae", .component), ("text_encoders", .component), ("clip", .component),
        ("clip_vision", .component), ("controlnet", .component), ("upscale_models", .component),
        ("embeddings", .component),
    ]

    /// Finds ComfyUI: Comfy Desktop's installations first, then common checkout locations.
    public static func find(home: String = NSHomeDirectory()) -> ComfyUIInstall? {
        var candidates: [String] = []
        let desktop = home + "/Library/Application Support/Comfy Desktop/installations.json"
        if let data = FileManager.default.contents(atPath: desktop),
           let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
            candidates += list.compactMap { $0["installPath"] as? String }
        }
        candidates += [home + "/ComfyUI", home + "/Documents/ComfyUI"]
        for base in candidates {
            for dir in [base + "/ComfyUI", base] where Files.isFile(atPath: dir + "/main.py") {
                // Environments next to the install count too (a venv made for custom nodes, say).
                let parent = (base as NSString).deletingLastPathComponent
                let siblings = Files.sortedEntries(parent).map { "\(parent)/\($0)/bin/python3" }
                let pythons = [base + "/standalone-env/bin/python3", base + "/.venv/bin/python",
                               dir + "/.venv/bin/python", dir + "/venv/bin/python"] + siblings
                let usable = pythons.filter { access($0, X_OK) == 0 }
                // ComfyUI needs PyTorch; an environment without it fails at once.
                if let py = usable.first(where: hasTorch) ?? usable.first {
                    return ComfyUIInstall(directory: dir, python: py)
                }
            }
        }
        return nil
    }

    /// True if the Python environment that `python` belongs to has PyTorch installed.
    static func hasTorch(_ python: String) -> Bool {
        let env = ((python as NSString).deletingLastPathComponent as NSString).deletingLastPathComponent
        return Files.sortedEntries(env + "/lib").contains { v in
            v.hasPrefix("python") && Files.isDirectory(atPath: "\(env)/lib/\(v)/site-packages/torch")
        }
    }

    /// ComfyUI model folders: Comfy Desktop's shared folders and the install's own `models`.
    public static func modelFolders(home: String = NSHomeDirectory()) -> [String] {
        var out: [String] = []
        let settings = home + "/Library/Application Support/Comfy Desktop/settings.json"
        if let data = FileManager.default.contents(atPath: settings),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            out += obj["modelsDirs"] as? [String] ?? []
        }
        if let install = find(home: home) { out.append(install.directory + "/models") }
        return out.filter { Files.isDirectory(atPath: $0) }
    }
}
