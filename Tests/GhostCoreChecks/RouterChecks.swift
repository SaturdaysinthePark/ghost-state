import Foundation
import ImageIO
import GhostCore

/// A service plus a router on random ports, with fake engines.
struct RouterHarness {
    let h: ServiceHarness
    let router: HTTPServer
    let port: Int

    static func make(fakeArguments: [String] = []) async throws -> RouterHarness {
        let h = try await ServiceHarness.make(adapters: [FakeAdapter(id: "fa", displayName: "Fake A", defaultPort: freePort(), fakeArguments: fakeArguments),
                                                         FakeAdapter(id: "fb", displayName: "Fake B", defaultPort: freePort())])
        let r = ModelRouter(service: h.service)
        let server = HTTPServer(port: 0, bodyLimit: 64 << 20) { await r.handle($0) }
        return RouterHarness(h: h, router: server, port: Int(try server.start()))
    }

    func post(_ path: String, _ body: JSONValue, headers: [String: String] = [:]) async throws -> HTTPClient.Response {
        try await HTTPClient.request(URL(string: "http://127.0.0.1:\(port)\(path)")!, method: "POST", json: body, headers: headers, timeout: 30)
    }

    func stream(_ path: String, _ body: JSONValue) async throws -> [String] {
        var lines: [String] = []
        for try await l in HTTPClient.streamLines(URL(string: "http://127.0.0.1:\(port)\(path)")!, json: body, timeout: 30) { lines.append(l) }
        return lines
    }

    /// Runs `body` with a fresh router and always stops everything before returning, even when
    /// `body` throws, so no fake engine outlives the check run.
    static func with(fakeArguments: [String] = [], _ body: (RouterHarness) async throws -> Void) async throws {
        let r = try await make(fakeArguments: fakeArguments)
        do { try await body(r) } catch { await r.stop(); throw error }
        await r.stop()
    }

    func stop() async {
        for e in await h.service.engines.currentRuns() { _ = try? await h.service.engines.stop(engineID: e.engineID) }
        router.stop(); h.server.stop()
    }
}

/// A fake MLX Audio: one server for every audio model, running alongside the language model.
struct FakeAudioAdapter: EngineAdapter {
    let id = "mlx-audio"
    let displayName = "Fake Audio"
    let defaultPort: Int
    let startupTimeout: Double = 15
    let healthPath = "/health"
    var api: EngineAPI { .audio }
    var runsAlongside: Bool { true }
    var servesAnyModel: Bool { true }
    func detect() -> EngineInstall { EngineInstall(installed: true, executablePath: FakeAdapter.binary) }
    func compatibility(with model: ModelRecord) -> Compatibility {
        model.kind == .speech || model.kind == .voice ? .compatible : .incompatible("audio only")
    }
    func servedModelName(for model: ModelRecord) -> String { model.path }
    func launchSpec(for model: ModelRecord, port: Int, options: LaunchOptions) throws -> LaunchSpec {
        LaunchSpec(executable: FakeAdapter.binary, arguments: ["--port", String(port)])
    }
}

