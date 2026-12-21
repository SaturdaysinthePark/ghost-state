import Foundation

/// Checks the whole setup and says what is wrong and what to do about it: `ghoststate doctor`, and
/// Help › Copy Diagnostics in the app. It changes nothing, starts nothing, and its report is safe to
/// paste into a public issue: no tokens, prompts, model names, or the person's name in paths.
public struct Doctor: Codable, Sendable {
    public enum Level: String, Codable, Sendable { case ok, note, problem }

    public struct Finding: Codable, Sendable, Hashable {
        public var level: Level
        public var text: String
        /// What to do, for a problem.
        public var fix: String?
        init(_ level: Level, _ text: String, fix: String? = nil) { self.level = level; self.text = text; self.fix = fix }
    }

    public var version: String
    public var mac: String
    public var findings: [Finding]
    public init(version: String, mac: String, findings: [Finding]) { self.version = version; self.mac = mac; self.findings = findings }
    public var problems: [Finding] { findings.filter { $0.level == .problem } }

    /// The report as text, problems first.
    public var text: String {
        var out = ["Ghost State \(version)", mac, ""]
        for level in [Level.problem, .note, .ok] {
            for f in findings where f.level == level {
                out.append((level == .problem ? "✗ " : level == .note ? "• " : "✓ ") + f.text)
                if let fix = f.fix { out.append("    → " + fix) }
            }
        }
        out += ["", problems.isEmpty ? "No problems found." : problems.count == 1 ? "1 problem found." : "\(problems.count) problems found."]
        return Self.clean(out.joined(separator: "\n"))
    }

    // MARK: running it

    public static func run(stateDirectory dir: URL = GhostPaths.defaultStateDirectory, modelsDirectory: String = GhostPaths.modelsDirectory) async -> Doctor {
        var found: [Finding] = []
        let client = await GhostClient.existingClient(dir)
        let state = try? await client?.state()
        if let state {
            found.append(state.version == ghostStateVersion ? Finding(.ok, "The helper is running")
                : Finding(.problem, "The helper is version \(state.version), not \(ghostStateVersion)", fix: "Quit and reopen Ghost State."))
            let versions = (try? await client?.engineVersions()) ?? []
            found += engines(state.engines, versions: versions)
            found += await router(try? await client?.settings())
            if let models = try? await client?.models() { found += self.models(models) }
            found += failures(((try? await client?.activity(days: 1)) ?? []))
        } else {
            found.append(Finding(.problem, "The helper is not running", fix: "Open Ghost State; it starts the helper. If it doesn't, see helper.log in \(dir.path)."))
        }
        found += memory(SystemStats.memory())
        found += disk(modelsDirectory)
        found += settingsFile(dir)
        return Doctor(version: ghostStateVersion, mac: describeMac(), findings: found)
    }

    // MARK: the checks (each from plain values, so they can be checked)

    public static func engines(_ engines: [EngineState], versions: [EngineVersion]) -> [Finding] {
        let installed = engines.filter { $0.installed && $0.id != "apple" }
        guard !installed.isEmpty else {
            return [Finding(.problem, "No engine is installed, so no model can run", fix: "Install llama.cpp: ghoststate install llamacpp, or Engines in the app.")]
        }
        var out = [Finding(.ok, "Engines: " + installed.map { e in
            [e.name, versions.first { $0.engineID == e.id }?.installed].compactMap { $0 }.joined(separator: " ")
        }.joined(separator: ", "))]
        let old = versions.filter { v in v.updateAvailable && installed.contains { $0.id == v.engineID } }
        if !old.isEmpty {
            out.append(Finding(.note, "Newer versions are out: " + old.map { v in "\(installed.first { $0.id == v.engineID }?.name ?? v.engineID) \(v.latest ?? "")" }.joined(separator: ", ")))
        }
        for e in installed {
            if let run = e.run { out.append(Finding(.note, "\(e.name) is \(e.status.rawValue) on port \(run.port)")) }
            if e.status == .external { out.append(Finding(.note, e.isService ? "\(e.name) is running on its own" : "Another program is using the port \(e.name) needs")) }
        }
        return out
    }

    public static func router(_ settings: GhostSettings?) async -> [Finding] {
        guard let settings, let port = settings.routerPort else { return [] }
        var out: [Finding] = []
        let answer = try? await HTTPClient.request(URL(string: "http://127.0.0.1:\(port)/health")!, timeout: 3)
        if answer?.json?["router"] == .bool(true) {
            out.append(Finding(.ok, "The router answers on port \(port)"))
        } else {
            out.append(Finding(.problem, "The router does not answer on port \(port)" + (Ports.isOpen(port) ? ": the port is used by \(PortOwner.describe(port))" : ""),
                               fix: "Quit what uses the port, or choose another one in Connect. Tools can't reach your models until then."))
        }
        if settings.routerShareOnNetwork == true { out.append(Finding(.note, "The router is shared on the network (with a key)")) }
        return out
    }

