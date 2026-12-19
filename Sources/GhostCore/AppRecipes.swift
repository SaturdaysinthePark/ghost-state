import Foundation

/// A research model that ships its own web app (a demo server), described well enough for Ghost
/// State to install it, download its checkpoints, start it on a free port, show it, and stop it.
/// FLiTo is built in; more can be added as JSON files in ~/.ghoststate/recipes/.
///
/// Commands are lists of words, never shell strings. They may use {port}, {checkpoint} (the
/// chosen checkpoint's full path), {dir} (where the code is) and {tool:NAME} (a tool's resolved path).
public struct AppRecipe: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var name: String
    /// One line: what it does.
    public var summary: String
    /// What its checkpoints are, for the Models list.
    public var kind: ModelKind
    public var source: Source
    /// Run in order, in the code's folder, once after cloning. The last step's success means installed.
    public var setup: [[String]]
    /// Starts the web app; must listen on 127.0.0.1:{port}.
    public var start: [String]
    /// Answers 200 once the app is ready.
    public var healthPath: String
    /// Seconds to wait for it to come up (a first start may download more of what it needs).
    public var startupTimeout: Double
    /// Programs the commands need: name → places to look, first found wins (a bare name is looked up on PATH).
    public var tools: [String: [String]]
    public var license: License
    /// The Hugging Face repository with its checkpoints, and which files are runnable checkpoints.
    public var huggingFace: String
    public var checkpoints: [Checkpoint]
    /// Only these platforms ("macos-arm64"); nil: any.
    public var platforms: [String]?
    public var homepage: String?

    public init(id: String, name: String, summary: String, kind: ModelKind, source: Source, setup: [[String]], start: [String],
                healthPath: String, startupTimeout: Double, tools: [String: [String]], license: License, huggingFace: String,
                checkpoints: [Checkpoint], platforms: [String]?, homepage: String?) {
        self.id = id; self.name = name; self.summary = summary; self.kind = kind; self.source = source; self.setup = setup
        self.start = start; self.healthPath = healthPath; self.startupTimeout = startupTimeout; self.tools = tools
        self.license = license; self.huggingFace = huggingFace; self.checkpoints = checkpoints; self.platforms = platforms; self.homepage = homepage
    }

    public struct Source: Codable, Sendable, Hashable {
        public var git: String
        public var ref: String?
        public var submodules: Bool?
        public init(git: String, ref: String?, submodules: Bool?) { self.git = git; self.ref = ref; self.submodules = submodules }
    }
    public struct License: Codable, Sendable, Hashable {
        public var name: String
        public var url: String
        /// True when it limits use (research only, non-commercial): Ghost State says so before installing.
        public var restricted: Bool
        public init(name: String, url: String, restricted: Bool) { self.name = name; self.url = url; self.restricted = restricted }
    }
    public struct Checkpoint: Codable, Sendable, Hashable {
        public var file: String
        public var title: String
        public var recommended: Bool?
        public init(file: String, title: String, recommended: Bool?) { self.file = file; self.title = title; self.recommended = recommended }
    }

    /// The engine id Ghost State uses for this recipe.
    public var engineID: String { "app-" + id }

    /// Where the code is installed.
    /// Where its code and environment live: ~/.ghoststate/apps/<id>. Not under "Application Support":
    /// build tools (pytorch3d's) split paths with a space in them.
    public func directory(root: String = GhostPaths.appsRoot) -> String { root + "/apps/" + id }
    /// Where the checkpoints are downloaded (with the other models, under the repository's name).
    public func checkpointDirectory(models: String = GhostPaths.modelsDirectory) -> String { models + "/" + huggingFace }

    public var recommendedCheckpoint: Checkpoint? { checkpoints.first { $0.recommended == true } ?? checkpoints.first }

    /// The command with its placeholders filled in; nil when a tool it needs cannot be found.
    public func expand(_ words: [String], port: Int = 0, checkpoint: String = "", directory: String,
                       resolve: (String) -> String? = AppRecipe.resolveTool) -> [String]? {
        var out: [String] = []
        for w in words {
            var s = w.replacingOccurrences(of: "{port}", with: String(port))
                .replacingOccurrences(of: "{checkpoint}", with: checkpoint)
                .replacingOccurrences(of: "{dir}", with: directory)
            while let r = s.range(of: #"\{tool:([A-Za-z0-9_-]+)\}"#, options: .regularExpression) {
                let name = String(s[r].dropFirst(6).dropLast())
                guard let path = (tools[name] ?? [name]).lazy.compactMap(resolve).first else { return nil }
                s.replaceSubrange(r, with: path)
            }
            out.append(s)
        }
        return out
    }

    /// A tool's path: "~/…" or "/…" if it is there and executable, a bare name looked up on PATH
    /// (with Homebrew's folders added, which apps started from the Dock lack).
    public static func resolveTool(_ candidate: String) -> String? {
        let path = (candidate as NSString).expandingTildeInPath
        if path.hasPrefix("/") { return FileManager.default.isExecutableFile(atPath: path) ? path : nil }
        let env = (ProcessInfo.processInfo.environment["PATH"] ?? "") + ":/opt/homebrew/bin:/usr/local/bin"
        return Supervisor.resolve(candidate, path: env)
    }

    public var runsHere: Bool {
        guard let platforms else { return true }
        #if arch(arm64) && os(macOS)
        return platforms.contains("macos-arm64")
        #else
        return false
        #endif
    }
}