func makeRouterChecks() -> [Check] { [
    ("helper: told to stop, it lets answers being streamed finish first, within a limit (LIFE-02)", {
        try await RouterHarness.with { r in
            let engines = await r.h.service.engines
            await engines.routedRequest(engineID: "fa", started: true)
            let t0 = Date()
            Task { try? await Task.sleep(nanoseconds: 600_000_000); await engines.routedRequest(engineID: "fa", started: false) }
            let left = await r.h.service.drain(timeout: 5)
            let waited = Date().timeIntervalSince(t0)
            expectEqual(left, 0)
            expect(waited >= 0.5 && waited < 2, "waited \(waited) s for a 0.6 s answer")
            // One that never ends does not hold the helper past the limit.
            await engines.routedRequest(engineID: "fa", started: true)
            let t1 = Date()
            expectEqual(await r.h.service.drain(timeout: 0.5), 1)
            expect(Date().timeIntervalSince(t1) < 1.5, "drain ignored its limit")
            await engines.routedRequest(engineID: "fa", started: false)
        }
    }),
    ("router: a model that keeps crashing is not restarted at once; one crash is let go (ACT-02, LIFE-04)", {
        let t = Date()
        typealias S = GhostService.RouterSetback
        expect(GhostService.routerHoldOff(S(count: 1, last: t, reason: "Gone.", crash: true), modelName: "M", now: t.addingTimeInterval(1)) == nil,
               "a single crash holds the model back")
        let twice = GhostService.routerHoldOff(S(count: 2, last: t, reason: "macOS ended it.", crash: true), modelName: "M", now: t.addingTimeInterval(5))
        expect(twice?.contains("stopped unexpectedly 2 times") == true && twice?.contains("again in 25 s") == true, twice ?? "nil")
        expect(GhostService.routerHoldOff(S(count: 2, last: t, reason: "x", crash: true), modelName: "M", now: t.addingTimeInterval(31)) == nil,
               "still held after the wait")
        // Failed starts double: 30 s, 1 min, 2 min … at most 10 min.
        expectEqual([1, 2, 3, 6, 9].map { GhostService.routerBackoff($0) }, [30, 60, 120, 600, 600])
        let fourth = GhostService.routerHoldOff(S(count: 4, last: t, reason: "Bad file.", crash: false), modelName: "M", now: t.addingTimeInterval(60))
        expect(fourth?.hasPrefix("Bad file.") == true && fourth?.contains("again in 3 min") == true, fourth ?? "nil")
    }),
    ("router: a model that failed to start is not started again on every request (ACT-02)", {
        try await RouterHarness.with(fakeArguments: ["--fail-at-start"]) { r in
            await r.h.service.restore()
            let body: JSONValue = ["model": "Tiny-Q4_K_M", "messages": [["role": "user", "content": "hi"]]]
            var statuses: [Int] = []
            var last = ""
            for _ in 0..<5 {
                let resp = try await r.post("/v1/chat/completions", body)
                statuses.append(resp.status)
                last = String(decoding: resp.body, as: UTF8.self)
            }
            let starts = try await r.h.client.state().jobs.filter { $0.kind == "start" }
            expect(statuses.allSatisfy { $0 == 503 }, "statuses \(statuses)")
            expectEqual(starts.count, 1)
            expect(last.contains("exited during startup"), "the refusal does not give the reason: \(last)")
            expect(last.contains("again in"), "the refusal does not say when it is tried again: \(last)")
            // Starting it by hand always tries again.
            let manual = try await r.h.client.start(engineID: "fa", modelID: try await r.h.client.models().first { $0.name == "Tiny-Q4_K_M" }!.id)
            expect(manual.kind == "start", "a start by hand was refused")
        }
    }),
    ("router: a reasoning effort the model's template refuses is moved to the nearest it accepts", {
        expectEqual(ReasoningEffort.supported(inError: #"reasoning_effort "medium" is not supported by the chat template, supported levels: low, high, xhigh"#),
                    ["low", "high", "xhigh"])
        expectEqual(ReasoningEffort.nearest("medium", in: ["low", "high", "xhigh"]), "high")
        expectEqual(ReasoningEffort.nearest("minimal", in: ["low", "high", "xhigh"]), "low")
        expectEqual(ReasoningEffort.nearest("max", in: ["low", "high", "xhigh"]), "xhigh")
        expectEqual(ReasoningEffort.nearest("turbo", in: ["low", "high"]), nil)
        // OpenCode set to "Medium" against Pack-of-Pups on llama.cpp: every request came back HTTP 400.
        try await RouterHarness.with(fakeArguments: ["--efforts", "low,high,xhigh"]) { r in
            await r.h.service.restore()
            func ask(_ effort: String, stream: Bool) -> JSONValue {
                ["model": "Tiny-Q4_K_M", "reasoning_effort": .string(effort), "stream": .bool(stream), "messages": [["role": "user", "content": "hi"]]]
            }
            let plain = ask("medium", stream: false)
            let first = try await r.post("/v1/chat/completions", plain)
            expectEqual(first.status, 200)
            let s = try await r.post("/v1/chat/completions", ask("medium", stream: true))
            let text = String(decoding: s.body, as: UTF8.self)
            expect(text.contains("tok0") && !text.contains("error"), text)
            // A level with no near match still fails, with the engine's own reason, not a bare status.
            let bad = String(decoding: try await r.post("/v1/chat/completions", ask("turbo", stream: true)).body, as: UTF8.self)
            expect(bad.contains("is not supported by the chat template"), bad)
        }
    }),
    ("chat: answers are not capped at 2,048 tokens, and a cut-off answer says so (UIC-05)", {
        let sent = LockedBox<JSONValue?>(nil)
        let server = HTTPServer(port: 0) { req in
            sent.update { $0 = try? JSONDecoder().decode(JSONValue.self, from: req.body) }
            let lines = [
                #"data: {"choices":[{"index":0,"delta":{"content":"Once upon"},"finish_reason":null}]}"#,
                #"data: {"choices":[{"index":0,"delta":{"content":" a time"},"finish_reason":"length"}]}"#,
                #"data: {"choices":[],"usage":{"prompt_tokens":5,"completion_tokens":2}}"#,
                "data: [DONE]", ""]
            return HTTPResponse(status: 200, headers: ["Content-Type": "text/event-stream"],
                                body: .data(Data(lines.joined(separator: "\n\n").utf8)))
        }
        let port = Int(try server.start())
        defer { server.stop() }
        var stats: RouterChat.Stats?
        var text = ""
        for try await e in RouterChat.stream(model: "m", messages: [.init(role: "user", content: "story")], port: port) {
            if case .text(let t) = e { text += t }
            if case .done(let s) = e { stats = s }
        }
        let cap = sent.get()?["max_tokens"]?.numberValue ?? .infinity
        expect(cap > 2048, "Chat asks for at most \(cap) tokens")
        expect(text == "Once upon a time", text)
        expect(stats?.stoppedAtLimit == true, "a reply cut at the length limit is not marked: \(String(describing: stats))")
    }),
    ("chat: thinking sent inside <think> tags is told apart from the answer, however it is cut up", {
        func sorted(_ whole: String, by n: Int) -> [String] {
            var t = ThinkTags(), out = ["", ""], rest = Substring(whole)
            while !rest.isEmpty { let p = t.take(String(rest.prefix(n))); out[0] += p.thinking; out[1] += p.text; rest = rest.dropFirst(n) }
            let p = t.finish()
            return [out[0] + p.thinking, out[1] + p.text]
        }
        for n in [1, 2, 3, 5, 8, 100] {
            expectEqual(sorted("\n<think>\nIs a < b? </thin\n</think>\n\nYes, <b>.", by: n), ["Is a < b? </thin\n", "Yes, <b>."])
            expectEqual(sorted("<think>\nstill going </th", by: n), ["still going </th", ""])     // cut off while thinking
            expectEqual(sorted("Use <think> tags.</think>", by: n), ["", "Use <think> tags.</think>"])
            expectEqual(sorted("<thin air", by: n), ["", "<thin air"])
            expectEqual(sorted("  indented\n", by: n), ["", "  indented\n"])
            expectEqual(sorted("<think>\n\n</think>\n\nHi", by: n), ["", "Hi"])
        }
        let server = HTTPServer(port: 0) { _ in
            let lines = ["<thi", "nk>hm", "m</think>", "\n\nHello"].map { "data: {\"choices\":[{\"delta\":{\"content\":\"\($0.replacingOccurrences(of: "\n", with: "\\n"))\"}}]}" }
            return HTTPResponse(status: 200, headers: ["Content-Type": "text/event-stream"], body: .data(Data((lines + ["data: [DONE]", ""]).joined(separator: "\n\n").utf8)))
        }
        let port = Int(try server.start())
        defer { server.stop() }
        var thinking = "", text = "", stats: RouterChat.Stats?
        for try await e in RouterChat.stream(model: "m", messages: [.init(role: "user", content: "hi")], port: port) {
            switch e { case .thinking(let t): thinking += t; case .text(let t): text += t; case .done(let s): stats = s }
        }
        expectEqual([thinking, text], ["hmm", "Hello"])
        expect(stats?.thinkingSeconds != nil, "how long it thought is known")
    }),
    ("compare: requests are sent together, share their opening, and a failed one is counted", {
        expectEqual(LoadTest.steps(to: 1), [1]); expectEqual(LoadTest.steps(to: 8), [1, 2, 4, 8]); expectEqual(LoadTest.steps(to: 12), [1, 2, 4, 8, 12])
        expectEqual(LoadTest.prompts("task", requests: 1), ["task"])
        expect(LoadTest.prompts("task", requests: 1, shared: true)[0].count > 2000, "one measured against several does the same work")
        let ps = LoadTest.prompts("Write it.", requests: 12)
        expectEqual(Set(ps).count, 12)
        expect(ps[0].commonPrefix(with: ps[11]).count > 2000, "they share a long opening")
        let together = LockedBox(0), most = LockedBox(0)
        let server = HTTPServer(port: 0) { req in
            let body = String(decoding: req.body, as: UTF8.self)
            if body.contains("agent 3 of") { return .error(500, "no room") }
            together.update { $0 += 1 }
            let n = together.get(); most.update { $0 = max($0, n) }
            let stream = AsyncStream<String> { c in
                Task {
                    for _ in 0..<5 { try? await Task.sleep(nanoseconds: 60_000_000); c.yield(#"{"choices":[{"delta":{"content":"a "}}]}"#) }
                    together.update { $0 -= 1 }
                    c.yield(#"{"choices":[],"usage":{"prompt_tokens":9,"completion_tokens":10}}"#); c.yield("[DONE]"); c.finish()
                }
            }
            return .init(status: 200, body: .events(stream))
        }
        let port = Int(try server.start())
        defer { server.stop() }
        let meter = LoadMeter(requests: 12)
        let l = await LoadTest.round(model: "m", prompts: ps, port: port, client: "t", meter: meter)
        expectEqual([l.requests, l.finished, l.failed, l.tokens], [12, 11, 1, 110])
        expectEqual(most.get(), 11)   // none waited for another
        expect(l.problem != nil && (l.tokensPerSecond ?? 0) > 0 && (l.longestWait ?? 0) >= 0.05, "\(l)")
        expectEqual(l.together, 11)
        // One at a time: the rest queued, and it says so. Comparisons saved before this was counted are judged by their figures.
        expectEqual(LoadLevel.overlap([(0, 1), (1, 2), (2.01, 3)]), 1); expectEqual(LoadLevel.overlap([(0, 2), (0.1, 2), (2, 4)]), 2); expectEqual(LoadLevel.overlap([]), 0)
        func level(_ n: Int, together: Int? = nil, all: Double = 0, each: Double = 0, wait: Double = 0, seconds: Double = 0) -> Int? {
            var v = LoadLevel(requests: n); v.finished = n; v.together = together; v.tokensPerSecond = all; v.eachTokensPerSecond = each; v.longestWait = wait; v.seconds = seconds
            return v.queuedAt
        }
        expectEqual(level(12, together: 1), 1); expectEqual(level(12, together: 4), 4); expectEqual(level(12, together: 11), nil); expectEqual(level(1, together: 1), nil)
        expectEqual(level(12, all: 239, each: 244, wait: 11.8, seconds: 12.9), 1); expectEqual(level(12, all: 943, each: 93, wait: 0.5, seconds: 3.3), nil)
        let s = meter.now
        expectEqual(s.stages[2], .failed); expectEqual(s.stages.filter { $0 == .done }.count, 11)
        // Each request is kept: what it answered and when, or why it failed.
        expectEqual(s.answers.count, 12); expectEqual(s.answers[7].text, "a a a a a "); expectEqual(s.answers[7].tokens, 10)
        expect((s.answers[7].wait ?? 0) >= 0.05 && (s.answers[7].seconds ?? 0) > (s.answers[7].wait ?? 9), "\(s.answers[7])")
        expect(s.answers[2].error != nil && s.answers[2].seconds != nil && s.answers[2].text.isEmpty, "\(s.answers[2])")
        expect(ps[3].hasPrefix(LoadTest.opening) && ps[3].hasSuffix(LoadTest.ending("Write it.", agent: 4, of: 12)), "what is shown is what was sent")
        expectEqual(s.pieces, 55); expectEqual(s.text, "a a a a a ")
        // Stopped: it ends soon, and nothing counts as failed.
        let stopped = Task { await LoadTest.round(model: "m", prompts: ["x", "y"], port: port, client: "t", meter: LoadMeter(requests: 2)) }
        try await Task.sleep(nanoseconds: 90_000_000); stopped.cancel()
        let s2 = await stopped.value
        expectEqual([s2.finished, s2.failed], [0, 0])
    }),
    ("compare: the verdict says who won, by how much, and what the other does better", {
        func side(_ name: String, _ speed: Double? = nil, gb: Double = 4, levels: [(Int, Double)] = []) -> CompareFigures {
            var f = CompareFigures(name: name); f.tokensPerSecond = speed; f.memoryBytes = UInt64(gb * 1_073_741_824)
            f.levels = levels.map { n, t in var l = LoadLevel(requests: n); l.finished = n; l.tokensPerSecond = t; l.together = n; return l }
            return f
        }
        // One request.
        var v = CompareVerdict.of(side("A", 100), side("B", 130, gb: 6))
        expectEqual(v?.winner, 1); expectEqual(v?.sentence, "B answered 1.3× as fast"); expectEqual(v?.note, "A uses 2.0 GB less memory."); expectEqual(v?.short, "B 1.3×")
        v = CompareVerdict.of(side("A", 100), side("B", 103))
        expectEqual(v?.winner, nil); expectEqual(v?.sentence, "A and B are about equally fast"); expectEqual(v?.note, "")
        var cut = side("A", 200); cut.cutOff = true
        expectEqual(CompareVerdict.of(cut, side("B", 100))?.note, "A’s answer was cut off at its length limit.")
        expect(CompareVerdict.of(side("A", 100), side("B")) == nil, "one side hasn't answered")
        // Several: the owner's own run of llama.blood against llama.cpp.
        let blood = side("llama.blood", gb: 7.8, levels: [(1, 220), (2, 358), (4, 712), (8, 1408), (12, 1772)])
        let cpp = side("llama.cpp", gb: 4.3, levels: [(1, 277), (2, 472), (4, 712), (8, 984), (12, 1065)])
        v = CompareVerdict.of(blood, cpp)
        expectEqual(v?.sentence, "llama.blood got 1.7× as much done with 12 requests at once")
        expectEqual(v?.note, "llama.cpp is faster with 1 or 2, and uses 3.5 GB less memory.")
        // It queued: that comes first.
        var slow = side("Q", levels: [(12, 239)]); slow.levels[0].together = 1
        expectEqual(CompareVerdict.of(slow, side("B", levels: [(12, 943)]))?.note, "Q answered 1 at a time, so the others waited their turn.")
        // One stopped early, and one that never ran.
        var short = cpp; short.levels = Array(cpp.levels.prefix(2))
        expectEqual(CompareVerdict.of(blood, short)?.sentence, "Only llama.blood answered all 12 requests at once")
        expect(CompareVerdict.of(blood, side("B")) == nil, "nothing to compare with")
        // Coding tests.
        func tests(_ n: String, _ p: Int, _ s: Double) -> CompareFigures { var f = side(n); f.passed = p; f.testSeconds = s; return f }
        v = CompareVerdict.of(tests("A", 6, 10), tests("B", 8, 30), tests: 8)
        expectEqual(v?.sentence, "B passed 8 of 8 coding tests; A passed 6"); expectEqual(v?.note, "A finished sooner."); expectEqual(v?.short, "B 8 to 6")
        v = CompareVerdict.of(tests("A", 8, 10), tests("B", 8, 30), tests: 8)
        expectEqual(v?.sentence, "Both passed 8 of 8 coding tests"); expectEqual(v?.note, "A finished them 3.0× as fast.")
    }),
    ("compare: the list can be searched, filtered and sorted", {
        func e(_ name: String, _ kind: CompareKind, _ day: Double, _ by: Double?) -> CompareEntry {
            CompareEntry(id: UUID(), kind: kind, date: Date(timeIntervalSince1970: day * 86400), names: ["llama.cpp", "oMLX"], subject: name, models: [name], engines: kind == .tests ? ["Splash"] : ["llama.cpp", "oMLX"], words: "llama.cpp oMLX " + name, difference: by)
        }
        let all = [e("Qwen3-4B", .one, 1, 1.2), e("Gemma", .several, 2, 3), e("Qwen3-0.6B", .several, 3, nil), e("Qwen3-4B", .tests, 4, 1.2)]
        func days(_ kind: CompareKind? = nil, _ search: String = "", _ sort: CompareEntry.Sort = .newest) -> [Int] {
            CompareEntry.shown(all, kind: kind, search: search, sort: sort).map { Int($0.date.timeIntervalSince1970 / 86400) }
        }
        expectEqual(days(), [4, 3, 2, 1]); expectEqual(days(nil, "", .oldest), [1, 2, 3, 4])
        expectEqual(days(.several), [3, 2]); expectEqual(days(nil, "  QWEN3 omlx "), [4, 3, 1]); expectEqual(days(.several, "4b"), [])
        func only(_ kind: CompareKind?, _ model: String?, _ engine: String?) -> Int { CompareEntry.shown(all, kind: kind, model: model, engine: engine, search: "", sort: .newest).count }
        expectEqual([only(nil, "Qwen3-4B", nil), only(nil, nil, "oMLX"), only(nil, "Qwen3-4B", "oMLX"), only(.several, "Qwen3-4B", nil), only(nil, "Qwen3", nil)], [2, 3, 1, 0, 0])
        expectEqual(days(nil, "", .model), [2, 3, 4, 1])   // by name, newest first when it is the same
        expectEqual(days(nil, "", .difference), [2, 4, 1, 3])   // no result goes last
    }),
    ("connect: a snippet to add to an existing file never says to save it as that file (UIC-02)", {
        for tool in ConnectGuide.Tool.allCases {
            let s = ConnectGuide.snippet(for: tool, model: "Qwen3.6", port: 47821, contextTokens: 32768)
            guard let file = s.file else { expectEqual(s.stepTitle, "Paste this"); continue }
            if tool == .codex {
                // A profile in a file of its own: saving it is right.
                expectEqual(s.stepTitle, "Save this as \(file)")
            } else {
                // Zed's settings.json, Continue's config.yaml, Raycast's providers.yaml, OpenCode's
                // opencode.json: the person's own settings, which saving over would lose.
                expectEqual(s.stepTitle, "Add this to \(file)")
                expect(!s.instructions.lowercased().hasPrefix("save"), "\(tool.title): \(s.instructions)")
            }
        }
        // Copy as curl: one line, the router's address, the model, and quotes in a name kept safe for the shell.
        let curl = ConnectGuide.curl(model: "Qwen3.6", port: 47821)
        expect(curl.hasPrefix("curl -s http://127.0.0.1:47821/v1/chat/completions ") && curl.contains("\"model\":\"Qwen3.6\"") && !curl.contains("\n"), curl)
        let quoted = ConnectGuide.curl(model: "it's", port: 1)
        expect(quoted.contains("it'\\''s"), quoted)
        // Zed's is a fragment: it says where in the file it goes.
        let zed = ConnectGuide.snippet(for: .zed, model: "Qwen3.6", port: 47821, contextTokens: 32768)
        expect(zed.instructions.contains("inside the outer { }"), zed.instructions)
    }),
    ("connect: the list of tools, what each last used and how much", {
        let now = Calendar.current.startOfDay(for: Date()).addingTimeInterval(12 * 3600)
        func req(_ tool: String, _ hoursAgo: Double, _ model: String = "M", tokens: Int = 10, status: Int = 200) -> RequestRecord {
            RequestRecord(time: now.addingTimeInterval(-hoursAgo * 3600), model: model, engine: "e", tool: tool, api: "openai", promptTokens: 1, completionTokens: tokens, seconds: 1, timeToFirstToken: nil, status: status)
        }
        let list = ToolUse.list(installed: [.claudeCode, .codex, .xcode], chosen: .zed, requests: [
            req("Claude Code", 0.5, "New"), req("Claude Code", 2, "Old", tokens: 5), req("Claude Code", 50), req("Claude Code", 24 * 9),
            req("Codex", 0.2, status: 503), req("Codex", 30, "Good"), req("Python", 40), req("Ghost State Chat", 1), req("Ghost State Images", 1), req("Other", 3), req("MyApp", 3)
        ].reversed(), now: now)
        expectEqual(list.map(\.title), ["Claude Code", "Codex CLI", "Xcode", "Zed", "Python", ToolUse.unnamedTitle, "MyApp", ToolUse.ownTitle])
        let claude = list[0], codex = list[1]
        expectEqual(claude.status(now: now), .connected); expectEqual(claude.answered?.model, "New")
        expectEqual(claude.days, [0, 0, 0, 0, 1, 0, 2]); expectEqual(claude.tokensToday, 15); expectEqual(claude.requestsToday, 2)
        expectEqual(codex.status(now: now), .failed); expectEqual(codex.answered?.model, "Good")   // the failure shows, and the last model that did answer
        expectEqual(list[2].status(now: now), .never); expectEqual(list[7].requestsToday, 2)
        expectEqual(list[4].status(now: now), .used(now.addingTimeInterval(-40 * 3600)))
    }),
    ("connect: Check it works counts only requests since setup, and says why one failed (UIC-03)", {
        // A refused request is recorded with the tool, the reason, and the model asked for.
        try await RouterHarness.with(fakeArguments: ["--fail-at-start"]) { r in
            await r.h.service.restore()
            let claude = ["Content-Type": "application/json", "User-Agent": "claude-cli/2.1.0 (external, cli)"]
            let failed = try await r.post("/v1/chat/completions", ["model": "Tiny-Q4_K_M", "messages": [["role": "user", "content": "hi"]]], headers: claude)
            expectEqual(failed.status, 503)
            let unknown = try await r.post("/v1/chat/completions", ["model": "no-such-model", "messages": [["role": "user", "content": "hi"]]], headers: claude)
            expect(unknown.status >= 400, "unknown model: \(unknown.status)")
            try await Task.sleep(nanoseconds: 300_000_000)
            let reqs = try await r.h.client.requests(hours: 1)
            let start = reqs.first { $0.model == "Tiny-Q4_K_M" }
            expectEqual(start?.tool, "Claude Code")
            expectEqual(start?.status, 503)
            expect(start?.error?.contains("exited during startup") == true, start?.error ?? "no reason recorded")
            let missing = reqs.first { $0.model == "no-such-model" }
            expectEqual(missing?.status, 404)
            expect(missing?.error?.contains("no-such-model") == true, missing?.error ?? "no reason recorded")
            expect(reqs.allSatisfy { $0.tool == "Claude Code" }, "recorded under the tool")
        }
        // The check itself.
        let tool = ConnectGuide.Tool.claudeCode
        let now = Date(), setup = now.addingTimeInterval(-120)
        func rec(_ minutesAgo: Double, _ name: String = "Claude Code", status: Int = 200, error: String? = nil) -> RequestRecord {
            RequestRecord(time: now.addingTimeInterval(-minutesAgo * 60), model: "Qwen3.6", engine: "splash", tool: name, api: "anthropic",
                          promptTokens: 10, completionTokens: 5, seconds: 1, timeToFirstToken: 0.2, status: status, error: error)
        }
        // Used yesterday evening, nothing since setup began: waiting, not "connected".
        expectEqual(tool.check(requests: [rec(600)], since: setup), .waiting)
        // Since setup, and answered: connected, by that model.
        expectEqual(tool.check(requests: [rec(1), rec(600)], since: setup), .connected(rec(1)))
        // Since setup, and refused: failed, with why.
        let refused = rec(1, status: 503, error: "Splash exited during startup")
        expectEqual(tool.check(requests: [refused], since: setup), .failed(refused))
        // The newest decides: a failure, then a success, is connected.
        expectEqual(tool.check(requests: [rec(0.5), refused], since: setup), .connected(rec(0.5)))
        // Nothing from this tool, but from an app that does not name itself: pointed out.
        expectEqual(tool.check(requests: [rec(1, "Python")], since: setup), .unrecognised("Python"))
        expectEqual(tool.check(requests: [rec(1, "OpenCode")], since: setup), .waiting)   // another known tool: not this one
    }),
    ("connect: every tool's requests are recognised under the name its Connect tile looks for (UIC-01)", {
        // Each tool's own User-Agent, as it sends it.
        let agents: [ConnectGuide.Tool: String] = [
            .claudeCode: "claude-cli/2.1.0 (external, cli)", .openCode: "opencode/0.9.4", .aider: "litellm/1.74.0",
            .goose: "goose/1.8.0", .codex: "codex_cli_rs/0.46.0 (Mac OS 26.1.0; arm64) iTerm.app/3.6.1",
            .xcode: "Xcode/26.1 (17B55)", .zed: "Zed/0.205.3 (macos; aarch64)", .vscode: "vscode/1.105.0 GitHubCopilotChat/0.32.0",
            .continueDev: "continue/1.2.3", .cline: "Cline/3.32.0", .roo: "roo-code/3.28.0", .openWebUI: "open-webui/0.6.30",
            .jan: "Jan/0.7.0", .raycast: "Raycast/1.103.0", .python: "OpenAI/Python 2.3.0", .llm: "llm/0.27.1", .curl: "curl/8.7.1",
        ]
        for tool in ConnectGuide.Tool.allCases {
            guard let ua = agents[tool] else { expect(false, "no User-Agent for \(tool.title)"); continue }
            let recorded = RequestRecord.tool(userAgent: ua, client: nil)
            expect(tool.requestNames.contains(recorded), "\(tool.title): recorded as \"\(recorded)\", its tile looks for \(tool.requestNames.sorted())")
        }
    }),
    ("router: audio API reads aloud and transcribes on MLX Audio, alongside the language model", {
        let h = try await ServiceHarness.make(adapters: [FakeAdapter(id: "fa", displayName: "Fake A", defaultPort: freePort()),
                                                         FakeAudioAdapter(defaultPort: freePort())])
        for (folder, config) in [("Kokoro-82M-bf16", #"{"model_type":"kokoro"}"#), ("whisper-small-mlx", #"{"model_type":"whisper"}"#)] {
            writeFile(h.modelsDir + "/\(folder)/model.safetensors", bytes: 10)
            try Data(config.utf8).write(to: URL(fileURLWithPath: h.modelsDir + "/\(folder)/config.json"))
        }
        _ = await h.service.modelList(refresh: true)
        let router = ModelRouter(service: h.service)
        let server = HTTPServer(port: 0, bodyLimit: 64 << 20) { await router.handle($0) }
        let port = Int(try server.start())
        defer { server.stop(); h.server.stop() }
        let base = "http://127.0.0.1:\(port)/v1"
        // The language model is running; audio must not stop it.
        _ = try await HTTPClient.request(URL(string: base + "/chat/completions")!, method: "POST",
                                         json: ["model": "Tiny-Q4_K_M", "messages": [["role": "user", "content": "hi"]]])
        // Read aloud, with OpenAI's names: the voice model, its own default voice.
        let speech = try await HTTPClient.request(URL(string: base + "/audio/speech")!, method: "POST",
                                                  json: ["model": "tts-1", "input": "Hello there", "voice": "alloy"], timeout: 30)
        expectEqual(speech.status, 200)
        let said = String(decoding: speech.body, as: UTF8.self)
        expect(said.hasPrefix("RIFF|") && said.contains("Kokoro-82M-bf16|Hello there|voice=-"), "spoken by Kokoro: \(said)")
        // Transcribe: a form with a file; the model is swapped for whisper's folder, and JSON asked for.
        let file = Data([82, 73, 70, 70, 0, 1, 2, 3])
        var form = Data("--b0und\r\nContent-Disposition: form-data; name=\"model\"\r\n\r\nwhisper-1\r\n".utf8)
        form += Data("--b0und\r\nContent-Disposition: form-data; name=\"file\"; filename=\"a.wav\"\r\nContent-Type: audio/wav\r\n\r\n".utf8) + file
        form += Data("\r\n--b0und--\r\n".utf8)
        let heard = try await HTTPClient.post(URL(string: base + "/audio/transcriptions")!, body: form,
                                              contentType: "multipart/form-data; boundary=b0und", timeout: 30)
        expectEqual(heard.status, 200)
        let j = try GhostJSON.decoder().decode(JSONValue.self, from: heard.body)
        expectEqual(j["text"]?.stringValue, "heard")
        let sent = j["form"]?.stringValue ?? ""
        expect(sent.contains("whisper-small-mlx") && !sent.contains("whisper-1"), "model swapped for the folder")
        expect(sent.contains("name=\"response_format\"\r\n\r\njson"), "JSON asked for, as OpenAI answers")
        // One audio server for both models; the language model still running beside it.
        let runs = await h.service.engines.currentRuns()
        expectEqual(Set(runs.map(\.engineID)), ["fa", "mlx-audio"])
        expectEqual(runs.filter { $0.engineID == "mlx-audio" }.count, 1)
        let rec = try await h.client.requests()
        expect(rec.contains { $0.api == "audio" && $0.model == "Kokoro-82M-bf16" }, "read-aloud recorded")
        for e in runs { _ = try? await h.service.engines.stop(engineID: e.engineID) }
    }),
    ("multipart: fields read, changed and written back; the file passes through untouched", {
        let file = Data([0, 1, 2, 255, 13, 10, 45, 45]) + Data("not a boundary".utf8)
        var body = Data("--XyZ\r\nContent-Disposition: form-data; name=\"model\"\r\n\r\nwhisper-1\r\n".utf8)
        body += Data("--XyZ\r\nContent-Disposition: form-data; name=\"file\"; filename=\"a.wav\"\r\nContent-Type: audio/wav\r\n\r\n".utf8) + file
        body += Data("\r\n--XyZ--\r\n".utf8)
        expectEqual(Multipart.boundary("multipart/form-data; boundary=XyZ"), "XyZ")
        var parts = Multipart.parse(body, boundary: "XyZ")
        expectEqual(parts.map(\.name), ["model", "file"])
        expectEqual(parts[1].data, file)
        Multipart.set(&parts, "model", "/models/whisper")
        Multipart.set(&parts, "response_format", "json")
        let again = Multipart.parse(Multipart.encode(parts, boundary: "XyZ"), boundary: "XyZ")
        expectEqual(again.map(\.name), ["model", "file", "response_format"])
        expectEqual(String(decoding: again[0].data, as: UTF8.self), "/models/whisper")
        expectEqual(again[1].data, file)
        expect(again[1].headers.contains("filename=\"a.wav\""), "file headers kept")
    }),
    ("audio models: told apart by architecture or folder, run by MLX Audio, downloaded with their voices", {
        let root = tempDir()
        for (folder, config) in [("Kokoro-82M-bf16", #"{"model_type":"kokoro"}"#), ("whisper-large-v3-turbo", #"{"architectures":["WhisperForConditionalGeneration"],"model_type":"whisper"}"#),
                                 ("parakeet-tdt-0.6b-v3", #"{"encoder":{}}"#), ("Qwen3-TTS-0.6B", #"{"model_type":"qwen3_tts"}"#), ("Qwen3-0.6B", #"{"architectures":["Qwen3ForCausalLM"],"model_type":"qwen3"}"#)] {
            try FileManager.default.createDirectory(atPath: root + "/" + folder, withIntermediateDirectories: true)
            try Data(config.utf8).write(to: URL(fileURLWithPath: root + "/\(folder)/config.json"))
        }
        func kind(_ f: String) -> ModelKind { ModelInspector.inspect(path: root + "/" + f, name: f, format: .safetensors).kind }
        expectEqual(kind("Kokoro-82M-bf16"), .voice)
        expectEqual(kind("Qwen3-TTS-0.6B"), .voice)
        expectEqual(kind("whisper-large-v3-turbo"), .speech)
        expectEqual(kind("parakeet-tdt-0.6b-v3"), .speech)
        expectEqual(kind("Qwen3-0.6B"), .text)
        expectEqual(Registry.engines(for: .safetensors, kind: .voice), ["mlx-audio"])
        let files = ["config.json", "kokoro-v1_0.safetensors", "README.md", "samples/af_heart_0.wav", "voices/af_heart.pt", "voices/af_heart.safetensors", ".gitattributes"]
            .map { HubFile(path: $0, size: 10) }
        let v = Hub.variants(from: files, repo: "mlx-community/Kokoro-82M-bf16")
        expectEqual(v.first?.files.map(\.path), ["README.md", "config.json", "kokoro-v1_0.safetensors", "voices/af_heart.safetensors"])
        // MLX Audio is handed each model through a link named with its kind ("base" in whisper-base fooled it).
        let links = tempDir()
        var whisper = fakeModel("whisper-base-asr-fp16", format: .safetensors); whisper.kind = .speech; whisper.path = root + "/whisper-large-v3-turbo"
        let link = MLXAudioAdapter.served(whisper, linksIn: links)
        expectEqual((link as NSString).lastPathComponent, "stt-whisper-large-v3-turbo")
        expectEqual(try FileManager.default.destinationOfSymbolicLink(atPath: link), whisper.path)
        var kokoro = whisper; kokoro.kind = .voice; kokoro.path = root + "/Kokoro-82M-bf16"
        expectEqual((MLXAudioAdapter.served(kokoro, linksIn: links) as NSString).lastPathComponent, "tts-Kokoro-82M-bf16")
        // Older MLX speech models (weights.npz, no tokenizer) don't load in today's mlx-audio: not offered.
        expectEqual(Hub.variants(from: [HubFile(path: "config.json", size: 1), HubFile(path: "weights.npz", size: 480_000_000)],
                                 repo: "mlx-community/whisper-small-mlx").count, 0)
        expectEqual(Hub.localPath("voices/af_heart.safetensors"), "voices/af_heart.safetensors")   // kept in its folder
        expectEqual(Hub.localPath("Q4_K_M/model-00001-of-00002.gguf"), "model-00001-of-00002.gguf") // GGUF goes flat
        expectEqual(Hub.localPath("../../etc/x"), "etc/x")                                          // never outside
        var tts = HubModel(id: "mlx-community/Kokoro-82M-bf16", pipelineTag: "text-to-speech"); tts.libraryName = "mlx"
        expect(tts.runnable == .mlx, "voice models download as MLX")
    }),
    ("router: a tool that hangs up mid-answer is recorded as cancelled, not as a success", {
        try await RouterHarness.with(fakeArguments: ["--gen-seconds", "6"]) { r in
            let url = URL(string: "http://127.0.0.1:\(r.port)/v1/chat/completions")!
            let body: JSONValue = ["model": "Tiny-Q4_K_M", "stream": true, "messages": [["role": "user", "content": "long"]]]
            for try await line in HTTPClient.streamLines(url, json: body, timeout: 30, headers: ["User-Agent": "opencode/1.0"]) {
                if line.contains("tok0") { break }   // leaving the loop closes the connection
            }
            var rows: [RequestRecord] = []
            for _ in 0..<60 where rows.isEmpty {
                try await Task.sleep(nanoseconds: 100_000_000)
                rows = await r.h.service.requests(hours: 1)
            }
            expectEqual(rows.first?.status, RequestRecord.clientClosed)
            expectEqual(rows.first?.tool, "OpenCode")
            expect(rows.first?.failed == false, "a cancel is not a failure")
        }
    }),
    ("router: a request for another model waits for the running model's answer, and shows as waiting", {
        try await RouterHarness.with(fakeArguments: ["--gen-seconds", "2"]) { r in
            let first = Task { try await r.stream("/v1/chat/completions", ["model": "Tiny-Q4_K_M", "stream": true,
                                                                            "messages": [["role": "user", "content": "long"]]]) }
            // Wait until Tiny is answering.
            for _ in 0..<100 where await r.h.service.engines.inFlight("fa") == 0 { try await Task.sleep(nanoseconds: 50_000_000) }
            expectEqual(await r.h.service.engines.inFlight("fa"), 1)
            let second = Task { try await r.post("/v1/chat/completions", ["model": "Other-Q8_0", "messages": [["role": "user", "content": "hi"]]],
                                                 headers: ["Content-Type": "application/json", "User-Agent": "opencode/1.0"]) }
            try await Task.sleep(nanoseconds: 500_000_000)
            let waiting = try await r.h.client.state().waiting ?? []
            expectEqual(waiting.map(\.model), ["Other-Q8_0"])
            expectEqual(waiting.first?.busyModel, "Tiny-Q4_K_M")
            let lines = try await first.value
            expect(lines.contains { $0.contains("[DONE]") }, "the first answer was not cut off")
            let other = try await second.value
            expectEqual(other.json?["model"], "fake/Other-Q8_0")
            expectEqual(try await r.h.client.state().waiting, nil)
        }
    }),
    ("anthropic → openai: system, text, images, tool calls and results", {
        let a: JSONValue = [
            "model": "claude-sonnet-x", "max_tokens": 100, "system": [["type": "text", "text": "Be brief."]],
            "stop_sequences": ["END"], "stream": true,
            "tools": [["name": "read_file", "description": "Read", "input_schema": ["type": "object"]]],
            "tool_choice": ["type": "any"],
            "messages": [
                ["role": "user", "content": [["type": "text", "text": "Look"], ["type": "image", "source": ["type": "base64", "media_type": "image/png", "data": "AAA"]]]],
                ["role": "assistant", "content": [["type": "text", "text": "Reading."], ["type": "tool_use", "id": "t1", "name": "read_file", "input": ["filePath": "/a"]]]],
                ["role": "user", "content": [["type": "tool_result", "tool_use_id": "t1", "content": [["type": "text", "text": "hello"]]], ["type": "text", "text": "Now?"]]],
            ]]
        let o = AnthropicBridge.openAIRequest(from: a)
        guard case .array(let msgs)? = o["messages"] else { expect(false, "no messages"); return }
        expectEqual(msgs.map { $0["role"]?.stringValue ?? "" }, ["system", "user", "assistant", "tool", "user"])
        expectEqual(msgs[0]["content"], "Be brief.")
        expectEqual(msgs[1]["content"]?[ "x" ], nil)
        if case .array(let parts)? = msgs[1]["content"] { expectEqual(parts.last?["image_url"]?["url"], "data:image/png;base64,AAA") }
        else { expect(false, "image message should have parts") }
        expectEqual(msgs[2]["content"], "Reading.")
        let args = msgs[2]["tool_calls"]?.arrayFirst?["function"]?["arguments"]?.stringValue ?? ""
        expect(args.contains("filePath"), "camelCase kept: \(args)")       // never snake_cased
        expectEqual(msgs[3]["tool_call_id"], "t1")
        expectEqual(msgs[3]["content"], "hello")
        expectEqual(msgs[4]["content"], "Now?")
        expectEqual(o["stop"], ["END"])
        expectEqual(o["tool_choice"], "required")
        expectEqual(o["tools"]?.arrayFirst?["function"]?["name"], "read_file")
        expectEqual(o["stream_options"]?["include_usage"], true)
    }),
    ("openai → anthropic: text, tool use and stop reasons, streamed and not", {
        let o: JSONValue = ["choices": [["message": ["content": "Hi", "tool_calls": [["id": "c1", "type": "function",
            "function": ["name": "ls", "arguments": #"{"dirPath":"/"}"#]]]], "finish_reason": "tool_calls"]],
            "usage": ["prompt_tokens": 5, "completion_tokens": 3]]
        let a = AnthropicBridge.anthropicResponse(from: o, model: "m")
        expectEqual(a["stop_reason"], "tool_use")
        expectEqual(a["content"]?.arrayFirst?["text"], "Hi")
        if case .array(let blocks)? = a["content"] { expectEqual(blocks.last?["input"]?["dirPath"], "/") }
        expectEqual(a["usage"]?["output_tokens"], 3)

        var t = AnthropicBridge.StreamTranslator(model: "m")
        var out = t.translate(["choices": [["delta": ["content": "Hel"]]]])
        out += t.translate(["choices": [["delta": ["content": "lo"]]]])
        let firstCall: JSONValue = ["index": 0, "id": "c1", "function": ["name": "ls", "arguments": "{\"a\""]]
        out += t.translate(["choices": [["delta": ["tool_calls": [firstCall]]]]])
        let moreArgs: JSONValue = ["index": 0, "function": ["arguments": ":1}"]]
        out += t.translate(["choices": [["delta": ["tool_calls": [moreArgs]], "finish_reason": "tool_calls"]]])
        out += t.translate(["choices": [], "usage": ["prompt_tokens": 9, "completion_tokens": 4]])
        out += t.finish()
        let events = out.split(separator: "\n").filter { $0.hasPrefix("event: ") }.map { String($0.dropFirst(7)) }
        expectEqual(events, ["message_start", "content_block_start", "content_block_delta", "content_block_delta", "content_block_stop",
                             "content_block_start", "content_block_delta", "content_block_delta", "content_block_stop",
                             "message_delta", "message_stop"])
        expect(out.contains(#""stop_reason":"tool_use""#), "stop reason")
        expect(out.contains(#""output_tokens":4"#), "usage")
        expect(out.contains(#""partial_json":":1}""#), "tool args streamed")
    }),
    ("router: answers from a model whose licence asks for a credit carry it, plain and streamed", {
        try await RouterHarness.with { r in
            writeFile(r.h.modelsDir + "/Loyal-Puli-1.5-30B-Q4_K_M.gguf", bytes: 3000)
            _ = try await r.h.client.models(refresh: true)
            func credit(_ model: String, stream: Bool) async throws -> String? {
                var req = URLRequest(url: URL(string: "http://127.0.0.1:\(r.port)/v1/chat/completions")!)
                req.httpMethod = "POST"; req.setValue("application/json", forHTTPHeaderField: "Content-Type")
                let body: JSONValue = ["model": .string(model), "stream": .bool(stream), "messages": [["role": "user", "content": "hi"]]]
                req.httpBody = try JSONEncoder().encode(body)
                let resp = try await URLSession.shared.data(for: req).1 as? HTTPURLResponse
                expectEqual(resp?.statusCode, 200)
                return resp?.value(forHTTPHeaderField: ModelCredit.header)
            }
            for stream in [false, true] { expectEqual(try await credit("Loyal-Puli-1.5-30B-Q4_K_M", stream: stream), "Powered by Loyal Puli 1.5 by Loyal") }
            expectEqual(try await credit("Tiny-Q4_K_M", stream: false), nil)
        }
    }),
    ("router: starts the named model on demand and passes requests through", {
        try await RouterHarness.with { r in
            let models = try await HTTPClient.request(URL(string: "http://127.0.0.1:\(r.port)/v1/models")!)
            expect(String(decoding: models.body, as: UTF8.self).contains("Tiny-Q4_K_M"), "listed")
            // Nothing running: the router starts Tiny, then answers.
            let resp = try await r.post("/v1/chat/completions", ["model": "tiny-q4_k_m", "messages": [["role": "user", "content": "hi"]]],
                                        headers: ["Content-Type": "application/json"])
            expectEqual(resp.status, 200)
            expectEqual(resp.json?["model"], "fake/Tiny-Q4_K_M")              // the engine got its own served name
            let jobs = try await r.h.client.state().jobs
            expect(jobs.contains { $0.label.contains("for an API request") && $0.status == .done }, "start shown in Activity")
            // Another model: switches.
            let other = try await r.post("/v1/chat/completions", ["model": "Other-Q8_0", "messages": [["role": "user", "content": "hi"]]],
                                         headers: ["Content-Type": "application/json"])
            expectEqual(other.json?["model"], "fake/Other-Q8_0")
            let runs = await r.h.service.engines.currentRuns()
            expectEqual(runs.map(\.modelName), ["Other-Q8_0"])
            // Unknown names (a tool's own default) go to the running model.
            let unknown = try await r.post("/v1/chat/completions", ["model": "gpt-4o", "messages": [["role": "user", "content": "hi"]]],
                                           headers: ["Content-Type": "application/json"])
            expectEqual(unknown.json?["model"], "fake/Other-Q8_0")
            // Streaming passes through.
            let lines = try await r.stream("/v1/chat/completions", ["model": "Other-Q8_0", "stream": true, "messages": [["role": "user", "content": "hi"]]])
            expect(lines.contains { $0.contains("tok0") }, "streamed tokens")
            expect(lines.contains { $0.contains("[DONE]") }, "stream end")
        }
    }),
    ("responses → chat: instructions, history, function and free-form tools", {
        let r: JSONValue = [
            "model": "m", "instructions": "You are Codex.", "stream": true, "max_output_tokens": 500,
            "input": [
                ["type": "message", "role": "developer", "content": [["type": "input_text", "text": "Follow AGENTS.md."]]],
                ["type": "message", "role": "user", "content": [["type": "input_text", "text": "fix the bug"]]],
                ["type": "reasoning", "id": "rs_1", "summary": []],
                ["type": "function_call", "call_id": "c1", "name": "shell", "arguments": #"{"command":["ls"]}"#],
                ["type": "function_call_output", "call_id": "c1", "output": "a.txt"],
                ["type": "custom_tool_call", "call_id": "c2", "name": "apply_patch", "input": "*** Begin Patch"],
                ["type": "custom_tool_call_output", "call_id": "c2", "output": "Done"],
            ],
            "tools": [["type": "function", "name": "shell", "description": "Run", "parameters": ["type": "object"]],
                      ["type": "custom", "name": "apply_patch", "description": "Patch files", "format": ["type": "grammar", "definition": "start: patch"]],
                      ["type": "web_search"]],
            "tool_choice": "auto"]
        let t = ResponsesBridge.chatRequest(from: r)
        guard case .array(let m)? = t.chat["messages"] else { expect(false, "no messages"); return }
        expectEqual(m.map { $0["role"]?.stringValue ?? "" }, ["system", "user", "assistant", "tool", "assistant", "tool"])
        expectEqual(m[0]["content"], "You are Codex.\n\nFollow AGENTS.md.")   // one system message, first
        expectEqual(m[2]["tool_calls"]?.arrayFirst?["function"]?["name"], "shell")
        expectEqual(m[3]["tool_call_id"], "c1")
        expectEqual(m[4]["tool_calls"]?.arrayFirst?["function"]?["arguments"], #"{"input":"*** Begin Patch"}"#)
        expectEqual(t.customTools, ["apply_patch"])
        if case .array(let tools)? = t.chat["tools"] { expectEqual(tools.count, 2) } else { expect(false, "tools") }   // web search dropped
        expectEqual(t.chat["max_tokens"], 500)
        expectEqual(t.chat["stream_options"]?["include_usage"], true)
    }),
    ("responses ← chat stream: reasoning, text, a free-form tool call, in order", {
        var tr = ResponsesBridge.StreamTranslator(model: "m", customTools: ["apply_patch"])
        func chunk(_ delta: JSONValue, finish: String? = nil) -> JSONValue {
            ["choices": [["index": 0, "delta": delta, "finish_reason": finish.map { .string($0) } ?? .null]]]
        }
        var out = tr.translate(chunk(["reasoning_content": "Let me look."]))
        out += tr.translate(chunk(["content": "I'll patch it."]))
        out += tr.translate(chunk(["tool_calls": [["index": 0, "id": "call_9", "function": ["name": "apply_patch", "arguments": #"{"input":"*** Begin"#]]]]))
        out += tr.translate(chunk(["tool_calls": [["index": 0, "function": ["arguments": #" Patch"}"#]]]], finish: "tool_calls"))
        out += tr.translate(["choices": [], "usage": ["prompt_tokens": 40, "completion_tokens": 12]])
        out += tr.finish()
        let events = out.split(separator: "\n").filter { $0.hasPrefix("event: ") }.map { String($0.dropFirst(7)) }
        expectEqual(events.first, "response.created")
        expectEqual(events.last, "response.completed")
        expect(events.contains("response.reasoning_text.delta") && events.contains("response.output_text.delta"), "\(events)")
        expectEqual(events.filter { $0 == "response.output_item.done" }.count, 3)
        let datas = out.split(separator: "\n").filter { $0.hasPrefix("data: ") }
        let seqs = datas.compactMap { try? JSONDecoder().decode(JSONValue.self, from: Data($0.dropFirst(6).utf8))["sequence_number"]?.numberValue }
        expectEqual(seqs, (0..<seqs.count).map(Double.init))
        guard let last = datas.last, let done = try? JSONDecoder().decode(JSONValue.self, from: Data(last.dropFirst(6).utf8)),
              case .array(let items)? = done["response"]?["output"] else { expect(false, "no completed response"); return }
        expectEqual(items.map { $0["type"]?.stringValue ?? "" }, ["reasoning", "message", "custom_tool_call"])
        expectEqual(items[1]["content"]?.arrayFirst?["text"], "I'll patch it.")
        expectEqual(items[2]["input"], "*** Begin Patch")
        expectEqual(items[2]["call_id"], "call_9")
        expectEqual(done["response"]?["usage"]?["output_tokens"], 12)
    }),
    ("router: Responses API (Codex), plain and streamed, with tools", {
        try await RouterHarness.with { r in
            let tools = try await r.post("/v1/responses", ["model": "Tiny-Q4_K_M", "input": "read it",
                "tools": [["type": "function", "name": "read_file", "parameters": ["type": "object"]]]],
                headers: ["Content-Type": "application/json", "User-Agent": "codex_cli_rs/0.80.0"])
            expectEqual(tools.status, 200)
            expectEqual(tools.json?["object"], "response")
            expectEqual(tools.json?["output"]?.arrayFirst?["type"], "function_call")
            expectEqual(tools.json?["output"]?.arrayFirst?["name"], "read_file")
            expectEqual(tools.json?["output"]?.arrayFirst?["arguments"], #"{"filePath":"/tmp/a.txt"}"#)
            let lines = try await r.stream("/v1/responses", ["model": "Tiny-Q4_K_M", "stream": true, "input": "hi"])
            let events = lines.filter { $0.hasPrefix("event: ") }.map { String($0.dropFirst(7)) }
            expectEqual(events.first, "response.created")
            expectEqual(events.last, "response.completed")
            expect(events.contains("response.output_text.delta"), "\(events)")
            try await Task.sleep(nanoseconds: 300_000_000)
            let reqs = try await r.h.client.requests(hours: 1)
            expect(reqs.contains { $0.tool == "Codex" && $0.api == "responses" }, "recorded as Codex: \(reqs.map(\.tool))")
        }
    }),
    ("router: Anthropic Messages API, plain and streamed, with tools", {
        try await RouterHarness.with { r in
            let plain = try await r.post("/v1/messages", ["model": "Tiny-Q4_K_M", "max_tokens": 50, "messages": [["role": "user", "content": "hi"]]],
                                         headers: ["Content-Type": "application/json", "x-api-key": "anything", "anthropic-version": "2023-06-01"])
            expectEqual(plain.status, 200)
            expectEqual(plain.json?["type"], "message")
            expectEqual(plain.json?["content"]?.arrayFirst?["text"], "def f(): pass")
            expectEqual(plain.json?["model"], "Tiny-Q4_K_M")
            let tools = try await r.post("/v1/messages", ["model": "Tiny-Q4_K_M", "max_tokens": 50,
                "tools": [["name": "read_file", "input_schema": ["type": "object"]]], "messages": [["role": "user", "content": "read it"]]],
                headers: ["Content-Type": "application/json"])
            expectEqual(tools.json?["stop_reason"], "tool_use")
            if case .array(let blocks)? = tools.json?["content"] {
                expectEqual(blocks.last?["name"], "read_file")
                expectEqual(blocks.last?["input"]?["filePath"], "/tmp/a.txt")
            } else { expect(false, "no content") }
            let lines = try await r.stream("/v1/messages", ["model": "Tiny-Q4_K_M", "max_tokens": 50, "stream": true, "messages": [["role": "user", "content": "hi"]]])
            let events = lines.filter { $0.hasPrefix("event: ") }.map { String($0.dropFirst(7)) }
            expectEqual(events.first, "message_start")
            expectEqual(events.last, "message_stop")
            expect(events.contains("content_block_delta"), "\(events)")
            let count = try await r.post("/v1/messages/count_tokens", ["model": "x", "messages": [["role": "user", "content": .string(String(repeating: "a", count: 400))]]],
                                         headers: ["Content-Type": "application/json"])
            expect((count.json?["input_tokens"]?.numberValue ?? 0) >= 100, "token estimate")
        }
    }),
    ("router: requests are recorded with tool, tokens and speed; Activity is stored", {
        try await RouterHarness.with { r in
            await r.h.service.restore()   // wires finished jobs into the history database
            _ = try await r.post("/v1/chat/completions", ["model": "Tiny-Q4_K_M", "messages": [["role": "user", "content": "hi"]]],
                                 headers: ["Content-Type": "application/json", "User-Agent": "OpenAI/Python 1.40"])
            _ = try await r.stream("/v1/chat/completions", ["model": "Tiny-Q4_K_M", "stream": true, "messages": [["role": "user", "content": "hi"]]])
            _ = try await r.post("/v1/messages", ["model": "Tiny-Q4_K_M", "max_tokens": 50, "messages": [["role": "user", "content": "hi"]]],
                                 headers: ["Content-Type": "application/json", "User-Agent": "claude-cli/2.1.0 (external, cli)"])
            try await Task.sleep(nanoseconds: 300_000_000)
            let reqs = try await r.h.client.requests(hours: 1)
            expectEqual(reqs.count, 3)
            expectEqual(Set(reqs.map(\.tool)), ["Python", "Claude Code", "Other"])   // URLSession sends its own agent
            expect(reqs.allSatisfy { $0.model == "Tiny-Q4_K_M" && $0.status == 200 }, "\(reqs)")
            expect(reqs.allSatisfy { ($0.completionTokens ?? 0) > 0 }, "tokens counted: \(reqs.map(\.completionTokens))")
            // Only what is new: nothing after the newest, then just the one sent since.
            let newest = reqs.map(\.time).max()!
            expectEqual(try await r.h.client.requests(after: newest).count, 0)
            _ = try await r.post("/v1/chat/completions", ["model": "Tiny-Q4_K_M", "messages": [["role": "user", "content": "again"]]],
                                 headers: ["Content-Type": "application/json", "User-Agent": "curl/8.7"])
            try await Task.sleep(nanoseconds: 300_000_000)
            expectEqual(try await r.h.client.requests(after: newest).map(\.tool), ["curl"])
            let streamed = reqs.first { $0.tool == "Other" }
            expect(streamed?.timeToFirstToken != nil, "first token time for streams")
            let usage = try await r.h.client.usage(hours: 1, buckets: 12)
            expectEqual(usage.requests, 4)
            expectEqual(usage.buckets.count, 12)
            expectEqual(usage.totalTokens, try await r.h.client.requests(hours: 1).compactMap(\.completionTokens).reduce(0, +))
            let onlyCC = try await r.h.client.usage(hours: 1, buckets: 12, tools: ["Claude Code"])
            expectEqual(onlyCC.requests, 1)
            expectEqual(onlyCC.tools.count, 4)   // the chips still list every tool
            let activity = try await r.h.client.activity(days: 1)
            expect(activity.contains { $0.label.contains("for an API request") }, "start in Activity")
            let stored = try await r.h.service.history?.jobs(since: Date().addingTimeInterval(-60)) ?? []
            expect(stored.contains { $0.kind == "start" && $0.status == .done }, "start stored: \(stored.map(\.label))")
        }
    }),
    ("router: sharing on the network needs the key; tools get their own default model", {
        try await RouterHarness.with { r in
            let router = ModelRouter(service: r.h.service)
            func remote(_ headers: [String: String]) async -> Int {
                var req = HTTPRequest(method: "GET", path: "/v1/models", query: [:], headers: headers, body: Data())
                req.fromLoopback = false
                return await router.handle(req).status
            }
            expectEqual(await remote(["x-api-key": "anything"]), 403)            // not shared: refused whatever is sent
            var share = GhostSettings(); share.routerShareOnNetwork = true
            let shared = try await r.h.client.update(share)
            let key = shared.routerNetworkKey ?? ""
            expect(key.hasPrefix("gs-") && key.count > 40, "a long random key: \(key)")
            expectEqual(await remote([:]), 401)
            expectEqual(await remote(["authorization": "Bearer gs-wrong"]), 401)
            expectEqual(await remote(["authorization": "Bearer \(key)"]), 200)
            expectEqual(await remote(["x-api-key": key]), 200)
            var renew = GhostSettings(); renew.routerNetworkKey = ""
            let renewed = try await r.h.client.update(renew).routerNetworkKey ?? ""
            expect(renewed != key && renewed.hasPrefix("gs-"), "new key")
            expectEqual(await remote(["x-api-key": key]), 401)                   // the old key stops working
            var off = GhostSettings(); off.routerShareOnNetwork = false
            _ = try await r.h.client.update(off)
            expectEqual(await remote(["x-api-key": renewed]), 403)
            // Per-tool default model for names Ghost State does not have; others keep the usual order.
            let models = await r.h.service.modelList().filter { $0.kind == .text && !$0.engines.isEmpty }
            guard let pick = models.last else { expect(false, "no models"); return }
            var tools = GhostSettings(); tools.routerToolModels = ["Claude Code": pick.id]
            _ = try await r.h.client.update(tools)
            expectEqual(await router.resolve("claude-sonnet-4", tool: "Claude Code")?.id, pick.id)
            expectEqual(await router.resolve(models[0].name, tool: "Claude Code")?.id, models[0].id)   // a real name still wins
            // Per-model context, validated; ports outside 1024-65535 refused.
            var ctx = GhostSettings(); ctx.routerModelContext = [pick.id: 8192]
            expectEqual(try await r.h.client.update(ctx).routerModelContext?[pick.id], 8192)
            ctx.routerModelContext = [pick.id: 100]
            do { _ = try await r.h.client.update(ctx); expect(false, "100-token context accepted") } catch {}
            var port = GhostSettings(); port.routerPort = 80
            do { _ = try await r.h.client.update(port); expect(false, "port 80 accepted") } catch {}
        }
    }),
    ("usage: names tools from their User-Agent", {
        expectEqual(RequestRecord.tool(userAgent: "claude-cli/2.1.0 (external, cli)", client: nil), "Claude Code")
        expectEqual(RequestRecord.tool(userAgent: "opencode/0.9", client: nil), "OpenCode")
        expectEqual(RequestRecord.tool(userAgent: "curl/8.7", client: nil), "curl")
        expectEqual(RequestRecord.tool(userAgent: "anything", client: "Ghost State Chat"), "Ghost State Chat")
        let r = RequestRecord(time: Date(), model: "m", engine: "e", tool: "t", api: "openai", promptTokens: 10, completionTokens: 101,
                              seconds: 6, timeToFirstToken: 1, status: 200)
        expectEqual(r.tokensPerSecond, 20)
        // An answer sent all at once: its "first token" is the whole answer, so time the whole request
        // (this once showed 214,259 tok/s).
        let whole = RequestRecord(time: Date(), model: "m", engine: "e", tool: "t", api: "openai", promptTokens: 10, completionTokens: 300,
                                  seconds: 3.0, timeToFirstToken: 2.9999, status: 200)
        expectEqual(whole.tokensPerSecond, 100)
        let instant = RequestRecord(time: Date(), model: "m", engine: "e", tool: "t", api: "openai", promptTokens: 10, completionTokens: 300,
                                    seconds: 0.001, timeToFirstToken: nil, status: 200)
        expectEqual(instant.tokensPerSecond, nil)
        // The average is weighted by time: 1,000 tokens over 10 s and 10 over 0.1 s is 1,010 / 10.1 s.
        let t = Date()
        let report = UsageReport.make([
            RequestRecord(time: t, model: "m", engine: "e", tool: "t", api: "openai", promptTokens: nil, completionTokens: 1000, seconds: 10, timeToFirstToken: nil, status: 200),
            RequestRecord(time: t, model: "m", engine: "e", tool: "t", api: "openai", promptTokens: nil, completionTokens: 10, seconds: 0.1, timeToFirstToken: nil, status: 200),
        ], since: t.addingTimeInterval(-60), until: t.addingTimeInterval(60), count: 4, models: nil, tools: nil)
        expectEqual(report.averageTokensPerSecond.map { ($0 * 10).rounded() / 10 }, 100)
    }),
    ("server: a stranger is refused on the headers, before the body is read", {
        let handled = LockedBox(0)
        let server = HTTPServer(port: 0, admit: { $0.headers["x-key"] == "ok" ? nil : .error(401, "no") }) { r in handled.update { $0 += 1 }; return .json(["bytes": .number(Double(r.body.count))] as JSONValue) }
        let port = Int(try server.start())
        defer { server.stop() }
        // Announces 1 MB and sends none of it: only an answer on the headers can come back.
        func ask(_ key: String, body: Data?) throws -> String {
            let fd = socket(AF_INET, SOCK_STREAM, 0); defer { close(fd) }
            var addr = sockaddr_in(); addr.sin_family = sa_family_t(AF_INET); addr.sin_port = in_port_t(UInt16(port).bigEndian); addr.sin_addr.s_addr = inet_addr("127.0.0.1")
            _ = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
            var wait = timeval(tv_sec: 5, tv_usec: 0); setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &wait, socklen_t(MemoryLayout<timeval>.size))
            let head = Array("POST / HTTP/1.1\r\nHost: x\r\nX-Key: \(key)\r\nContent-Length: \(body?.count ?? 1_000_000)\r\n\r\n".utf8)
            _ = send(fd, head, head.count, 0)
            if let body { usleep(100_000); let b = Array(body); _ = send(fd, b, b.count, 0) }
            var buf = [UInt8](repeating: 0, count: 2048); let n = recv(fd, &buf, buf.count, 0)
            return String(decoding: buf.prefix(max(0, n)), as: UTF8.self)
        }
        let refused = try ask("bad", body: nil)
        expect(refused.hasPrefix("HTTP/1.1 401"), "refused without its body")
        expectEqual(handled.get(), 0)
        let admitted = try ask("ok", body: Data(repeating: 65, count: 5000))
        expect(admitted.contains("5000"), "admitted, and the whole body arrives")
    }),
    ("engines: oMLX gets a folder of its own, one model, and no web pages", {
        let home = URL(fileURLWithPath: tempDir()), app = home.appendingPathComponent("omlx-cli").path
        FileManager.default.createFile(atPath: app, contents: Data("#!/bin/sh\n".utf8), attributes: [.posixPermissions: 0o755])
        let folder = tempDir() + "/snapshots/0a1b2c"   // the Hugging Face cache names folders after commits
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        for f in ["config.json", "model.safetensors"] { FileManager.default.createFile(atPath: folder + "/" + f, contents: Data("{}".utf8)) }
        let a = OMLXAdapter(home: home, candidates: [app])
        let m = ModelRecord(id: "m", name: "mlx-community/Qwen3-0.6B-4bit", path: folder, sizeBytes: 1, format: .safetensors, quant: "4-bit", source: "",
                            sourceKind: .huggingface, engines: [], notes: "", kind: .text)
        expectEqual(a.detect().executablePath, app); expect(a.compatibility(with: m).isCompatible, "runs MLX folders")
        try FileManager.default.createDirectory(at: home.appendingPathComponent("models/old"), withIntermediateDirectories: true)
        let spec = try a.launchSpec(for: m, port: 8099, options: LaunchOptions(contextTokens: 65536))
        expectEqual(try FileManager.default.contentsOfDirectory(atPath: home.path + "/models"), ["Qwen3-0.6B-4bit"])
        expectEqual(a.servedModelName(for: m), "Qwen3-0.6B-4bit")
        expect(Files.isFile(atPath: home.path + "/models/Qwen3-0.6B-4bit/config.json"), "the link reaches the model")
        expect(spec.arguments.contains("--no-hf-cache") && spec.arguments.contains(home.path), spec.arguments.joined(separator: " "))
        func json(_ f: String) throws -> JSONValue { try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: home.appendingPathComponent(f))) }
        expectEqual(try json("settings.json")["server"]?["cors_origins"], .array([.string("http://127.0.0.1:8099")]))
        expectEqual(try json("settings.json")["sampling"]?["max_context_window_policy"], .number(65536))
        expectEqual(try json("model_settings.json")["models"]?["Qwen3-0.6B-4bit"]?["is_pinned"], .bool(true))
        expectEqual(OMLXAdapter.cacheGB(freeBytes: 900_000_000_000), 20); expectEqual(OMLXAdapter.cacheGB(freeBytes: 50_000_000_000), 5)
    }),
    ("engines: oMLX drafts only when asked and the model can, and is given a settings file it can read", {
        func safetensors(_ path: String, _ shapes: [String: [Int]]) {
            let h = (try? JSONEncoder().encode(shapes.mapValues { JSONValue.object(["dtype": "U32", "shape": .array($0.map { .number(Double($0)) }), "data_offsets": [0, 0]]) })) ?? Data()
            var n = UInt64(h.count).littleEndian
            FileManager.default.createFile(atPath: path, contents: Data(bytes: &n, count: 8) + h)
        }
        func make(_ config: String, _ shapes: [String: [Int]]) -> ModelRecord {
            let dir = tempDir()
            FileManager.default.createFile(atPath: dir + "/config.json", contents: Data(config.utf8)); safetensors(dir + "/model.safetensors", shapes)
            return ModelRecord(id: dir, name: "o/Qwen4", path: dir, sizeBytes: 1, format: .safetensors, quant: "4-bit", source: "", sourceKind: .local, engines: ["omlx"], notes: "", kind: .text)
        }
        let config = #"{"model_type":"qwen4_moe","text_config":{"mtp_num_hidden_layers":1},"quantization":{"bits":4,"group_size":64,"mode":"affine"}}"#
        // 2048 numbers wide: 256 words at 4 bits, 512 at 8, with 32 scales.
        let odd = make(config, ["mtp.gate.weight": [256, 512], "mtp.gate.scales": [256, 32], "mtp.up.weight": [8, 256], "mtp.up.scales": [8, 32], "model.x.weight": [1]])
        let stripped = make(config, ["model.x.weight": [1]]), fine = make(config, ["mtp.up.weight": [8, 256], "mtp.up.scales": [8, 32]])
        expect(MTPHead.isIn(odd) && MTPHead.isIn(fine) && !MTPHead.isIn(stripped), "a head promised but left out")
        let home = URL(fileURLWithPath: tempDir()), a = OMLXAdapter(home: home, candidates: ["/usr/bin/true"])
        func start(_ m: ModelRecord, _ drafting: Bool?) throws -> (on: JSONValue?, config: JSONValue) {
            var o = LaunchOptions(); o.drafting = drafting
            _ = try a.launchSpec(for: m, port: 1, options: o)
            func json(_ f: String) throws -> JSONValue { try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: home.appendingPathComponent(f))) }
            return (try json("model_settings.json")["models"]?["Qwen4"]?["mtp_enabled"], try json("models/Qwen4/config.json"))
        }
        expectEqual(try start(odd, nil).on, .bool(false)); expectEqual(try start(stripped, true).on, .bool(false))
        let r = try start(odd, true)
        expectEqual(r.on, .bool(true)); expectEqual(r.config["quantization"]?["mtp.gate"]?["bits"], .number(8)); expect(r.config["quantization"]?["mtp.up"] == nil, "one that is right")
        expect(Files.isFile(atPath: home.path + "/models/Qwen4/model.safetensors"), "the weights are linked")
        expectEqual(try String(contentsOfFile: odd.path + "/config.json", encoding: .utf8), config)   // the model's own file stays
        expect(MTPHead.correctedConfig(fine.path) == nil, "nothing to correct")
        expect(ModelTuning(drafting: false).isEmpty && !ModelTuning(drafting: true).isEmpty, "off is the default")
        // Splash is told when a model's picture half was left out.
        let splash = SplashAdapter()
        let textOnly = try splash.launchSpec(for: odd, port: 1, options: LaunchOptions()).arguments
        expect(textOnly.contains("--language-only"), "text only")
        FileManager.default.createFile(atPath: odd.path + "/preprocessor_config.json", contents: Data("{}".utf8))
        let sees = try splash.launchSpec(for: odd, port: 1, options: LaunchOptions()).arguments
        expect(!sees.contains("--language-only"), "one that sees")
    }),
    ("engines: Splash is asked which MLX models it runs, and is the default for those alone", {
        // A stand-in laid out as Homebrew does, that runs one size and refuses weights named "odd".
        let prefix = tempDir(), fm = FileManager.default
        for d in ["/bin", "/libexec/engine"] { try fm.createDirectory(atPath: prefix + d, withIntermediateDirectories: true) }
        func script(_ path: String, _ text: String) { fm.createFile(atPath: path, contents: Data(("#!/bin/sh\n" + text).utf8), attributes: [.posixPermissions: 0o755]) }
        script(prefix + "/bin/splash", "exit 0\n")
        script(prefix + "/libexec/engine/splash", """
            grep -q '"hidden_size":2048' "$4" || { echo 'error: no supported model has this architecture (1024); supported: X' >&2; exit 1; }
            [ -n "$5" ] && [ ! -f "$5/model.safetensors" ] && { echo 'error: no weights' >&2; exit 1; }
            [ -n "$5" ] && grep -q odd "$5/model.safetensors" && { echo 'error: 3-bit weights are not supported' >&2; exit 1; }
            echo '{"family":"X"}'
            """)
        func make(_ hidden: Int, _ tensor: String, bytes: Int = 8) -> ModelRecord {
            let dir = tempDir()
            fm.createFile(atPath: dir + "/config.json", contents: Data(#"{"model_type":"qwen4_moe","architectures":["Qwen4MoeForConditionalGeneration"],"text_config":{"hidden_size":\#(hidden)}}"#.utf8))
            let h = Data(#"{"\#(tensor)":{"dtype":"U8","shape":[1],"data_offsets":[0,\#(bytes)]},"other":{"dtype":"U8","shape":[1],"data_offsets":[\#(bytes),\#(bytes + 5)]}}"#.utf8)
            var n = UInt64(h.count).littleEndian
            fm.createFile(atPath: dir + "/model.safetensors", contents: Data(bytes: &n, count: 8) + h + Data(count: 64))
            return ModelRecord(id: dir, name: "o/M", path: dir, sizeBytes: 1, format: .safetensors, quant: "4-bit", source: "", sourceKind: .local, engines: ["mlx", "mlx-vlm", "splash"], notes: "", kind: .text)
        }
        let splash = SplashAdapter(executable: prefix + "/bin/splash"), right = make(2048, "a"), small = make(1024, "a"), odd = make(2048, "odd")
        expect(splash.compatibility(with: right).isCompatible, "the size it runs")
        for (m, why) in [(small, "exact sizes"), (odd, "3-bit weights")] {
            if case .incompatible(let said) = splash.compatibility(with: m) { expect(said.contains(why), said) } else { expect(false, "ran \(why)") }
        }
        // Too old to be asked, or not here: nothing is claimed.
        script(prefix + "/libexec/engine/splash", "echo 'error: unknown command model-check' >&2; exit 2\n")
        expect(SplashCheck.ask(make(2048, "a"), splash: prefix + "/bin/splash") == nil && SplashCheck.ask(right, splash: nil) == nil, "no answer is not a yes")
        // The app goes by what the helper wrote down, which survives being sent to it.
        var told = right; told.splashRuns = true
        let said = try GhostJSON.decoder().decode(ModelRecord.self, from: GhostJSON.encoder().encode(told))
        expectEqual(EngineChoice.preferred(for: said, saved: nil, benchmarks: []), "splash")
        expectEqual(EngineChoice.preferred(for: right, saved: nil, benchmarks: []), "mlx-vlm")
        expectEqual(EngineChoice.preferred(for: said, saved: [said.id: "mlx"], benchmarks: []), "mlx")

        // The table is counted only where it is held in memory.
        let dir = tempDir(), t = make(2048, "model.layers.1.ple.ple_embedding.ngram_embedding.0.weight", bytes: 40)
        try fm.createDirectory(atPath: dir + "/o", withIntermediateDirectories: true); try fm.copyItem(atPath: t.path, toPath: dir + "/o/Qwen4")
        expectEqual(Registry.scan(ScanRoots(localDirectories: [], ghostStateModels: dir)).first?.tableBytes, 40)
        var big = t; big.sizeBytes = 32_000_000_000; big.tableBytes = 11_500_000_000
        func need(_ engine: String, _ ram: UInt64) -> Double { Double(FitEstimate.estimate(model: big, contextTokens: 16384, memory: MemoryInfo(totalBytes: ram << 30, availableBytes: ram << 30), freedByStopping: 0, measured: [], engineID: engine).weightsBytes) / 1e9 }
        for e in ["splash", "omlx", "rapidmlx"] { expect(abs(need(e, 36) - 21.1) < 0.2, "\(e) \(need(e, 36))") }
        expect(need("mlx", 36) > 31.9 && need("omlx", 64) > 31.9 && need("rapidmlx", 64) > 31.9 && need("splash", 64) < 21.3, "held where there is room")
    }),
    ("engines: Rapid-MLX gets a key, sends no usage reports, fetches nothing, and is never picked by itself", {
        let folder = tempDir()
        for (f, t) in [("config.json", #"{"model_type":"qwen4_moe"}"#), ("model.safetensors", "{}")] { FileManager.default.createFile(atPath: folder + "/" + f, contents: Data(t.utf8)) }
        let a = RapidMLXAdapter(stateDirectory: URL(fileURLWithPath: tempDir()), executable: "/usr/bin/true", memoryBytes: 36 << 30)
        var m = ModelRecord(id: "m", name: "o/Qwen4", path: folder, sizeBytes: 32_000_000_000, format: .safetensors, quant: "4-bit", source: "", sourceKind: .huggingface, engines: ["rapidmlx", "mlx"], notes: "", kind: .text)
        expect(a.compatibility(with: m).isCompatible, "runs MLX folders")
        let spec = try a.launchSpec(for: m, port: 8104, options: LaunchOptions(contextTokens: 32768))
        expectEqual(spec.environment["RAPID_MLX_TELEMETRY"], "0"); expectEqual(spec.environment["RAPID_MLX_API_KEY"], a.requestKey)
        expect(a.requestKey?.isEmpty == false && !spec.arguments.contains(a.requestKey ?? ""), "the key is in the arguments, where any program can read it")
        for flag in ["--disable-model-downloads", "--disable-disk-caches", "--ssd-offload"] { expect(spec.arguments.contains(flag), flag) }
        // With room for all of it, or for any other model, nothing is left on the SSD.
        expect(!RapidMLXAdapter.tableOnDisk(m, memoryBytes: 128 << 30), "a big Mac")
        try Data(#"{"model_type":"qwen3_5"}"#.utf8).write(to: URL(fileURLWithPath: folder + "/config.json"))
        expect(!RapidMLXAdapter.tableOnDisk(m, memoryBytes: 36 << 30), "another model")
        expectEqual(EngineChoice.preferred(for: m, saved: nil, benchmarks: []), "mlx")
        m.engines = ["rapidmlx", "splash"]
        expectEqual(EngineChoice.preferred(for: m, saved: nil, benchmarks: []), "splash")
        expectEqual(EngineChoice.preferred(for: m, saved: ["m": "rapidmlx"], benchmarks: []), "rapidmlx")
    }),
    ("engines: MLX Vision runs models that see, with a private key added to every request", {
        let dir = tempDir(), sees = dir + "/sees", reads = dir + "/reads", state = URL(fileURLWithPath: dir + "/state")
        for (f, config) in [(sees, #"{"model_type":"gemma4","vision_config":{"depth":2}}"#), (reads, #"{"model_type":"qwen3","vision_config":null}"#)] {
            try FileManager.default.createDirectory(atPath: f, withIntermediateDirectories: true)
            FileManager.default.createFile(atPath: f + "/config.json", contents: Data(config.utf8)); FileManager.default.createFile(atPath: f + "/model.safetensors", contents: Data("x".utf8))
        }
        func model(_ path: String) -> ModelRecord { ModelRecord(id: path, name: "m", path: path, sizeBytes: 1, format: .safetensors, quant: "", source: "", sourceKind: .local, engines: ["mlx", "mlx-vlm"], notes: "", kind: .text) }
        let a = MLXVLMAdapter(stateDirectory: state)
        expect(a.compatibility(with: model(sees)).isCompatible && !a.compatibility(with: model(reads)).isCompatible, "only models that take images or sound")
        expectEqual(EngineChoice.preferred(for: model(sees), saved: nil, benchmarks: []), "mlx-vlm")
        let spec = try a.launchSpec(for: model(sees), port: 1, options: LaunchOptions())
        guard let key = a.requestKey else { expect(false, "key"); return }
        expectEqual(spec.environment["MLX_VLM_SERVER_API_KEY"], key); expect(key.count >= 32 && !spec.arguments.contains(key), "not among the arguments")
        expectEqual(MLXVLMAdapter(stateDirectory: state).requestKey, key)   // the same for the next helper
        expectEqual(try FileManager.default.attributesOfItem(atPath: state.path + "/engine-key")[.posixPermissions] as? Int, 0o600)
        expectEqual(try MLXVLMAdapter.readiness(["preload_in_progress": true, "preload_failures": [:]]), false)
        expectEqual(try MLXVLMAdapter.readiness(["preload_in_progress": false, "preload_failures": [:], "loaded_model": "/m"]), true)
        do { _ = try MLXVLMAdapter.readiness(["preload_failures": ["text_generation": ["error": "unsupported"]]]); expect(false, "a failed load is an error") }
        catch { expectEqual(error.localizedDescription, "unsupported") }
        // Requests to that port carry the key; a header the caller set stays.
        let seen = LockedBox<[String?]>([])
        let server = HTTPServer(port: 0) { r in seen.update { $0.append(r.headers["authorization"]) }; return .json(["ok": true] as JSONValue) }
        let port = Int(try server.start()); defer { server.stop(); EngineKeys.set(nil, port: port) }
        let url = URL(string: "http://127.0.0.1:\(port)/")!
        _ = try await HTTPClient.request(url); EngineKeys.set(key, port: port); _ = try await HTTPClient.request(url)
        _ = try await HTTPClient.request(url, headers: ["Authorization": "mine"])
        for try await _ in HTTPClient.streamLines(url, json: [:], timeout: 5) {}
        expectEqual(seen.get(), [nil, "Bearer " + key, "mine", "Bearer " + key])
    }),
    ("tuning: a model's settings fill what a tool leaves open, and are kept per model", {
        let t = ModelTuning(temperature: 0.6, topK: 20, maxTokens: 500)
        var body: [String: JSONValue] = ["temperature": 0.1, "top_k": .null]
        t.fill(&body, tool: "Claude Code")
        expectEqual(body, ["temperature": 0.1, "top_k": 20, "max_tokens": 500])   // the tool's own choice stays
        var limited: [String: JSONValue] = ["max_completion_tokens": 9]; t.fill(&limited, tool: "Zed"); expectEqual(limited["max_completion_tokens"], 9); expect(limited["max_tokens"] == nil, "the tool's own limit")
        var chat: [String: JSONValue] = ["max_tokens": 32768]; t.fill(&chat, tool: RouterChat.clientName); expectEqual(chat["max_tokens"], 500)
        expect(ModelTuning(temperature: 3).problem != nil && ModelTuning(parallel: 0).problem != nil && t.problem == nil, "values are checked")
        let gguf = ModelRecord(id: "g", name: "g", path: "/g.gguf", sizeBytes: 1, format: .gguf, quant: "", source: "", sourceKind: .local, engines: ["llamacpp"], notes: "", kind: .text)
        var options = LaunchOptions(); options.parallel = 6
        let args = try LlamaCppAdapter().launchSpec(for: gguf, port: 1, options: options).arguments
        expectEqual(args.firstIndex(of: "-np").map { args[$0 + 1] }, "6"); expect(args.contains("--kv-unified"), "one shared context")
        try await RouterHarness.with { r in
            let id = await r.h.service.modelList().first { $0.name == "Tiny-Q4_K_M" }?.id ?? ""
            var s = GhostSettings(); s.modelTuning = [id: t]
            expectEqual(try await r.h.client.update(s).modelTuning, [id: t])
            expectEqual(GhostConfig.load(from: r.h.stateDir).modelTuning, [id: t])
            s.modelTuning = [id: ModelTuning(topP: 7)]
            do { _ = try await r.h.client.update(s); expect(false, "accepted Top P 7") } catch {}
            s.modelTuning = [id: ModelTuning()]
            expectEqual(try await r.h.client.update(s).modelTuning, [:])
        }
    }),
    ("chat: pictures are made small, stripped of where they were taken, and sent as the API expects", {
        let big = CGContext(data: nil, width: 4000, height: 2000, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let png = NSMutableData(), out = CGImageDestinationCreateWithData(png, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(out, big.makeImage()!, [kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 40.7]] as CFDictionary); CGImageDestinationFinalize(out)
        guard let jpeg = ChatImage.prepared(png as Data), let source = CGImageSourceCreateWithData(jpeg as CFData, nil),
              let p = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else { expect(false, "prepared"); return }
        expectEqual(p[kCGImagePropertyPixelWidth] as? Int, 1568); expectEqual(p[kCGImagePropertyPixelHeight] as? Int, 784); expect(p[kCGImagePropertyGPSDictionary] == nil, "no location")
        // A see-through picture lands on white, not black.
        let pixel = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        pixel.draw(CGImageSourceCreateImageAtIndex(source, 0, nil)!, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        expect(pixel.data!.load(as: UInt8.self) > 250, "white behind")
        expect(ChatImage.prepared(Data("not a picture".utf8)) == nil, "refuses other files")
        guard case .array(let parts)? = RouterChat.Message(role: "user", content: "What is it?", images: [jpeg]).json["content"] else { expect(false, "parts"); return }
        expectEqual(parts.map { $0["type"]?.stringValue }, ["image_url", "text"]); expect(parts[0]["image_url"]?["url"]?.stringValue?.hasPrefix("data:image/jpeg;base64,") == true, "as a data URL")
        expectEqual(RouterChat.Message(role: "user", content: "hi").json["content"], "hi")
        var sees = ModelRecord(id: "g", name: "g", path: "/g.gguf", sizeBytes: 1, format: .gguf, quant: "", source: "", sourceKind: .local, engines: ["llamacpp", "magnitude"], notes: "", kind: .text)
        expectEqual(ChatImage.engines(for: sees), []); sees.companions.visionProjector = "/mmproj.gguf"; expectEqual(ChatImage.engines(for: sees), ["llamacpp"])
    }),
    ("engines: web pages are kept out, and embeddings run beside the chat model", {
        expectEqual(LlamaCppAdapter().browserGuard(port: 8091), ["--cors-origins", "localhost"])
        expectEqual(MLXAdapter().browserGuard(port: 8092), ["--allowed-origins", "http://127.0.0.1:8092"])
        let e = LlamaCppEmbeddingsAdapter()
        let m = ModelRecord(id: "e", name: "Qwen3-Embedding-0.6B-Q8_0", path: "/m/e.gguf", sizeBytes: 1, format: .gguf, quant: "Q8_0", source: "",
                            sourceKind: .local, engines: [], notes: "", kind: .embedding, contextLength: 32768)
        expect(e.compatibility(with: m).isCompatible && !LlamaCppAdapter().compatibility(with: m).isCompatible, "its own engine")
        expect(e.runsAlongside, "beside the chat model")
        let args = try e.launchSpec(for: m, port: 1, options: LaunchOptions(contextTokens: 32768)).arguments
        expect(args.contains("--embeddings") && args.contains("8192") && !args.contains("32768"), args.joined(separator: " "))
        try await RouterHarness.with { r in
            let none = try await r.post("/v1/embeddings", ["model": "text-embedding-3-small", "input": "hi"], headers: ["Content-Type": "application/json"])
            expectEqual(none.status, 404); expectEqual(await r.h.service.engines.currentRuns().count, 0)
        }
    }),
    ("router: browsers, other hosts and non-JSON posts are refused", {
        try await RouterHarness.with { r in
            let body: JSONValue = ["model": "Tiny-Q4_K_M", "messages": []]
            expectEqual(try await r.post("/v1/chat/completions", body, headers: ["Content-Type": "application/json", "Origin": "https://evil.example"]).status, 403)
            expectEqual(try await r.post("/v1/chat/completions", body, headers: ["Content-Type": "application/json", "Host": "evil.example"]).status, 403)
            // What a web page can send without asking first: a text/plain POST. (Built by hand: the
            // client helper always sends application/json.)
            var plain = URLRequest(url: URL(string: "http://127.0.0.1:\(r.port)/v1/chat/completions")!)
            plain.httpMethod = "POST"
            plain.setValue("text/plain", forHTTPHeaderField: "Content-Type")
            plain.httpBody = Data(#"{"model":"Tiny-Q4_K_M","messages":[]}"#.utf8)
            let (_, resp) = try await URLSession(configuration: .ephemeral).data(for: plain)
            expectEqual((resp as? HTTPURLResponse)?.statusCode, 415)
            // Plain text that only mentions JSON, and a form from a sandboxed frame (Origin: null): sent without asking too.
            plain.setValue("text/plain; x=application/json", forHTTPHeaderField: "Content-Type")
            expectEqual((try await URLSession(configuration: .ephemeral).data(for: plain).1 as? HTTPURLResponse)?.statusCode, 415)
            let form = HTTPRequest(method: "POST", path: "/v1/audio/transcriptions", headers: ["host": "127.0.0.1", "origin": "null", "content-type": "multipart/form-data; boundary=x"])
            expectEqual(await ModelRouter(service: r.h.service).handle(form).status, 403)
            expectEqual(await r.h.service.engines.currentRuns().count, 0)   // nothing was started
        }
    }),
] }

extension JSONValue {
    var arrayFirst: JSONValue? { if case .array(let a) = self { return a.first }; return nil }
}
