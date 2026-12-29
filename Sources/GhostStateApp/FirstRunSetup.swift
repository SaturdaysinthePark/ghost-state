import GhostCore
import SwiftUI

/// Gets a first model running, step by step: the engine when it is missing, the model when there is none,
/// then loads it. It carries on when the guide is closed.
@MainActor @Observable final class FirstRunSetup {
    enum Stage: Int { case engine, download, load, ready }
    let title: String
    /// The engine to install first, and how.
    let engine: (id: String, name: String, how: String)?
    let starter: StarterModel?
    fileprivate(set) var stage: Stage
    fileprivate(set) var problem: String?
    fileprivate(set) var jobID: String?
    /// The guide is open on it; closed, a problem is told as an alert.
    var watched = true
    fileprivate var model: ModelRecord?
    fileprivate var task: Task<Void, Never>?
    fileprivate var firstSeen: (at: Date, progress: Double)?

    fileprivate init(title: String, engine: (id: String, name: String, how: String)?, starter: StarterModel?, model: ModelRecord?) {
        self.title = title; self.engine = engine; self.starter = starter; self.model = model
        stage = engine != nil ? .engine : starter != nil ? .download : .load
    }

    /// Bytes a second since the download was first seen, once that says something.
    func rate(_ progress: Double, now: Date) -> Double? {
        guard let s = starter, let f = firstSeen, now.timeIntervalSince(f.at) > 3, progress > f.progress else { return nil }
        return (progress - f.progress) * Double(s.bytes) / now.timeIntervalSince(f.at)
    }
}

extension AppModel {
    /// What the first run would do on this Mac now.
    func firstRunPlan() -> FirstRun {
        let brew = LlamaCppAdapter.lookUp("brew") != nil, uv = LlamaCppAdapter.lookUp("uv") != nil
        let disk = (try? URL(fileURLWithPath: NSHomeDirectory()).resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage
        return FirstRun.plan(models: models, hasLlamaCpp: engines.first { $0.id == "llamacpp" }?.installed == true, hasHomebrew: brew,
                             memory: state?.system ?? MemoryInfo(totalBytes: ProcessInfo.processInfo.physicalMemory, availableBytes: 0), freeDisk: disk,
                             fits: { m in
                                 let c = self.firstContext(m)
                                 return self.fit(m, context: c, options: LaunchOptions(contextTokens: c))?.verdict == .fits
                             },
                             engineFor: { FirstRun.installable(for: $0, adapters: self.adapters, hasHomebrew: brew, hasUV: uv) })
    }

    /// The context a first start uses: the usual one, or a shorter one that fits in what is free now.
    func firstContext(_ m: ModelRecord) -> Int {
        if let own = router.routerModelContext?[m.id] { return own }
        let usual = router.routerContextTokens ?? 32768
        return ([usual] + [16384, 8192].filter { $0 < usual }).first { fit(m, context: $0, options: LaunchOptions(contextTokens: $0))?.verdict == .fits } ?? usual
    }

    /// How an engine would be installed here: "with Homebrew", "17 MB from GitHub".
    func howInstalled(_ id: String) -> String {
        switch engines.first(where: { $0.id == id })?.install?.method ?? adapter(id)?.install?.method {
        case .homebrew?: "with Homebrew"
        case .uvTool?: "with uv"
        default: id == "llamacpp" ? "17 MB from GitHub" : "from GitHub"
        }
    }

    func setUp(_ step: FirstRun.Step) {
        let engine = { (id: String) in (id: id, name: self.engineName(id), how: self.howInstalled(id)) }
        let s: FirstRunSetup
        switch step {
        case .start(let m, _): s = FirstRunSetup(title: ModelNames.title(m), engine: nil, starter: nil, model: m)
        case .installEngine(let id, let m, _): s = FirstRunSetup(title: ModelNames.title(m), engine: engine(id), starter: nil, model: m)
        case .download(let d, _, let id): s = FirstRunSetup(title: d.title, engine: id.map(engine), starter: d, model: nil)
        }
        run(s)
    }

    /// A suggested model already on its way, as after the app was quit during the download: the guide picks it up again.
    func resumeSetup() {
        guard setup == nil, let d = StarterModel.all.first(where: { s in runningJobs.contains { $0.kind == "download" && $0.label == "Download \(s.variant)" } }) else { return }
        run(FirstRunSetup(title: d.title, engine: nil, starter: d, model: nil))
    }

    func retrySetup() {
        guard let s = setup else { return }
        s.problem = nil
        run(s)
    }

    func cancelSetup() {
        guard let s = setup else { return }
        s.task?.cancel()
        if let job = runningJobs.first(where: { $0.id == s.jobID }) { cancel(job) }
        setup = nil
    }

    private func run(_ s: FirstRunSetup) {
        setup = s
        s.task = Task {
            do { try await steps(s) } catch {
                guard !Task.isCancelled, setup === s else { return }
                s.problem = error.localizedDescription
                if !s.watched { alert = "\(s.title) isn't ready: \(error.localizedDescription)"; setup = nil }
            }
        }
    }

    private func steps(_ s: FirstRunSetup) async throws {
        guard let client else { throw EngineError.requestFailed("Not connected to the Ghost State helper yet.") }
        func finish(_ job: JobRecord) async throws -> JobRecord {
            var job = job
            s.jobID = job.id
            while job.status == .running { try Task.checkCancellation(); job = try await client.job(job.id, wait: true) }
            if job.status == .failed { throw EngineError.requestFailed(job.error ?? "\(job.label) failed.") }
            return job
        }
        if s.stage == .engine, let e = s.engine {
            _ = try await finish(try await client.install(engineID: e.id))
            s.stage = s.starter != nil ? .download : .load
        }
        if s.stage == .download, let d = s.starter {
            s.firstSeen = nil
            let already = runningJobs.first { $0.kind == "download" && $0.label == "Download \(d.variant)" }
            let started: JobRecord
            if let already { started = already } else { started = try await client.hubDownload(repo: d.repo, variant: d.variant) }
            let job = try await finish(started)
            var paths: [String] = []
            if case .array(let list)? = job.result?["paths"] { paths = list.compactMap(\.stringValue) }
            guard let m = try await client.models(refresh: true).first(where: { paths.contains($0.path) && $0.kind == .text }) else {
                throw EngineError.requestFailed("The download finished, but the model isn't in the list yet. Look for it in Models.")
            }
            s.model = m; s.stage = .load
        }
        s.jobID = nil
        guard let known = s.model else { return }
        // As it is now: installing an engine adds to what can run it.
        let m = try await client.models(refresh: true).first { $0.id == known.id } ?? known
        guard let engine = preferredEngine(m) else { throw EngineError.requestFailed("No engine on this Mac runs \(s.title).") }
        _ = try await startAndWait(m, on: engine, options: LaunchOptions(contextTokens: firstContext(m)))
        // Chat opens on the model that runs: not before this app has heard that it does.
        for _ in 0..<50 where !isRunning(m) { try await Task.sleep(for: .milliseconds(100)) }
        s.stage = .ready
        if !s.watched { setup = nil }
    }

    /// Called as the download moves, so its speed can be told.
    func noteSetupProgress(_ progress: Double) {
        if let s = setup, s.stage == .download, s.firstSeen == nil, progress > 0 { s.firstSeen = (Date(), progress) }
    }
}
