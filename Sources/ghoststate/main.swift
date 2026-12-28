import Darwin
import Foundation
import GhostCore

// ghoststate: command line access to Ghost State.

/// Every engine id, from the adapters themselves (app recipes included), so help never falls behind.
let engineIDs = EngineManager.standardAdapters().map(\.id).joined(separator: ", ")

let usage = """
ghoststate \(ghostStateVersion): local models and inference engines on this Mac

ENGINES (through the background helper, started automatically)
  ghoststate status                          Memory, engines and recent activity
  ghoststate start MODEL [--engine ID] [--context N] [--memory GB] [--port N] [--yes]
                                             Start a model (MODEL: id, name or unique part of a name).
                                             Engine and context default to the app's choice for the model;
                                             --memory caps Splash's memory; --yes starts one that does not fit.
  ghoststate stop ENGINE                     Stop an engine. ENGINE is one of:
                                             \(engineIDs)
  ghoststate engines                         Which engines are installed, and how to install the others
  ghoststate install ENGINE                  Install a missing engine (Homebrew or uv; asks nothing else)
  ghoststate bench ENGINE                    Measure generation speed of the running model
  ghoststate logs ENGINE [-n LINES]          Recent output of an engine
  ghoststate jobs                            Recent operations

DISCOVER (Hugging Face)
  ghoststate search QUERY                    GGUF models on Hugging Face, most downloaded first
  ghoststate files OWNER/NAME                Download choices, with whether each fits in memory
  ghoststate download OWNER/NAME VARIANT     Download into ~/.ghoststate/models (resumes, verifies)

MODELS AND SYSTEM
  ghoststate models [--json] [--refresh]     Models Ghost State can see, and which engines run them
  ghoststate chat MODEL "message"            Ask a model through the router (starts it if needed)
  ghoststate transcribe FILE [--srt|--vtt]   Write down what a recording says (--english translates it)
  ghoststate connect [TOOL] [--model NAME]   Settings for Claude Code, OpenCode, Cline, Python, curl
  ghoststate claude [MODEL] [-- ARGS]        Start one Claude Code session on a local model (nothing else changes)
  ghoststate idle [MINUTES|off]              Stop models after this long without requests
  ghoststate history [--hours N] [--json]    Memory, swap and speed over time
  ghoststate usage [--hours N] [--json]      Tokens generated through the router, by model and tool
  ghoststate test MODEL [--json]             Coding tests: real tasks, the model's code checked in a sandbox
  ghoststate fit MODEL [--engine ID] [--context N] [--memory GB]
                                             Will the model fit in memory right now, on that engine?
  ghoststate inspect FILE.gguf               Print a GGUF file's metadata
  ghoststate join MODEL                      Join a model's separate parts into one file (for Splash)
  ghoststate library [--json]                Disk use by model kind and free space per disk
  ghoststate reveal MODEL                    Show a model in Finder
  ghoststate trash MODEL [--yes]             Move a model to the Trash (asks you to type its name)
  ghoststate dirs [add|remove PATH]          Extra folders scanned for models
  ghoststate memory [--json]                 Unified memory, swap and pressure
  ghoststate apps [--json]                   What is using memory, by app and kind of app
  ghoststate ps PATTERN [--json]             Processes whose command line matches a regular expression
  ghoststate doctor [--json]                 Check the setup and say what is wrong (safe to paste in an issue)
  ghoststate version
"""

func die(_ message: String, code: Int32 = 1) -> Never {
    FileHandle.standardError.write(Data("ghoststate: \(message)\n".utf8)); exit(code)
}
/// File and download sizes as Finder counts them; memory goes through ByteFormat.memory (see ByteFormat).
func disk(_ bytes: Int64) -> String { ByteFormat.disk(bytes) }
func printJSON<T: Encodable>(_ value: T) {
    print(String(decoding: (try? GhostJSON.encoder(pretty: true).encode(value)) ?? Data("null".utf8), as: UTF8.self))
}
func option(_ name: String, in args: [String]) -> String? {
    guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
    return args[i + 1]
}
extension String {
    func leftPad(_ n: Int) -> String { count >= n ? self : String(repeating: " ", count: n - count) + self }
    func rightPad(_ n: Int) -> String { count >= n ? String(prefix(n)) : self + String(repeating: " ", count: n - count) }
}

let stateDir = GhostPaths.defaultStateDirectory
func client() async -> GhostClient {
    // From this program's real file, never from argv[0] (a bare name when run through PATH).
    let helper = HelperLocator.find()
    // An older helper (or one whose app was moved or deleted) is replaced, as the app does.
    if let helper, await HelperInfo.retireOutdated(stateDirectory: stateDir, helper: helper) { try? await Task.sleep(nanoseconds: 300_000_000) }
    do { return try await GhostClient.connect(stateDirectory: stateDir, launching: helper) }
    catch { die(error.localizedDescription) }
}

