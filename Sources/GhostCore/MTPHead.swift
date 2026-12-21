import Foundation

/// The part some MLX models carry for guessing a few words ahead ("multi-token prediction"), which oMLX can
/// draft with. Read from the model's own files: its settings may promise one that was left out when it was converted.
public enum MTPHead {
    /// The kinds of model oMLX drafts for, by the start of their `model_type`.
    static let families = ["qwen3_5", "qwen3_6", "qwen4", "deepseek_v4", "mimo_v2", "nemotron_h", "glm_moe_dsa", "glm5_next", "gemma4", "step3p7", "bailing_hybrid", "hy_v4", "ernie5_5_moe", "mistral_large5"]
    static let prefixes = ["mtp.", "language_model.mtp.", "model.mtp.", "model.language_model.mtp.", "language_model.model.mtp."]

    private static let known = LockedBox<[String: Bool]>([:])

    /// Whether this model folder has one. Remembered per folder and size: the models screen asks often.
    public static func isIn(_ model: ModelRecord) -> Bool {
        guard model.format == .safetensors else { return false }
        let key = "\(model.path)|\(model.sizeBytes)"
        if let k = known.get()[key] { return k }
        let found = find(model.path)
        known.update { $0[key] = found }
        return found
    }

    private static func find(_ folder: String) -> Bool {
        guard case .object(let config)? = json(folder + "/config.json"), let type = config["model_type"]?.stringValue, families.contains(where: type.hasPrefix) else { return false }
        func layers(_ c: JSONValue?) -> Bool { ["mtp_num_hidden_layers", "num_nextn_predict_layers"].contains { (c?[$0]?.numberValue ?? 0) > 0 } }
        guard layers(.object(config)) || layers(config["text_config"]) else { return false }
        return !tensors(folder).isEmpty
    }

    /// The head's tensors, by the file each is in.
    private static func tensors(_ folder: String) -> [String: [String]] {
        func mine(_ n: String) -> Bool { prefixes.contains(where: n.hasPrefix) }
        var out: [String: [String]] = [:]
        if case .object(let map)? = json(folder + "/model.safetensors.index.json")?["weight_map"] {
            for (name, file) in map where mine(name) { if let f = file.stringValue, !f.contains("/") { out[f, default: []].append(name) } }
            return out
        }
        for f in Files.sortedEntries(folder) where f.hasSuffix(".safetensors") {
            let names = (header(folder + "/" + f) ?? [:]).keys.filter(mine)
            if !names.isEmpty { out[f] = names }
        }
        return out
    }

    /// The settings file corrected for a head stored more finely than the rest of the model without saying so:
    /// oMLX refuses the whole model then. Nil when it is right as it is.
    public static func correctedConfig(_ folder: String) -> JSONValue? {
        guard case .object(var config)? = json(folder + "/config.json") else { return nil }
        let key = config["quantization"] != nil ? "quantization" : "quantization_config"
        guard case .object(var q)? = config[key], let usual = q["bits"]?.numberValue, let group = q["group_size"]?.numberValue, group > 0 else { return nil }
        var changed = false
        for (file, names) in tensors(folder) {
            guard let h = header(folder + "/" + file) else { continue }
            for scales in names where scales.hasSuffix(".scales") {
                let layer = String(scales.dropLast(7))
                // Weights are packed in 32-bit words, with one scale for each group of numbers.
                guard let words = width(h[layer + ".weight"]), let groups = width(h[scales]), groups > 0 else { continue }
                let bits = words * 32 / (groups * group)
                guard bits != usual, [2, 3, 4, 5, 6, 8].contains(bits), !stated(q, layer) else { continue }
                let how: JSONValue = ["group_size": .number(group), "bits": .number(bits), "mode": q["mode"] ?? "affine"]
                let bare = prefixes.first(where: layer.hasPrefix).map { "mtp." + layer.dropFirst($0.count) } ?? layer
                for p in ["", "language_model.", "model.", "language_model.model."] { q[p + bare] = how }
                changed = true
            }
        }
        guard changed else { return nil }
        for k in ["quantization", "quantization_config"] where config[k] != nil { config[k] = .object(q) }
        return .object(config)
        func stated(_ q: [String: JSONValue], _ layer: String) -> Bool { q.keys.contains { $0 == layer || $0.hasSuffix("." + layer) } }
    }

    private static func width(_ t: JSONValue?) -> Double? {
        guard case .array(let shape)? = t?["shape"] else { return nil }
        return shape.last?.numberValue
    }
    private static func json(_ path: String) -> JSONValue? { FileManager.default.contents(atPath: path).flatMap { try? JSONDecoder().decode(JSONValue.self, from: $0) } }

    /// A safetensors file's table of contents: eight bytes of length, then JSON.
    private static func header(_ path: String) -> [String: JSONValue]? {
        guard let f = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? f.close() }
        guard let n = try? f.read(upToCount: 8), n.count == 8 else { return nil }
        let length = n.enumerated().reduce(UInt64(0)) { $0 | UInt64($1.element) << (8 * UInt64($1.offset)) }
        guard length < 64 << 20, let d = try? f.read(upToCount: Int(length)), case .object(let h)? = try? JSONDecoder().decode(JSONValue.self, from: d) else { return nil }
        return h
    }
}