public enum AppRecipes {
    /// Apple's FLiTo: one photo to a 3D object (Gaussians and a mesh), with its own web demo.
    public static let flito = AppRecipe(
        id: "flito", name: "FLiTo", summary: "Turns one photo into a 3D object (Apple research)", kind: .threeD,
        source: .init(git: "https://github.com/apple-aiml-research/ml-flito.git", ref: nil, submodules: true),
        // The `infer` environment: the demo only (the default one adds training and development tools).
        setup: [["env", "PIXI_ENV=infer", "bash", "env/setup_mac.sh"]],
        start: ["{tool:pixi}", "run", "-e", "infer", "python", "demos/flito/fastapi_flito_demo.py", "--port", "{port}", "--checkpoint_url", "{checkpoint}"],
        healthPath: "/", startupTimeout: 1200,
        tools: ["pixi": ["~/.pixi/bin/pixi", "pixi"]],
        license: .init(name: "Apple Machine Learning Research Model licence (research use only)",
                       url: "https://huggingface.co/apple/FLiTo/blob/main/LICENSE", restricted: true),
        huggingFace: "apple/FLiTo",
        checkpoints: [.init(file: "flito_1step.ckpt", title: "1-step: fastest, about 3 s on an M5 Max", recommended: true),
                      .init(file: "flito_4step_dmdinit.ckpt", title: "4-step, DMD start: more detail, about 9 s", recommended: nil),
                      .init(file: "flito_4step_mfinit.ckpt", title: "4-step, MeanFlow start: about 9 s", recommended: nil)],
        platforms: ["macos-arm64"], homepage: "https://apple-aiml-research.github.io/ml-flito/")

    public static let builtIn: [AppRecipe] = [flito]

    /// Built-in recipes, plus any JSON recipe in `<state>/recipes/` (a file with a built-in's id replaces it).
    private static let cache = LockedBox<(at: Date, dir: String, recipes: [AppRecipe])?>(nil)

    public static func all(stateDirectory: URL = GhostPaths.defaultStateDirectory) -> [AppRecipe] {
        // Read again at most every 5 seconds: list rows ask for this on every redraw.
        if let c = cache.get(), c.dir == stateDirectory.path, Date().timeIntervalSince(c.at) < 5 { return c.recipes }
        let fresh = load(stateDirectory: stateDirectory)
        cache.set((Date(), stateDirectory.path, fresh))
        return fresh
    }

    static func load(stateDirectory: URL) -> [AppRecipe] {
        var byID = Dictionary(uniqueKeysWithValues: builtIn.map { ($0.id, $0) })
        let dir = stateDirectory.appendingPathComponent("recipes")
        for url in (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [] where url.pathExtension == "json" {
            if let data = try? Data(contentsOf: url), let r = try? JSONDecoder().decode(AppRecipe.self, from: data),
               r.id.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" }) {
                byID[r.id] = r
            }
        }
        return byID.values.filter(\.runsHere).sorted { $0.name < $1.name }
    }

    /// The recipe whose checkpoints live in this Hugging Face repository.
    public static func forRepo(_ repo: String, in recipes: [AppRecipe] = all()) -> AppRecipe? {
        recipes.first { $0.huggingFace.caseInsensitiveCompare(repo) == .orderedSame }
    }
}

/// Runs a recipe's web app as an engine: install clones the code and runs its setup; starting a
/// checkpoint starts the app with it; Ghost State then shows "Open <name>", tracks its memory and
/// stops it like any other engine.
public struct AppRecipeAdapter: EngineAdapter {
    public let recipe: AppRecipe
    let root: String
    let models: String

    public init(recipe: AppRecipe, root: String = GhostPaths.appsRoot, models: String = GhostPaths.modelsDirectory) {
        self.recipe = recipe; self.root = root; self.models = models
    }

    public var id: String { recipe.engineID }
    public var displayName: String { recipe.name }
    public var defaultPort: Int { 8700 }
    public var startupTimeout: Double { recipe.startupTimeout }
    public var healthPath: String { recipe.healthPath }
    public var api: EngineAPI { .webApp }
    public var install: InstallRecipe? { InstallRecipe(method: .recipe, package: recipe.id, url: recipe.homepage ?? recipe.source.git) }