func memoryLine(_ m: MemoryInfo) -> String {
    let swapPct = m.swapTotalBytes > 0 ? Int(Double(m.swapUsedBytes) / Double(m.swapTotalBytes) * 100) : 0
    return "Memory  \(ByteFormat.memory(m.availableBytes)) free of \(ByteFormat.macMemory(m.totalBytes)) · swap \(ByteFormat.memory(m.swapUsedBytes)) of \(ByteFormat.memory(m.swapTotalBytes)) (\(swapPct)%) · pressure \(m.pressure.rawValue)"
}

/// Waits for a job and prints its outcome. Exits non-zero on failure.
func finish(_ job: JobRecord, with c: GhostClient) async {
    let done: JobRecord
    do { done = try await c.job(job.id, wait: true) } catch { die(error.localizedDescription) }
    let secs = String(format: "%.1fs", done.elapsed())
    if done.status == .failed { die("\(done.label) failed after \(secs):\n\(done.error ?? "unknown error")") }
    print("✓ \(done.label) (\(secs))")
    if let r = done.result {
        if let stopped = r["stopped"], case .array(let names) = stopped, !names.isEmpty {
            print("  Stopped \(names.compactMap(\.stringValue).joined(separator: ", ")) to free memory")
        }
        if let web = r["web_url"]?.stringValue {
            print("  Open in your browser: \(web)")
        } else if let run = r["run"], let port = run["port"]?.numberValue, let name = run["served_model_name"]?.stringValue {
            print("  OpenAI-compatible API: http://127.0.0.1:\(Int(port))/v1   model name: \(name)")
        }
        if let tps = r["tokens_per_second"]?.numberValue, let toks = r["tokens"]?.numberValue {
            print("  Generation: \(String(format: "%.1f", tps)) tokens/s (\(Int(toks)) tokens)")
            if let ttft = r["time_to_first_token"]?.numberValue {
                var line = "  First token after \(String(format: "%.2f", ttft)) s"
                if let p = r["prompt_tokens_per_second"]?.numberValue, let n = r["prompt_tokens"]?.numberValue {
                    line += " · prompt read at \(String(format: "%.0f", p)) tokens/s (\(Int(n)) tokens)"
                }
                print(line)
            }
        }
    }
}

/// Finds one model by id, exact name or a unique part of its name; exits with a helpful message otherwise.
func findModel(_ query: String, with c: GhostClient) async -> ModelRecord {
    let models: [ModelRecord]
    do { models = try await c.models() } catch { die(error.localizedDescription) }
    var matches = models.filter { $0.id == query || $0.name == query }
    if matches.isEmpty { matches = models.filter { $0.name.localizedCaseInsensitiveContains(query) } }
    guard !matches.isEmpty else { die("no model matches “\(query)”. See `ghoststate models`.") }
    // Prefer models that can run (on the requested engine, if one was named) over helper files.
    if matches.count > 1 {
        let engine = option("--engine", in: CommandLine.arguments)
        let runnable = matches.filter { engine.map($0.engines.contains) ?? !$0.engines.isEmpty }
        if !runnable.isEmpty { matches = runnable }
    }
    guard matches.count == 1 else {
        die("“\(query)” matches \(matches.count) models:\n" + matches.map { "  \($0.name)  (id \($0.id))" }.joined(separator: "\n") + "\nUse the id or a longer name.")
    }
    return matches[0]
}

/// The engine `start` uses for `model`: --engine, else the first that runs it.
/// The engine and context to use: --engine and --context when given, else what the helper chooses
/// for this model, the same as the app's model panel and the router (LaunchDefaults).
func launchChoice(_ model: ModelRecord, _ args: [String], with c: GhostClient) async -> (engine: String?, context: Int, chosen: Bool) {
    // From the helper; an older helper without that route: the same rule here, on its settings.
    var d = try? await c.launchDefaults(modelID: model.id)
    if d == nil { d = LaunchDefaults.choose(for: model, config: GhostConfig.load(from: stateDir), benchmarks: (try? await c.benchmarks()) ?? []) }
    let engine = option("--engine", in: args) ?? d?.engineID
    let context = option("--context", in: args).flatMap(Int.init) ?? d?.contextTokens ?? 32768
    return (engine, context, option("--engine", in: args) == nil || option("--context", in: args) == nil)
}

/// --memory, for the engine that keeps to it (Splash). Elsewhere it is ignored, and the user is told.
func memoryLimit(_ args: [String], engine: String?) -> Double? {
    guard let limit = option("--memory", in: args).flatMap(Double.init) else { return nil }
    guard engine == "splash" else {
        FileHandle.standardError.write(Data("--memory only applies to Splash; \(engine ?? "this engine") loads the whole model, so it is ignored.\n".utf8))
        return nil
    }
    return limit
}

