import Foundation

/// How a try of an engine went, step by step, in words for the person who added it.
public struct EngineTest: Codable, Sendable, Hashable {
    public enum Mark: String, Codable, Sendable { case doing, done, warning, failed }
    public struct Step: Codable, Sendable, Hashable {
        public var title: String
        public var mark: Mark
        public var detail: String
    }
    /// What was tried, to tell an old result from one for what the form says now.
    public var engine: CustomEngine
    public var modelName: String
    public var steps: [Step] = []
    public var finished = false
    /// What the program printed.
    public var output = ""
    /// macOS stopped it from running, because of where it came from.
    public var blockedByMac = false
    public var tokensPerSecond: Double?

    public var passed: Bool { finished && !steps.isEmpty && steps.allSatisfy { $0.mark == .done || $0.mark == .warning } }

    /// Whether a downloaded file still has macOS's mark on it.
    static func isQuarantined(_ path: String) -> Bool { getxattr(path, "com.apple.quarantine", nil, 0, 0, 0) >= 0 }
}

/// Tries an engine: starts it with a model, asks it one question and stops it. The program is its own process,
/// apart from the engines that are running, so a failed try leaves them as they are.
public actor EngineTester {
    private let supervisor: Supervisor
    private let interval: UInt64
    private(set) public var latest: EngineTest?
    private var task: Task<Void, Never>?
    static let key = "try"
    static let question = "What is the capital of France? Answer in one word."

    public init(stateDirectory: URL, interval: Double = 0.25) {
        supervisor = Supervisor(stateDirectory: stateDirectory.appendingPathComponent("engine-test"))
        self.interval = UInt64(interval * 1e9)
    }

    /// Ends a try the last helper left running.
    public func clearLeftovers() async {
        for p in await supervisor.adoptPrevious() { _ = await supervisor.stop(key: p.key, grace: 5) }
    }

    /// Begins a try, ending one that is under way.
    @discardableResult
    public func begin(_ engine: CustomEngine, copy: String? = nil, model: ModelRecord, available: Int64, startWithin: Double = 120) async -> EngineTest {
        await cancel()
        let first = EngineTest(engine: engine, modelName: model.name)
        latest = first
        task = Task { await self.run(first, program: copy ?? engine.program, model: model, available: available, startWithin: startWithin) }
        return first
    }

    public func cancel() async {
        guard let t = task else { return }
        t.cancel()
        await t.value
        task = nil
    }

    /// Waits for the try under way.
    public func finish() async -> EngineTest? { await task?.value; return latest }

    private func run(_ start: EngineTest, program: String, model: ModelRecord, available: Int64, startWithin: Double) async {
        var t = start
        var engine = start.engine
        engine.program = program   // the copy that will be kept, when there is one
        func show() { latest = t }
        if engine.isServer { await tryServer(t); return }
        func step(_ title: String) { t.steps.append(.init(title: title, mark: .doing, detail: "")); show() }
        func mark(_ m: EngineTest.Mark, _ title: String? = nil, _ detail: String = "") {
            let i = t.steps.count - 1
            t.steps[i].mark = m; t.steps[i].detail = detail
            if let title { t.steps[i].title = title }
            show()
        }
        func end() async {
            t.output = await supervisor.logTail(Self.key, lines: 200)
            // Only this try's part: each launch starts with a line of its own.
            if let r = t.output.range(of: "\n=== ", options: .backwards) { t.output = String(t.output[r.upperBound...]) }
            _ = await supervisor.stop(key: Self.key, grace: 5)
            t.finished = true
            show()
        }

        step("Found the program")
        if let p = engine.programProblem { mark(.failed, "Program not found", p); t.finished = true; show(); return }
        var made = ""
        if access(engine.program, X_OK) != 0 {
            // Downloads arrive without permission to run. macOS's own check of where it came from is left alone.
            guard chmod(engine.program, 0o755) == 0 else {
                mark(.failed, "Not allowed to run it", "The file isn't marked as a program, and Ghost State can't change that."); t.finished = true; show(); return
            }
            made = "It wasn't marked as a program, so Ghost State marked it."
        }
        mark(.done, nil, made)

        let needs = model.sizeBytes + (512 << 20)
        guard needs < available else {
            t.steps.append(.init(title: "Not enough free memory", mark: .failed,
                                 detail: "\(model.name) needs about \(ByteCountFormatter.string(fromByteCount: needs, countStyle: .memory)), and \(ByteCountFormatter.string(fromByteCount: max(0, available), countStyle: .memory)) is free. Pick a smaller model, or stop one that's running."))
            t.finished = true; show(); return
        }

        step("Starting")
        let quarantined = EngineTest.isQuarantined(engine.program)
        guard let port = (8480...8499).first(where: { !Ports.isOpen($0) }) else {
            mark(.failed, "No free port", "Ports 8480 to 8499 are all in use."); t.finished = true; show(); return
        }
        let adapter = CustomAdapter(engine)
        let began = Date()
        do {
            let spec = try adapter.launchSpec(for: model, port: port, options: LaunchOptions(contextTokens: 4096))
            _ = try await supervisor.launch(key: Self.key, spec: spec)
        } catch { mark(.failed, "Did not start", error.localizedDescription); await end(); return }

        var path: String?
        while path == nil {
            if Task.isCancelled { mark(.failed, "Stopped", "You stopped the test."); await end(); return }
            if let code = await supervisor.exitCode(Self.key) {
                let log = await supervisor.logTail(Self.key, lines: 40)
                // SIGKILL before a word is printed, on a file from the web, is macOS refusing it.
                if code == 137, quarantined {
                    t.blockedByMac = true
                    mark(.failed, "macOS blocked it", "It was downloaded from the web and isn't from a developer Apple knows.")
                } else {
                    let alone = program != start.engine.program && log.contains("Library not loaded")
                    let why = alone ? "It needs the files that came beside it. Untick the copy under Program, keep it where it is, and test again." : EngineError.keyLine(log: log)
                    mark(.failed, "Quit while starting", why ?? "It ended with code \(code). What it printed is below.")
                }
                await end(); return
            }
            path = await CustomAdapter.readyPath(port: port)
            if path == nil, Date().timeIntervalSince(began) > startWithin {
                let open = Ports.isOpen(port)
                t.blockedByMac = quarantined && !open
                mark(.failed, "Not ready in \(Int(startWithin)) seconds",
                     open ? "It listens on port \(port), but neither /health nor /v1/models said it was ready."
                         : quarantined ? "macOS may be asking whether to allow it."
                         : "Nothing answered on port \(port). Check that {port} is in the right place in the start options.")
                await end(); return
            }
            if path == nil { try? await Task.sleep(nanoseconds: interval) }
        }
        mark(.done, "Started", String(format: "Ready in %.1f s, at %@", Date().timeIntervalSince(began), path ?? ""))

        if Ports.answersOnNetwork(port) {
            t.steps.append(.init(title: "Open to your network", mark: .warning,
                                 detail: "Other devices can reach it. If it has an option for its address, such as --host 127.0.0.1, add it."))
            show()
        }

        step("Answering a question")
        let name = await adapter.runningModelName(port: port, modelName: model.name, modelPath: model.path) ?? adapter.servedModelName(for: model)
        let a = await ask(port: port, model: name)
        if Task.isCancelled { mark(.failed, "Stopped", "You stopped the test."); await end(); return }
        guard a.problem == nil else { mark(.failed, "Did not answer", a.problem ?? ""); await end(); return }
        mark(.done, "Answered a question", a.shown)

        step("Streams its answers")
        if a.chunks > 1 {
            t.tokensPerSecond = a.speed
            mark(.done, nil, a.speed.map { String(format: "%.0f tok/s", $0) } ?? "")
        } else { mark(.warning, "Doesn't stream", "Answers arrive all at once, so Chat shows nothing until each is finished.") }

        step("Stopping")
        let stopped = await supervisor.stop(key: Self.key, grace: 10)
        if stopped.stopped, !stopped.forced { mark(.done, "Stopped cleanly") }
        else if stopped.stopped { mark(.warning, "Had to be forced to stop", "It ignored a request to quit for 10 seconds.") }
        else { mark(.failed, "Would not stop") }
        await end()
    }

    /// Tries a server the person runs: asks for its models, then a question. It is left running.
    private func tryServer(_ start: EngineTest) async {
        var t = start
        func add(_ title: String, _ mark: EngineTest.Mark, _ detail: String) {
            if t.steps.last?.mark == .doing { t.steps.removeLast() }
            t.steps.append(.init(title: title, mark: mark, detail: detail))
            latest = t
        }
        func end() { t.finished = true; latest = t }
        guard let address = t.engine.address.flatMap({ try? ServerAddress.read($0) }), let model = t.engine.serves else {
            add("No address", .failed, t.engine.problem ?? ""); end(); return
        }
        add("Connecting", .doing, "")
        let look = await address.look()
        guard let offered = look.models else { add("Did not connect", .failed, look.problem ?? ""); end(); return }
        guard offered.contains(model) else { add("Model not there", .failed, "It no longer offers \(model). Press Check to read its models again."); end(); return }
        add("Connected", .done, "It offers \(offered.count == 1 ? "1 model" : "\(offered.count) models")")
        if Ports.answersOnNetwork(address.port) { add("Open to your network", .warning, "Other devices can reach this server too. That is set where you start it.") }
        add("Answering a question", .doing, "")
        let a = await ask(port: address.port, path: address.path, model: model)
        if Task.isCancelled { add("Stopped", .failed, "You stopped the test."); end(); return }
        if let why = a.problem { add("Did not answer", .failed, why); end(); return }
        add("Answered a question", .done, a.shown)
        t.tokensPerSecond = a.speed
        if a.chunks > 1 { add("Streams its answers", .done, a.speed.map { String(format: "%.0f tok/s", $0) } ?? "") }
        else { add("Doesn't stream", .warning, "Answers arrive all at once, so Chat shows nothing until each is finished.") }
        end()
    }

    struct Answer { var shown = "", chunks = 0, speed: Double?, problem: String? }

    private func ask(port: Int, path: String = "/v1", model: String) async -> Answer {
        let body: JSONValue = ["model": .string(model), "messages": [["role": "user", "content": .string(Self.question)]],
                               "max_tokens": 256, "temperature": 0, "stream": true, "stream_options": ["include_usage": true]]
        var a = Answer(), status = 0, plain = "", said = "", thought = "", tokens: Double?, first: Date?, last: Date?
        do {
            for try await line in HTTPClient.streamLines(URL(string: "http://127.0.0.1:\(port)\(path)/chat/completions")!, json: body, timeout: 90) {
                if line.hasPrefix("status: ") { status = Int(line.dropFirst(8)) ?? 0; continue }
                guard line.hasPrefix("data:") else { plain += line; continue }
                let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                if payload == "[DONE]" { break }
                guard let event = try? GhostJSON.decoder().decode(JSONValue.self, from: Data(payload.utf8)) else { continue }
                tokens = event["usage"]?["completion_tokens"]?.numberValue ?? tokens
                guard case .array(let choices)? = event["choices"], let delta = choices.first?["delta"] else { continue }
                let words = delta["content"]?.stringValue ?? "", thinking = delta["reasoning_content"]?.stringValue ?? delta["reasoning"]?.stringValue ?? ""
                if words.isEmpty, thinking.isEmpty { continue }
                said += words; thought += thinking
                a.chunks += 1
                if first == nil { first = Date() }
                last = Date()
            }
        } catch { a.problem = "The connection ended: \(error.localizedDescription)"; return a }
        let whole = try? GhostJSON.decoder().decode(JSONValue.self, from: Data(plain.utf8))
        guard status == 200 else {
            let why = whole?["error"]?["message"]?.stringValue ?? whole?["error"]?.stringValue
            a.problem = status == 404 ? "It has nothing at \(path)/chat/completions, the address Ghost State uses."
                : "It answered with error \(status)" + (why.map { ": " + $0.prefix(200) } ?? ".")
            return a
        }
        if a.chunks == 0, case .array(let choices)? = whole?["choices"], let m = choices.first?["message"] {
            said = m["content"]?.stringValue ?? ""; thought = m["reasoning_content"]?.stringValue ?? ""
        }
        if let r = said.range(of: "</think>") { said = String(said[r.upperBound...]) }
        said = said.trimmingCharacters(in: .whitespacesAndNewlines)
        if said.isEmpty, thought.isEmpty { a.problem = "It accepted the question, but its answer was empty."; return a }
        let n = tokens ?? Double(a.chunks)
        if let first, let last, n >= 2, last.timeIntervalSince(first) > 0.02 { a.speed = (n - 1) / last.timeIntervalSince(first) }
        let line = said.replacingOccurrences(of: "\n", with: " ")
        a.shown = said.isEmpty || said.hasPrefix("<think>") ? "It was still thinking when the test's limit was reached." : "“\(line.prefix(80))\(line.count > 80 ? "…" : "")”"
        return a
    }
}