    var directory: String { recipe.directory(root: root) }
    var readyMarker: String { directory + "/.ghoststate-ready" }

    public func detect() -> EngineInstall {
        let ready = FileManager.default.fileExists(atPath: readyMarker)
        return EngineInstall(installed: ready, executablePath: ready ? directory : nil)
    }

    public func compatibility(with model: ModelRecord) -> Compatibility {
        let folder = recipe.checkpointDirectory(models: models)
        guard model.path.hasPrefix(folder + "/"), recipe.checkpoints.contains(where: { model.path.hasSuffix("/" + $0.file) }) else {
            return .incompatible("\(recipe.name) runs only its own checkpoints from \(recipe.huggingFace).")
        }
        return .compatible
    }

    public func servedModelName(for model: ModelRecord) -> String { model.name }

    public func launchSpec(for model: ModelRecord, port: Int, options: LaunchOptions) throws -> LaunchSpec {
        guard detect().installed else { throw EngineError.notInstalled(displayName) }
        guard let words = recipe.expand(recipe.start, port: port, checkpoint: model.path, directory: directory), let exe = words.first else {
            throw EngineError.requestFailed("\(recipe.name) needs \(recipe.tools.keys.sorted().joined(separator: ", ")), which could not be found. Install \(recipe.name) again from the Engines screen.")
        }
        return LaunchSpec(executable: exe, arguments: Array(words.dropFirst()) + options.extraArguments,
                          environment: ["PATH": Self.toolPath], workingDirectory: directory)
    }

    /// PATH for the recipe's commands: the usual places plus pixi's and Homebrew's.
    static var toolPath: String {
        let home = NSHomeDirectory()
        return ["\(home)/.pixi/bin", "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"].joined(separator: ":")
    }

    /// Clones the code (fresh, or updates a clone left by an earlier try) and runs the setup steps,
    /// writing everything to `log`. Marks the install ready only when every step succeeded.
    public func runSetup(log: URL) async throws {
        var output = ""
        func step(_ exe: String, _ args: [String], cwd: String?, timeout: Double) async throws {
            output += "\n$ " + ([exe] + args).joined(separator: " ") + "\n"
            let r = try await Exec.run(exe, args, timeout: timeout, environment: ["PATH": Self.toolPath, "GIT_TERMINAL_PROMPT": "0"], cwd: cwd)
            output += r.output
            try? Files.writeAtomically(Data(output.utf8), to: log)
            guard r.code == 0 else {
                let tail = r.output.split(separator: "\n").suffix(15).joined(separator: "\n")
                throw EngineError.requestFailed("Installing \(recipe.name) stopped at “\(([exe] + args).joined(separator: " "))” (exit \(r.code)):\n\(tail)")
            }
        }
        guard let git = AppRecipe.resolveTool("git") else {
            throw EngineError.requestFailed("Installing \(recipe.name) needs git. Install Apple's command line tools: xcode-select --install")
        }
        try? FileManager.default.removeItem(atPath: readyMarker)
        try FileManager.default.createDirectory(atPath: root + "/apps", withIntermediateDirectories: true)
        if FileManager.default.fileExists(atPath: directory + "/.git") {
            try await step(git, ["pull", "--ff-only"], cwd: directory, timeout: 600)
        } else {
            try? FileManager.default.removeItem(atPath: directory)
            var args = ["clone", "--single-branch"]
            if recipe.source.submodules == true { args.append("--recurse-submodules") }
            if let ref = recipe.source.ref { args += ["--branch", ref] }
            try await step(git, args + [recipe.source.git, directory], cwd: root + "/apps", timeout: 1800)
        }
        if recipe.source.submodules == true { try await step(git, ["submodule", "update", "--init", "--recursive"], cwd: directory, timeout: 1800) }
        for words in recipe.setup {
            guard let w = recipe.expand(words, directory: directory, resolve: { AppRecipe.resolveTool($0) ?? $0 }), let exe = w.first else { continue }
            let path = exe.hasPrefix("/") ? exe : (AppRecipe.resolveTool(exe) ?? exe)
            try await step(path, Array(w.dropFirst()), cwd: directory, timeout: 3600)
        }
        guard recipe.expand(recipe.start, directory: directory) != nil else {
            throw EngineError.requestFailed("Setup finished, but \(recipe.name) still cannot find \(recipe.tools.keys.sorted().joined(separator: ", ")).")
        }
        try Files.writeAtomically(Data(Date().formatted(.iso8601).utf8), to: URL(fileURLWithPath: readyMarker))
    }
}