/// The fit estimate for starting `model` on `engine` now, given what is running: the same
/// estimate the app shows (Splash's streaming, what the model used last time on that engine).
func fit(_ model: ModelRecord, context: Int, options: LaunchOptions, engine: String?, with c: GhostClient) async -> FitEstimate? {
    guard let s = try? await c.state() else { return nil }
    let freed = s.engines.compactMap(\.footprintBytes).reduce(Int64(0)) { $0 + Int64($1) }
    let measured = (try? await c.measurements()) ?? []
    return FitEstimate.estimate(model: model, contextTokens: context, options: options, memory: s.system, freedByStopping: freed,
                                measured: measured, engineID: engine, streamsWeights: engine == "splash")
}

var args = Array(CommandLine.arguments.dropFirst())
let json = args.contains("--json"); args.removeAll { $0 == "--json" }

switch args.first {
case "status":
    let c = await client()
    let s: ServiceState
    do { s = try await c.state() } catch { die(error.localizedDescription) }
    if json { printJSON(s); break }
    print(memoryLine(s.system)); print("")
    let nameWidth = s.engines.map(\.name.count).max() ?? 10
    for e in s.engines {
        var line = "\(e.name.rightPad(nameWidth)) \(e.installed ? e.status.rawValue : "not installed")"
        if let r = e.run { line += " · \(r.modelName) · port \(r.port)" }
        if let f = e.footprintBytes { line += " · \(ByteFormat.memory(f)) in use" }
        if e.status == .external { line += e.isService ? " · running on its own" : " · another program is using its port" }
        print(line)
        if let why = e.lastExit { print("           \(why)") }
    }
    if let j = s.jobs.first { print("\nLast: \(j.label) · \(j.status.rawValue)\(j.error.map { " · \($0.split(separator: "\n").first ?? "")" } ?? "")") }

case "start":
    guard args.count >= 2 else { die("which model? See `ghoststate models`.", code: 2) }
    let c = await client()
    let model = await findModel(args[1], with: c)
    let choice = await launchChoice(model, args, with: c)
    guard let engine = choice.engine else {
        die("no installed engine can run \(model.name) (\(model.format.rawValue))."
            + (model.enginesNotInstalled.isEmpty ? "" : " It runs on \(model.enginesNotInstalled.joined(separator: " or ")): install one with `ghoststate install ENGINE` or on the Engines screen."))
    }
    let options = LaunchOptions(port: option("--port", in: args).flatMap(Int.init), contextTokens: choice.context,
                                memoryLimitGB: memoryLimit(args, engine: engine))
    if let f = await fit(model, context: choice.context, options: options, engine: engine, with: c) {
        print((f.verdict == .fits ? "Memory: " : "⚠︎ Memory: ") + f.message)
        // Too big: ask first (or --yes), as the app's start preview does.
        if f.verdict == .tooBig, !args.contains("--yes") {
            guard isatty(0) != 0 else { die("\(model.name) does not fit now. Add --yes to start it anyway.") }
            print("Start it anyway? [y/N] ", terminator: "")
            guard ["y", "yes"].contains(readLine()?.lowercased() ?? "") else { die("not started") }
        }
    }
    print("Starting \(model.name) on \(engine)\(model.kind == .text ? " at \(choice.context / 1024)K context" : "")"
          + (choice.chosen ? ", as the app and the router would (--engine and --context to change)" : "") + "…")
    do { await finish(try await c.start(engineID: engine, modelID: model.id, options: options), with: c) }
    catch { die(error.localizedDescription) }
    // Tools reach every model through the router; the engine's own address is printed above.
    if let port = (try? await c.settings())?.routerPort {
        print("  Through Ghost State's router: http://127.0.0.1:\(port)/v1   model name: \(model.name)")
    }

case "stop", "bench":
    guard args.count >= 2 else { die("which engine? One of: \(engineIDs)", code: 2) }
    let c = await client()
    do {
        let job = args[0] == "stop" ? try await c.stop(engineID: args[1]) : try await c.benchmark(engineID: args[1])
        await finish(job, with: c)
    } catch { die(error.localizedDescription) }

case "engines":
    let c = await client()
    let s: ServiceState
    do { s = try await c.state() } catch { die(error.localizedDescription) }
    if json { printJSON(s.engines); break }
    for e in s.engines {
        var line = "\(e.id.rightPad(10)) \(e.name.rightPad(10)) "
        if e.installed { line += e.executablePath ?? "installed" }
        else if let r = e.install {
            line += "not installed · " + (r.method == .recipe ? "ghoststate install \(e.id)  (gets its code and runs its setup; see \(r.url))"
                : r.method == .release ? "ghoststate install \(e.id)  (downloads the latest release; see \(r.url))"
                : r.command.map { "ghoststate install \(e.id)  (runs: \($0.joined(separator: " ")))" } ?? "download: \(r.url)" + (r.terminalCommand.map { "  (or in a terminal: \($0))" } ?? ""))
        } else { line += "not installed" }
        print(line)
    }

case "install":
    guard args.count >= 2 else { die("which engine? See `ghoststate engines`.", code: 2) }
    let c = await client()
    print("Installing \(args[1])… (this can take a few minutes)")
    do { await finish(try await c.install(engineID: args[1]), with: c) } catch { die(error.localizedDescription) }

case "logs":
    guard args.count >= 2 else { die("which engine? One of: \(engineIDs)", code: 2) }
    let c = await client()
    do { print(try await c.logs(engineID: args[1], lines: Int(option("-n", in: args) ?? "60") ?? 60)) }
    catch { die(error.localizedDescription) }

case "jobs":
    let c = await client()
    let s: ServiceState
    do { s = try await c.state() } catch { die(error.localizedDescription) }
    if json { printJSON(s.jobs); break }
    if s.jobs.isEmpty { print("No recent activity.") }
    for j in s.jobs {
        print("\(j.status.rawValue.rightPad(7)) \(String(format: "%6.1fs", j.elapsed()))  \(j.label)")
        if let e = j.error { print("        \(e.split(separator: "\n").first ?? "")") }
    }

case "models":
    let models: [ModelRecord]
    if let c = await GhostClient.existingClient(stateDir) {
        do { models = try await c.models(refresh: args.contains("--refresh")) } catch { die(error.localizedDescription) }
    } else {
        var roots = ScanRoots.defaults()
        roots.localDirectories += GhostConfig.load(from: stateDir).modelDirectories.map { ($0 as NSString).expandingTildeInPath }
        models = GhostService.scan(roots, overrides: GhostConfig.load(from: stateDir).overrides, adapters: EngineManager.standardAdapters() + (GhostConfig.load(from: stateDir).customEngines ?? []).map { CustomAdapter($0) })
    }
    if json { printJSON(models); break }
    if models.isEmpty { print("No models found. Add a folder with `ghoststate dirs add PATH`."); break }
    let width = min(52, models.map(\.name.count).max() ?? 10)
    for kind in ModelKind.allCases {
        let group = models.filter { $0.kind == kind }
        guard !group.isEmpty else { continue }
        print("\(kind.label.uppercased())  (\(group.count))")
        for m in group {
            let name = m.name.count > width ? String(m.name.prefix(width - 1)) + "…" : m.name.rightPad(width)
            let details = [m.parameters, m.architecture].filter { !$0.isEmpty }.joined(separator: " · ")
            print("  \(name)  \(disk(m.sizeBytes).leftPad(8))  \(m.format.rawValue.rightPad(11)) \(m.quant.rightPad(8)) \((m.engines.isEmpty ? "–" : m.engines.joined(separator: ",")).rightPad(26)) \(details)")
        }
    }
    print("\(models.count) models, \(disk(models.reduce(0) { $0 + $1.sizeBytes })) total")

case "library":
    let c = await client()
    let lib: LibrarySummary
    do { lib = try await c.library() } catch { die(error.localizedDescription) }
    if json { printJSON(lib); break }
    print("\(lib.modelCount) models, \(disk(lib.totalBytes))")
    for kind in ModelKind.allCases { if let b = lib.bytesByKind[kind.rawValue] { print("  \(kind.label.rightPad(10)) \(disk(b).leftPad(9))") } }
    print("")
    for v in lib.volumes {
        print("\(v.name): \(disk(v.freeBytes)) free of \(disk(v.totalBytes)) · models use \(disk(v.modelBytes))")
    }

case "reveal":
    guard args.count >= 2 else { die("which model?", code: 2) }
    let model = await findModel(args[1], with: await client())
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
    p.arguments = ["-R", model.path]
    do { try p.run(); p.waitUntilExit() } catch { die(error.localizedDescription) }

case "trash":
    guard args.count >= 2 else { die("which model?", code: 2) }
    let c = await client()
    let model = await findModel(args[1], with: c)
    let target = Library.trashTarget(for: model)
    print("Move to the Trash: \(target)")
    print("  \(model.name) · \(disk(model.sizeBytes)) · you can put it back from the Trash")
    if !args.contains("--yes") {
        print("Type the model name to confirm: ", terminator: "")
        guard readLine(strippingNewline: true) == model.name else { die("not confirmed; nothing was moved") }
    }
    do {
        let r = try await c.trash(modelID: model.id, confirmName: model.name)
        print("✓ Moved to the Trash (\(disk(r.freedBytes)) freed once the Trash is emptied)")
    } catch { die(error.localizedDescription) }

case "fit":
    guard args.count >= 2 else { die("which model?", code: 2) }
    let c = await client()
    let model = await findModel(args[1], with: c)
    let choice = await launchChoice(model, args, with: c)
    let context = choice.context, engine = choice.engine
    let options = LaunchOptions(contextTokens: context, memoryLimitGB: memoryLimit(args, engine: engine))
    guard let f = await fit(model, context: context, options: options, engine: engine, with: c) else { die("could not read memory") }
    if json { printJSON(f); break }
    print("\(model.name) at \(context / 1024)K context\(engine.map { " on " + $0 } ?? ""): \(f.verdict.rawValue)")
    print("  " + f.message)
    if !f.contextKnown { print("  (context memory is a rough guess: the model's attention layout is unknown)") }

case "idle":
    let c = await client()
    do {
        if args.count >= 2 {
            let minutes = args[1] == "off" ? 0 : Int(args[1]) ?? -1
            guard minutes >= 0 else { die("give a number of minutes, or off", code: 2) }
            _ = try await c.update(GhostSettings(idleUnloadMinutes: minutes))
        }
        let m = try await c.settings().idleUnloadMinutes
        print(m.map { "Models are stopped after \($0) minutes without requests (llama.cpp reports its activity)." } ?? "Idle unloading is off.")
    } catch { die(error.localizedDescription) }

case "history":
    let c = await client()
    let hours = option("--hours", in: args).flatMap(Double.init) ?? 1
    let samples: [HistorySample]
    do { samples = try await c.history(hours: hours, points: 12) } catch { die(error.localizedDescription) }
    if json { printJSON(samples); break }
    if samples.isEmpty { print("No history yet: the helper records every 5 seconds."); break }
    let fmt = DateFormatter(); fmt.dateFormat = hours > 24 ? "EEE HH:mm" : "HH:mm"
    print("time     free      swap    pressure  engine     speed")
    for s in samples {
        let p = s.pressure >= 4 ? "critical" : s.pressure >= 2 ? "warning" : "normal"
        let engine = s.engineBytes.map { ByteFormat.memory($0) } ?? "–"
        let speed = s.tokensPerSecond.map { $0 > 0 ? String(format: "%.0f tok/s", $0) : "idle" } ?? ""
        print("\(fmt.string(from: s.time).rightPad(8)) \(ByteFormat.memory(s.availableBytes).leftPad(8))  \(ByteFormat.memory(s.swapUsedBytes).leftPad(8))  \(p.rightPad(8))  \(engine.rightPad(9))  \(speed)")
    }

case "test":
    guard args.count >= 2 else { die("usage: ghoststate test MODEL", code: 2) }
    let c = await client()
    let port = (try? await c.settings())?.routerPort ?? ModelRouter.defaultPort
    let name = await findModel(args[1], with: c).name
    if !json { print("Coding tests for \(name): \(CodingSuite.tasks.count) tasks; the model's code runs in a sandbox (no network, no writes outside a scratch folder).\n") }
    let summary = await CodingSuite.run(model: name, port: port) { r in
        guard !json else { return }
        let mark = r.passed ? "✓" : "✗"
        print("\(mark) \(r.title.rightPad(18)) \(String(format: "%5.1f s", r.seconds))\(r.passed ? "" : "  " + r.detail.replacingOccurrences(of: "\n", with: " ").prefix(90))")
    }
    if json { printJSON(summary); break }
    print("\n\(summary.passed) of \(summary.results.count) passed in \(String(format: "%.0f", summary.seconds)) s")

case "usage":
    let c = await client()
    let hours = option("--hours", in: args).flatMap(Double.init) ?? 24
    let report: UsageReport
    do { report = try await c.usage(hours: hours, buckets: 1) } catch { die(error.localizedDescription) }
    if json { printJSON(report); break }
    if report.requests == 0 { print("No requests through the router in the last \(Int(hours)) hours."); break }
    print("\(report.totalTokens) tokens in \(report.requests) requests" + (report.averageTokensPerSecond.map { String(format: ", %.0f tok/s on average", $0) } ?? ""))
    print("\nBy model")
    for (m, t) in report.tokensByModel.sorted(by: { $0.value > $1.value }) { print("  \(m.rightPad(40)) \(t)") }
    print("\nBy tool")
    for (m, t) in report.tokensByTool.sorted(by: { $0.value > $1.value }) { print("  \(m.rightPad(40)) \(t)") }

case "chat":
    guard args.count >= 3 else { die("usage: ghoststate chat MODEL \"message\"", code: 2) }
    let c = await client()
    let port = (try? await c.settings())?.routerPort ?? ModelRouter.defaultPort
    let name = await findModel(args[1], with: c).name
    var thinking = false
    do {
        for try await event in RouterChat.stream(model: name, messages: [.init(role: "user", content: args[2])], port: port) {
            switch event {
            case .thinking: if !thinking { thinking = true; FileHandle.standardError.write(Data("(thinking…)\n".utf8)) }
            case .text(let t): print(t, terminator: ""); fflush(stdout)
            case .done(let st):
                print("")
                fflush(stdout)   // the answer's line ends before the figures, which go to stderr
                let tps = st.tokensPerSecond.map { String(format: "%.1f tok/s · ", $0) } ?? ""
                FileHandle.standardError.write(Data("\(tps)\(st.completionTokens ?? 0) tokens · \(String(format: "%.1f", st.seconds)) s\n".utf8))
            }
        }
    } catch { die(error.localizedDescription) }

case "transcribe":
    guard args.count >= 2 else { die("usage: ghoststate transcribe FILE [--srt | --vtt] [--english] [--language xx] [--model NAME]", code: 2) }
    let file = (args[1] as NSString).expandingTildeInPath
    guard let sound = FileManager.default.contents(atPath: file) else { die("Cannot read \(file)") }
    let c = await client()
    let port = (try? await c.settings())?.routerPort ?? ModelRouter.defaultPort
    let english = args.contains("--english"), format = args.contains("--srt") ? "srt" : args.contains("--vtt") ? "vtt" : "text"
    var form: [Multipart.Part] = [.init(name: "file", headers: "Content-Disposition: form-data; name=\"file\"; filename=\"audio\"", data: sound)]
    Multipart.set(&form, "model", option("--model", in: args) ?? "whisper-1")
    Multipart.set(&form, "response_format", format)
    if let l = option("--language", in: args) { Multipart.set(&form, "language", l) }
    do {
        let r = try await HTTPClient.post(URL(string: "http://127.0.0.1:\(port)/v1/audio/\(english ? "translations" : "transcriptions")")!, body: Multipart.encode(form, boundary: "ghoststate-form"),
                                          contentType: "multipart/form-data; boundary=ghoststate-form", timeout: 3600)
        let text = String(decoding: r.body, as: UTF8.self)
        guard r.status == 200 else { die((try? JSONDecoder().decode(JSONValue.self, from: r.body))?["error"]?["message"]?.stringValue ?? text) }
        print(text)
    } catch { die(error.localizedDescription) }

case "search":
    guard args.count >= 2 else { die("search for what? e.g. ghoststate search qwen3 coder", code: 2) }
    let c = await client()
    let query = args.dropFirst().filter { !$0.hasPrefix("--") }.joined(separator: " ")
    let found: [HubModel]
    do { found = try await c.hubSearch(query) } catch { die(error.localizedDescription) }
    if json { printJSON(found); break }
    if found.isEmpty { print("No GGUF models on Hugging Face match “\(query)”."); break }
    for m in found {
        let dl = m.downloads.map { $0 >= 1_000_000 ? String(format: "%.1fM", Double($0) / 1e6) : $0 >= 1000 ? "\($0 / 1000)K" : "\($0)" } ?? "–"
        print("\(m.id.rightPad(56)) \(dl.leftPad(7)) downloads\(m.gated == true ? "  (gated)" : "")")
    }
    print("\nSee the download choices with: ghoststate files OWNER/NAME")

case "files":
    guard args.count >= 2 else { die("which repository? e.g. ghoststate files unsloth/Qwen3-0.6B-GGUF", code: 2) }
    let c = await client()
    let choices: [HubChoice]
    do { choices = try await c.hubVariants(repo: args[1]) } catch { die(error.localizedDescription) }
    if json { printJSON(choices); break }
    if choices.isEmpty { print("\(args[1]) has no GGUF files."); break }
    for ch in choices {
        let mark = ch.downloaded ? "downloaded" : ch.fit.verdict == .fits ? "fits" : ch.fit.verdict == .tight ? "fits if you close apps" : "too big for this Mac"
        print("\(ch.variant.name.rightPad(48)) \(disk(ch.variant.totalBytes).leftPad(9))  \(mark)\(ch.variant.files.count > 1 ? "  (\(ch.variant.files.count) files)" : "")")
    }
    print("\nDownload with: ghoststate download \(args[1]) NAME")

case "download":
    guard args.count >= 3 else { die("usage: ghoststate download OWNER/NAME VARIANT", code: 2) }
    let c = await client()
    let job: JobRecord
    do { job = try await c.hubDownload(repo: args[1], variant: args[2]) } catch { die(error.localizedDescription) }
    print("Downloading \(args[2]) from \(args[1]) into ~/.ghoststate/models…")
    while true {
        guard let j = try? await c.job(job.id), j.status == .running else { break }
        if let p = j.progress { print(String(format: "\r  %3.0f%%", p * 100), terminator: ""); fflush(stdout) }
        try? await Task.sleep(nanoseconds: 1_000_000_000)
    }
    print("")
    await finish(job, with: c)

case "connect":
    let c = await client()
    let settings = try? await c.settings()
    let port = settings?.routerPort ?? ModelRouter.defaultPort
    let models: [ModelRecord] = ((try? await c.models()) ?? []).filter { $0.kind == .text && !$0.engines.isEmpty }
    let running = (try? await c.state())?.engines.compactMap(\.run).first?.modelName
    // One step at a time: as a single expression it takes the compiler seconds, and Xcode 16 may give up.
    var chosen: String?
    if let name = option("--model", in: args) { chosen = models.first { $0.name.localizedCaseInsensitiveContains(name) }?.name ?? name }
    if chosen == nil { chosen = running }
    if chosen == nil, let id = settings?.routerDefaultModelID { chosen = models.first { $0.id == id }?.name }
    let model: String = chosen ?? models.first?.name ?? "MODEL"
    let toolName = args.count >= 2 && !args[1].hasPrefix("--") ? args[1].lowercased() : nil
    let tools = ConnectGuide.Tool.allCases.filter { t in toolName == nil || t.rawValue.lowercased() == toolName || t.title.lowercased().replacingOccurrences(of: " ", with: "") == toolName }
    guard !tools.isEmpty else { die("unknown tool; choose one of: " + ConnectGuide.Tool.allCases.map { $0.title.lowercased().replacingOccurrences(of: " ", with: "") }.joined(separator: ", "), code: 2) }
    print("Model router: \(ConnectGuide.baseURL(port: port))/v1  (OpenAI and Anthropic APIs; starts models on demand)")
    print("Model: \(model)\n")
    for t in tools {
        let snip = ConnectGuide.snippet(for: t, model: model, port: port, contextTokens: settings?.routerContextTokens ?? 32768,
                                        allModels: models.map(\.name))
        print("== \(t.title)\n\(snip.instructions)\n\n\(snip.text)\n")
    }

case "claude":
    // One Claude Code session on a local model: the settings go to that process only, never to the
    // shell or ~/.claude/settings.json, so other sessions keep using the Claude account.
    let split = args.firstIndex(of: "--")
    let own = Array(args[1..<(split ?? args.count)]), extra = split.map { Array(args[($0 + 1)...]) } ?? []
    let c = await client()
    let settings = try? await c.settings()
    let models: [ModelRecord] = ((try? await c.models()) ?? []).filter { $0.kind == .text && !$0.engines.isEmpty }
    let running = (try? await c.state())?.engines.compactMap(\.run).first?.modelName
    let model: String
    if let want = own.first(where: { !$0.hasPrefix("-") }) {
        let hits = models.filter { $0.name == want || $0.id == want || $0.name.localizedCaseInsensitiveContains(want) }
        guard let m = hits.first(where: { $0.name == want }) ?? (hits.count == 1 ? hits.first : nil) else {
            die(hits.isEmpty ? "no model matches \(want); see ghoststate models" : "\(want) matches several models: " + hits.map(\.name).joined(separator: ", "))
        }
        model = m.name
    } else if let r = running {
        model = r
    } else {
        die("which model? e.g. ghoststate claude \(models.first?.name ?? "MODEL")", code: 2)
    }
    guard let claude = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":")
        .map({ "\($0)/claude" }).first(where: { FileManager.default.isExecutableFile(atPath: $0) })
        ?? ["\(NSHomeDirectory())/.local/bin/claude", "/opt/homebrew/bin/claude", "/usr/local/bin/claude"]
            .first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else {
        die("Claude Code (claude) is not installed or not on PATH")
    }
    var env = ProcessInfo.processInfo.environment
    env["ANTHROPIC_API_KEY"] = nil   // an account key would take precedence over the local address
    for (k, v) in ConnectGuide.claudeEnvironment(model: model, port: settings?.routerPort ?? ModelRouter.defaultPort,
                                                 contextTokens: settings?.routerContextTokens ?? 32768) { env[k] = v }
    FileHandle.standardError.write(Data("ghoststate: Claude Code on \(model) through Ghost State (this session only)\n".utf8))
    let argv = [claude] + extra
    let cArgs = argv.map { strdup($0) } + [nil]
    let cEnv = env.map { strdup("\($0.key)=\($0.value)") } + [nil]
    execve(claude, cArgs, cEnv)
    die("could not start \(claude): \(String(validatingCString: strerror(errno)) ?? "error \(errno)")")