    public static func models(_ models: [ModelRecord]) -> [Finding] {
        let files = models.filter { $0.format != .other || $0.sizeBytes > 0 }.filter { !$0.path.hasPrefix("apple://") }
        guard !files.isEmpty else {
            return [Finding(.problem, "No models found on this Mac", fix: "Download one in Discover, or add the folder yours are in: ghoststate dirs add PATH.")]
        }
        let whole = files.filter { ![.component, .draft].contains($0.kind) }
        let stuck = whole.filter { $0.engines.isEmpty && $0.kind != .unknown }.count, unknown = whole.filter { $0.kind == .unknown }.count
        var out = [Finding(.ok, "\(whole.count) models, \(whole.count - stuck - unknown) can run")]
        if stuck > 0 { out.append(Finding(.note, "\(stuck) can't run on the engines installed; Models says what each needs")) }
        if unknown > 0 { out.append(Finding(.note, "\(unknown) not recognised")) }
        return out
    }

    public static func failures(_ jobs: [JobRecord]) -> [Finding] {
        let failed = jobs.filter { $0.status == .failed && $0.error != "Cancelled" && !($0.error ?? "").hasPrefix("Start cancelled") }
        // By kind and reason: labels carry model names.
        let groups = Dictionary(grouping: failed) { $0.kind + "|" + ($0.failure?.reason.rawValue ?? "other") }
        return groups.sorted { $0.value.count > $1.value.count }.prefix(5).map { key, jobs in
            let parts = key.split(separator: "|").map(String.init)
            let kind = parts[0] == "crash" ? "engine crash" : "failed \(parts[0])"
            return Finding(.note, "Last 24 hours: \(jobs.count) × \(kind)" + (parts[1] == "other" ? "" : " (\(parts[1].replacingOccurrences(of: "_", with: " ")))") + "; Activity has the details")
        }
    }

    public static func memory(_ m: MemoryInfo) -> [Finding] {
        let line = "Memory: \(ByteFormat.memory(Int64(m.availableBytes))) free of \(ByteFormat.macMemory(m.totalBytes)), swap \(ByteFormat.memory(Int64(m.swapUsedBytes)))"
        let gpu = m.gpuLimitBytes.map { [Finding(.note, "GPU memory limit: \(ByteFormat.memory(Int64($0)))" + (m.gpuLimitChosen == true ? ", set by hand" : ", set by macOS"))] } ?? []
        return gpu + (m.pressure == .normal ? [Finding(.ok, line)]
            : [Finding(.problem, line + ", and macOS is short of memory", fix: "Stop a model or quit apps; Overview shows what uses the most.")])
    }

    public static func disk(_ folder: String, free: Int64? = nil) -> [Finding] {
        var existing = folder
        while !FileManager.default.fileExists(atPath: existing), existing != "/" { existing = (existing as NSString).deletingLastPathComponent }
        guard let free = free ?? (try? URL(fileURLWithPath: existing).resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
            .volumeAvailableCapacityForImportantUsage else { return [] }
        let line = "Disk: \(ByteFormat.disk(free)) free where models are kept"
        return free > 10_000_000_000 ? [Finding(.ok, line)]
            : [Finding(.problem, line, fix: "Most models need 5 to 25 GB. Move ones you don't use to the Trash from Models.")]
    }

    public static func settingsFile(_ dir: URL) -> [Finding] {
        guard FileManager.default.fileExists(atPath: dir.appendingPathComponent("config.damaged.json").path) else { return [] }
        return [Finding(.problem, "The settings file was damaged at some point and defaults were used",
                        fix: "Check Settings and Connect. The damaged file is kept as config.damaged.json; delete it when you're done.")]
    }

    static func describeMac() -> String {
        func text(_ name: String) -> String {
            var size = 0
            guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return "" }
            var buffer = [UInt8](repeating: 0, count: size)
            guard sysctlbyname(name, &buffer, &size, nil, 0) == 0 else { return "" }
            return String(decoding: buffer.prefix { $0 != 0 }, as: UTF8.self)
        }
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return "\(text("machdep.cpu.brand_string")) (\(text("hw.model"))), \(ByteFormat.macMemory(SystemStats.memory().totalBytes)), macOS \(v.majorVersion).\(v.minorVersion).\(v.patchVersion)"
    }

    /// The home folder as ~, so a pasted report doesn't carry the person's name.
    public static func clean(_ s: String, home: String = NSHomeDirectory()) -> String { s.replacingOccurrences(of: home, with: "~") }
}