case "apps":
    let engines = ((try? await client().state())?.engines ?? []).compactMap { $0.run?.pid }.filter { $0 > 0 }
    let apps = AppMemory.snapshot(excluding: Set(engines))
    if args.contains("--json") { printJSON(apps); break }
    let mem = SystemStats.memory()
    let gib = { (b: UInt64) in ByteFormat.memory(b) }
    let share = QuitAdvice.reclaimShare(memory: mem, apps: apps)
    print("In use \(gib(mem.totalBytes - mem.availableBytes)) of \(ByteFormat.macMemory(mem.totalBytes)). App figures are Activity Monitor's (they include compressed")
    print("and swapped memory); quitting an app frees about \(Int(share * 100))% of its figure right now.\n")
    for (c, b) in AppMemory.byCategory(apps) { print(c.title.rightPad(24) + gib(b).leftPad(9)) }
    print("")
    for a in apps.prefix(15) {
        print(a.name.rightPad(32) + gib(a.bytes).leftPad(9) + "  " + a.category.title + (a.processCount > 1 ? " · \(a.processCount) processes" : ""))
    }

case "inspect":
    guard args.count >= 2 else { die("which file?", code: 2) }
    guard let kv = GGUFHeader.read(path: (args[1] as NSString).expandingTildeInPath) else { die("not a readable GGUF file") }
    for key in kv.keys.sorted() {
        let v: String
        switch kv[key]! {
        case .string(let s): v = s.count > 80 ? String(s.prefix(80)) + "…" : s
        case .int(let i): v = "\(i)"
        case .uint(let u): v = "\(u)"
        case .float(let f): v = "\(f)"
        case .bool(let b): v = "\(b)"
        case .array(let n): v = "[\(n) items]"
        case .intArray(let a): v = a.count <= 16 ? "\(a)" : "[\(a.count) values: \(a.prefix(8).map(String.init).joined(separator: ", "))…]"
        }
        print("\(key) = \(v)")
    }

case "join":
    guard args.count >= 2 else { die("which model?", code: 2) }
    let c = await client()
    let model = await findModel(args[1], with: c)
    let job: JobRecord
    do { job = try await c.join(modelID: model.id) } catch { die(error.localizedDescription) }
    print("Joining \(model.name) into one file (\(disk(model.sizeBytes + (model.companions.engram.map { Int64(Files.size(atPath: $0)) } ?? 0))))…")
    while true {
        guard let j = try? await c.job(job.id) else { break }
        if j.status != .running { break }
        if let p = j.progress { print(String(format: "\r  %3.0f%%", p * 100), terminator: ""); fflush(stdout) }
        try? await Task.sleep(nanoseconds: 1_000_000_000)
    }
    print("")
    await finish(job, with: c)
    if let copy = (try? await c.models())?.first(where: { $0.id == model.id })?.joinedCopyPath { print("  \(copy)") }

case "dirs":
    var config = GhostConfig.load(from: stateDir)
    if args.count >= 3, args[1] == "add" || args[1] == "remove" {
        let path = URL(fileURLWithPath: (args[2] as NSString).expandingTildeInPath).standardizedFileURL.path
        if args[1] == "add" {
            guard Files.isDirectory(atPath: path) else { die("\(path) is not a folder") }
            if !config.modelDirectories.contains(path) { config.modelDirectories.append(path) }
        } else {
            config.modelDirectories.removeAll { $0 == path }
        }
        do { try config.save(to: stateDir) } catch { die(error.localizedDescription) }
    }
    if config.modelDirectories.isEmpty { print("No extra folders. LM Studio and the Hugging Face cache are always scanned.") }
    config.modelDirectories.forEach { print($0) }

case "memory":
    let m = SystemStats.memory()
    if json { printJSON(m); break }
    print(memoryLine(m))

case "ps":
    guard args.count >= 2 else { die("ps needs a pattern", code: 2) }
    let pids = Set(Processes.pids(matching: args[1]))
    let matches = Processes.all().filter { pids.contains($0.pid) }
    if json { printJSON(matches); break }
    for p in matches {
        print("\(String(p.pid).leftPad(7))  \((Processes.footprint(p.pid).map { ByteFormat.memory($0) } ?? "?").leftPad(8))  \(p.commandLine.prefix(120))")
    }
    if matches.isEmpty { print("No matching processes.") }

case "doctor":
    let report = await Doctor.run(stateDirectory: stateDir)
    if json { printJSON(report) } else { print(report.text) }
    if !report.problems.isEmpty { exit(1) }

case "version", "--version", "-v":
    print(ghostStateVersion)

case nil, "help", "--help", "-h":
    print(usage)

default:
    die("unknown command “\(args[0])”.\n\n\(usage)", code: 2)
}
