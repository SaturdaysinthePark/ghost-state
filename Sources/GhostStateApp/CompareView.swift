import GhostCore
import SwiftUI

/// The same prompt to two models, one after the other (they rarely fit in memory together).
/// Every finished comparison is saved and listed on the left, so it can be reopened or run again.
struct CompareView: View {
    @Environment(AppModel.self) private var app
    @State private var left = ""
    /// A model's name, or `sameAsLeft` to follow the left side.
    @State private var right = ""
    static let sameAsLeft = "=left"
    private var rightModel: String { right == Self.sameAsLeft ? left : right }
    @State private var leftEngine = ""
    @State private var rightEngine = ""
    @State private var leftContext = 0
    @State private var rightContext = 0
    @State private var measures: [String: CompareMeasure] = [:]
    @State private var prompt = "Write a Python function that returns the n-th Fibonacci number iteratively, with a docstring and two doctests."
    @State private var results: [String: ChatTurn] = [:]
    /// How many requests to send together, and whether to try fewer first.
    @State private var requests = 1
    @State private var stepUp = true
    /// The most sent together so far, which the figures are about.
    @State private var shown = 1
    @State private var stages: [String: [LoadMeter.Stage]] = [:]
    /// What the page is about: chosen before a run, then what was run.
    @State private var kind = CompareKind.one
    /// Too narrow for the two sides and the charts in one row.
    @State private var narrow = false
    @State private var pictureSaved = false
    /// The request, and the coding test, being looked at.
    @State private var request = 0
    @State private var test: String?
    /// The option each engine's program has for several requests, once looked up, and the engine being changed.
    @State private var requestFlags: [String: String] = [:]
    @State private var fixing: String?
    @State private var running: String?
    @State private var task: Task<Void, Never>?
    @State private var suite: [String: [CodingSuite.Result]] = [:]
    @State private var suiteTask: Task<Void, Never>?
    @State private var saved: [SavedComparison] = []
    /// The saved comparison on screen, if any (a new run on the same prompt and models updates it).
    @State private var currentID: UUID?
    @State private var selection: UUID?
    @State private var deleting: SavedComparison?
    @State private var tight = false
    @State private var search = ""
    /// nil shows every type.
    @State private var only: CompareKind?
    /// "" shows every one.
    @State private var onlyModel = ""
    @State private var onlyEngine = ""
    @AppStorage("compareSort") private var sort = CompareEntry.Sort.newest

    private var leftSide: CompareSide { CompareSide(model: left, engine: leftEngine, context: leftContext == 0 ? nil : leftContext) }
    private var rightSide: CompareSide { CompareSide(model: rightModel, engine: rightEngine, context: rightContext == 0 ? nil : rightContext) }
    private var sides: [CompareSide] { [leftSide, rightSide] }
    private var ready: Bool { notReady == nil }
    /// What to choose before it can run.
    private var notReady: String? {
        if left.isEmpty || rightModel.isEmpty { return "Choose a model for each side." }
        for s in sides {
            guard let m = app.textModels.first(where: { $0.name == s.model }) else { return "\(ModelNames.title(name: s.model)) is no longer on this Mac." }
            if !s.engine.isEmpty, !m.engines.contains(s.engine) { return "\(app.compareEngine(s.engine, measures[s.key])) can’t run this model on this Mac now." }
        }
        return leftSide.key == rightSide.key ? "Both sides are the same. Change one side's engine or context." : nil
    }

    /// Pictures only: sides and requests to run as soon as it opens.
    var auto: (left: CompareSide, right: CompareSide, requests: Int)?

    var body: some View {
        HStack(spacing: 0) {
            savedList.frame(width: tight ? 236 : 276)
            Divider()
            comparison
                // Never taller or wider than the window: the answers scroll inside their columns.
                .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .top)
        }
        .onGeometryChange(for: Bool.self) { $0.size.width < 960 } action: { tight = $0 }
        .navigationTitle("Compare")
        .confirmationDialog("Delete this comparison?", isPresented: Binding { deleting != nil } set: { if !$0 { deleting = nil } }, presenting: deleting) { c in
            Button("Delete", role: .destructive) { delete(c) }
        } message: { _ in Text("It can’t be undone. Your models stay as they are.") }
        .onAppear {
            saved = SavedComparison.loadAll()
            if let auto {
                left = auto.left.model; leftEngine = auto.left.engine; right = Self.sameAsLeft; rightEngine = auto.right.engine; requests = max(1, auto.requests)
                if auto.requests == 99 { requests = 1; Task { try? await Task.sleep(for: .milliseconds(300)); runSuite() }; return }   // coding tests
                if let r = ProcessInfo.processInfo.environment["GHOSTSTATE_SNAPSHOT_REQUEST"].flatMap(Int.init) { Task { try? await Task.sleep(for: .seconds(2)); request = r - 1 } }
                if auto.requests == 0 { if let c = saved.first { selection = c.id; open(c) }
                    if ProcessInfo.processInfo.environment["GHOSTSTATE_SNAPSHOT_PICTURE"] != nil { downloadPicture(); downloadPicture() }
                    return
                }
                if auto.requests < 0 { requests = -auto.requests; kind = requests > 1 ? .several : .one; return }   // before a run
                Task { try? await Task.sleep(for: .milliseconds(300)); run() }
                return
            }
            guard left.isEmpty && right.isEmpty else { return }
            // Files only (Apple's built-in model has no size to weigh), smallest first: each runs alone.
            let files = app.textModels.filter { $0.sizeBytes > 0 }
            let fitting = files.filter { app.fit($0, context: 8192, options: LaunchOptions(contextTokens: 8192))?.verdict != .tooBig }
                .sorted { $0.sizeBytes < $1.sizeBytes }
            // What only Ghost State can show: one model on two engines. Else the two smallest that fit.
            if let m = fitting.first(where: { $0.engines.count >= 2 }) {
                left = m.name; leftEngine = m.engines[0]
                right = Self.sameAsLeft; rightEngine = m.engines[1]
                return
            }
            let rest = files.filter { m in !fitting.contains { $0.id == m.id } }.sorted { $0.sizeBytes < $1.sizeBytes }
            let names = (fitting + rest).map(\.name)   // fitting first; if only one fits, the next smallest
            left = names.first ?? ""
            right = names.dropFirst().first ?? ""
        }
        .onChange(of: selection) {
            guard let id = selection, id != currentID, let c = saved.first(where: { $0.id == id }) else { return }
            open(c)
        }
        .onChange(of: leftSide) { detachIfChanged() }
        .onChange(of: rightSide) { detachIfChanged() }
        // A model change resets its engine to one that can run it.
        .onChange(of: left) {
            guard !opened else { return }
            if !engines(for: left).contains(leftEngine) { leftEngine = "" }
            if right == Self.sameAsLeft { matchRight() }
        }
        .onChange(of: right) { if !opened { matchRight() } }
    }

    /// Keeps the right side's engine to one that can run its model, and another than the left's when both run the same one.
    private func matchRight() {
        let can = engines(for: rightModel)
        if !can.contains(rightEngine) { rightEngine = "" }
        guard right == Self.sameAsLeft, leftSide.key == rightSide.key else { return }
        let usual = app.textModels.first { $0.name == left }.flatMap { app.preferredEngine($0) }
        rightEngine = can.first { $0 != (leftEngine.isEmpty ? usual : leftEngine) } ?? ""
    }

    // MARK: saved comparisons

    private var savedList: some View {
        VStack(spacing: 0) {
            Button {
                stopAll()
                clear()
            } label: {
                Label("New Comparison", systemImage: "square.and.pencil").frame(maxWidth: .infinity)
            }
            .padding([.horizontal, .top], 12)
            let entries = saved.map(app.compareEntry)
            let models = Self.choices(entries.map(\.models)), engines = Self.choices(entries.map(\.engines))
            // One whose last comparison was deleted no longer filters.
            let model = models.contains { $0.0 == onlyModel } ? onlyModel : "", engine = engines.contains { $0.0 == onlyEngine } ? onlyEngine : ""
            let shown = CompareEntry.shown(entries, kind: only, model: model.isEmpty ? nil : model, engine: engine.isEmpty ? nil : engine, search: search, sort: sort)
            VStack(spacing: 6) {
                TextField("Search", text: $search).textFieldStyle(.roundedBorder)
                HStack(spacing: 6) {
                    Dropdown([(nil, "All types")] + [(CompareKind.one, "One request"), (.several, "Several at once"), (.tests, "Coding tests")].map { k, title in
                        (CompareKind?.some(k), "\(title) (\(entries.filter { $0.kind == k }.count))")
                    }, selection: $only)
                        .accessibilityLabel("Type")
                    Dropdown([(CompareEntry.Sort.newest, "Newest"), (.oldest, "Oldest"), (.model, "By model"), (.difference, "Biggest gap")], selection: $sort)
                        .accessibilityLabel("Sort by")
                }
                HStack(spacing: 6) {
                    Dropdown([("", "All models")] + models, selection: Binding { model } set: { onlyModel = $0 }).accessibilityLabel("Model")
                    Dropdown([("", "All engines")] + engines, selection: Binding { engine } set: { onlyEngine = $0 }).accessibilityLabel("Engine")
                }
            }
            .font(.callout)
            .padding(12)
            List(selection: $selection) {
                ForEach(shown) { e in
                    if let c = saved.first(where: { $0.id == e.id }) {
                        SavedRow(comparison: c, entry: e, verdict: app.compareVerdict(c)).tag(c.id)
                            .contextMenu {
                                Button("Delete…", role: .destructive) { deleting = c }
                            }
                    }
                }
            }
            .listStyle(.sidebar)
            .overlay {
                if shown.isEmpty {
                    Text(saved.isEmpty ? "Finished comparisons are saved here." : "No comparison matches.").font(.caption).foregroundStyle(Spectral.inkSecondary)
                        .multilineTextAlignment(.center).padding()
                }
            }
        }
    }

    /// Each name once, with how many comparisons it is in.
    private static func choices(_ lists: [[String]]) -> [(String, String)] {
        var count: [String: Int] = [:]
        for l in lists { for n in Set(l) { count[n, default: 0] += 1 } }
        return count.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }.map { ($0, "\($0) (\(count[$0] ?? 0))") }
    }

    private func open(_ c: SavedComparison) {
        stopAll()
        prompt = c.prompt
        currentID = c.id   // set first, so the model changes below keep it
        let s = c.sides ?? c.models.map { CompareSide(model: $0) }
        left = s.first?.model ?? ""; leftEngine = s.first?.engine ?? ""; leftContext = s.first?.context ?? 0
        right = s.dropFirst().first?.model ?? ""
        if right == left, !right.isEmpty { right = Self.sameAsLeft }
        rightEngine = s.dropFirst().first?.engine ?? ""; rightContext = s.dropFirst().first?.context ?? 0
        results = c.answers; request = 0; test = nil
        suite = c.suite
        measures = c.measures ?? [:]
        stages = [:]
        shown = measures.values.flatMap { $0.levels ?? [] }.map(\.requests).max() ?? 1
        kind = shown > 1 ? .several : results.isEmpty && !suite.isEmpty ? .tests : .one
        requests = shown
        stepUp = measures.values.compactMap(\.levels).allSatisfy { $0.count > 1 }
    }

    private func delete(_ c: SavedComparison) {
        c.delete()
        saved.removeAll { $0.id == c.id }
        if currentID == c.id { clear() }
    }

    /// Picking other models starts a new comparison rather than changing a saved one.
    /// A saved comparison is on screen as it was run, even if its engine or model has gone since.
    private var opened: Bool { currentID != nil && saved.first { $0.id == currentID }?.columns == sides }

    private func detachIfChanged() {
        guard let id = currentID, let c = saved.first(where: { $0.id == id }),
              (c.sides ?? c.models.map { CompareSide(model: $0) }) != sides else { return }
        clear()
    }

    private func clear() {
        currentID = nil; selection = nil; results = [:]; suite = [:]; measures = [:]; stages = [:]; shown = 1; request = 0; test = nil
    }

    /// Saves what is on screen: a new record, or the open one when the prompt and models match.
    private func save() {
        guard !results.isEmpty || !suite.isEmpty else { return }
        let models = [left, rightModel]
        // Every run is kept, so an engine can be compared with itself after an update.
        var record = SavedComparison(prompt: prompt, models: models, answers: [:], suite: [:], updated: Date())
        if !results.isEmpty { record.answers = results }
        if !suite.isEmpty { record.suite = suite }
        record.sides = sides
        if !measures.isEmpty { record.measures = measures }
        record.updated = Date()
        record.save()
        saved.insert(record, at: 0)
        currentID = record.id
        selection = record.id
    }

    private func stopAll() {
        task?.cancel(); task = nil
        suiteTask?.cancel(); suiteTask = nil
        running = nil
    }

    // MARK: the comparison

    private var busy: Bool { task != nil || suiteTask != nil }
    /// Nothing has been run: the page says what it will find out.
    private var before: Bool { !busy && results.isEmpty && suite.isEmpty }
    private var names: [String] { app.compareNames(sides, measures) }

    private var comparison: some View {
        let columns = columns
        return VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if !busy, let c = saved.first(where: { $0.id == currentID }) { savedBar(c) }
                    setup
                    headline
                    ForEach(untold) { warning($0) }
                    if before { starters }
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 200), spacing: 12)], spacing: 12) {
                        ForEach(CompareFigure.main(kind, columns, requests: shownRequests)) { CompareTile(figure: $0, names: columns.map(\.name), judged: !busy) }
                    }
                    if !before {
                        if kind == .one { answers }
                        charts(columns)
                        if kind == .several, measures.values.contains(where: { ($0.answers?.count ?? 0) > 1 }) { RequestChart(sides: columns, chosen: $request) }
                        if !suite.isEmpty { SuiteGrid(models: sides.map(\.key), names: columns.map(\.name), results: suite, running: suiteTask != nil ? running : nil, chosen: $test) }
                        if kind != .one, !results.isEmpty { answers }
                        if kind == .several, shown > 1, !busy { SentText(task: sent, index: min(request, shown - 1), count: shown) }
                    }
                }
                .padding(16)
            }
            Divider()
            footer.padding(.horizontal, 16).padding(.vertical, 12)
        }
        .onGeometryChange(for: Bool.self) { $0.size.width < 860 } action: { narrow = $0 }
        .task { if app.versions.isEmpty { await app.refreshVersions() } }
    }

    /// Before a run the figures are about what will be sent.
    private var shownRequests: Int { before && kind == .several ? requests : shown }

    private var setup: some View {
        let layout = narrow ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 0))
        return layout {
            column(selection: $left, engine: $leftEngine, context: $leftContext, side: leftSide, color: CompareColumn.colors[0])
            if !narrow { Text("vs").fontWeight(.semibold).foregroundStyle(Spectral.inkTertiary).frame(width: 34) }
            column(selection: $right, follows: true, engine: $rightEngine, context: $rightContext, side: rightSide, color: CompareColumn.colors[1])
        }
        .disabled(busy)
    }

    private func savedBar(_ c: SavedComparison) -> some View {
        let ran = zip(names, sides).compactMap { n, s in measures[s.key]?.version.map { v in s.model == left && leftSide.model == rightSide.model ? "\(n) \(v)" : "\(app.engineName(measures[s.key]?.engine ?? s.engine)) \(v)" } }
        return HStack(spacing: 8) {
            Text("Saved").font(.caption.weight(.semibold)).padding(.horizontal, 8).padding(.vertical, 2).background(Spectral.hairline, in: Capsule())
            Text(([c.updated.formatted(.dateTime.day().month().hour().minute())] + ran).joined(separator: "  ·  ")).font(.callout).foregroundStyle(Spectral.inkSecondary).lineLimit(1).truncationMode(.tail)
            Spacer(minLength: 4)
            Button("Run Again") { again() }.disabled(!ready)
            Button("Delete", role: .destructive) { deleting = c }
        }
    }

    private func again() { kind == .tests ? runSuite() : run() }

    // MARK: the sentence at the top

    private var headline: some View {
        HStack(alignment: .center, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                if busy {
                    Text(progress).font(.system(size: 22, weight: .semibold))
                    Text("Each side runs alone, one after the other, so each has the whole Mac.").foregroundStyle(Spectral.inkSecondary)
                } else if before {
                    Text(question).font(.system(size: 22, weight: .semibold))
                    Text(notReady ?? plan).foregroundStyle(notReady == nil ? Spectral.inkSecondary : Spectral.amber)
                } else if let verdict {
                    VerdictText(verdict: verdict)
                    if !verdict.note.isEmpty { Text(verdict.note).foregroundStyle(Spectral.inkSecondary) }
                } else {
                    Text("There’s no result to compare").font(.system(size: 22, weight: .semibold))
                    Text("One side didn’t finish. Its answer below says why, if it knows.").foregroundStyle(Spectral.inkSecondary)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if busy {
                Button("Stop", systemImage: "stop.fill") { stopAll() }.controlSize(.large)
            } else if before {
                Button(kind == .tests ? "Run Tests" : "Compare", systemImage: "play.fill") { again() }
                    .buttonStyle(.borderedProminent).controlSize(.large)
                    .disabled(!ready || (kind != .tests && prompt.isEmpty))
            } else if verdict != nil {
                Button(pictureSaved ? "In Downloads" : "Download", systemImage: pictureSaved ? "checkmark" : "arrow.down.to.line") { downloadPicture() }
                    .help("Saves the result as a picture in your Downloads folder, to post or send")
            }
        }
        .glassCard(cornerRadius: Spectral.Radius.inner, padding: 16)
    }

    private var verdict: CompareVerdict? { app.compareVerdict(sides, answers: results, suite: suite, measures: measures) }

    private var question: String {
        switch kind {
        case .one: "Which answers faster?"
        case .several: "Which copes better with \(requests) requests at once?"
        case .tests: "Which writes code that works?"
        }
    }

    private var plan: String {
        let how = switch kind {
        case .one: "Each side answers your prompt alone, one after the other."
        case .several where stepUp && requests > 2: "Each side runs alone, with \(LoadTest.steps(to: requests).dropLast().map(String.init).joined(separator: ", ")) and then \(requests) requests."
        case .several: "Each side runs alone, with \(requests) requests sent together."
        case .tests: "\(CodingSuite.tasks.count) small Python tasks each. The code they write is run and checked, with no network."
        }
        // Whether they fit, when that is known for both.
        let fits = zip(sides, names).compactMap { s, n -> (String, FitEstimate.Verdict)? in
            let options = LaunchOptions(contextTokens: s.context ?? 8192)
            guard let m = app.textModels.first(where: { $0.name == s.model }), let f = app.fit(m, context: s.context ?? 8192, options: options) else { return nil }
            return (n, f.verdict)
        }
        if let big = fits.first(where: { $0.1 == .tooBig }) { return how + " \(big.0) may not fit in this Mac’s memory." }
        return fits.count == 2 && fits.allSatisfy { $0.1 == .fits } ? how + " Both fit in this Mac’s memory." : how
    }

    private var progress: String {
        guard let i = sides.firstIndex(where: { $0.key == running }) else { return "Starting…" }
        let name = names[i], key = sides[i].key
        if kind == .tests {
            let done = suite[key]?.count
            return done.map { "\(name) is on test \(min($0 + 1, CodingSuite.tasks.count)) of \(CodingSuite.tasks.count)" } ?? "\(name) is starting"
        }
        guard results[key] != nil else { return "\(name) is starting" }
        let n = stages[key]?.count ?? 1
        return n > 1 ? "\(name) is answering \(n) at once" : "\(name) is answering"
    }

    private func downloadPicture() {
        guard let verdict, let png = picture(verdict).png() else { return }
        let what = kind == .several ? ", \(shown) at once" : kind == .tests ? ", coding tests" : ""
        let name = (names.joined(separator: " vs ") + what).replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        if let folder = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first {
            // Never over an earlier one.
            var to = folder.appendingPathComponent(name + ".png"), n = 2
            while FileManager.default.fileExists(atPath: to.path) { to = folder.appendingPathComponent("\(name) \(n).png"); n += 1 }
            if (try? png.write(to: to, options: .withoutOverwriting)) != nil {
                pictureSaved = true
                Task { try? await Task.sleep(for: .seconds(2.5)); pictureSaved = false }
                return
            }
        }
        // Downloads can't be written to: ask where instead.
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]; panel.nameFieldStringValue = name + ".png"
        guard panel.runModal() == .OK, let to = panel.url else { return }
        do { try png.write(to: to, options: .atomic) } catch { NSAlert(error: error).runModal() }
    }

    private func picture(_ v: CompareVerdict) -> ComparePicture {
        ComparePicture(verdict: v, subject: app.compareSubject(sides, measures), machine: Self.machine, kind: kind, sides: columns, requests: shown)
    }

    /// "Apple M5 Max, 36 GB".
    static let machine: String = {
        var size = 0
        sysctlbyname("machdep.cpu.brand_string", nil, &size, nil, 0)
        guard size > 1 else { return "" }
        var raw = [UInt8](repeating: 0, count: size)
        sysctlbyname("machdep.cpu.brand_string", &raw, &size, nil, 0)
        return String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self) + ", \(ProcessInfo.processInfo.physicalMemory >> 30) GB"
    }()

    // MARK: before a run

    private var starters: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("Start from").fontWeight(.semibold)
            let layout = narrow ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 12))
            layout {
                starter(.one, "One question", "See both answers side by side")
                starter(.several, "Several at once", "For agents working at the same time")
                starter(.tests, "Coding tests", "Small Python tasks, checked for you")
            }
            HStack(spacing: 4) {
                Text("What you’ll see").fontWeight(.semibold)
                Text("· fills in while it runs").foregroundStyle(Spectral.inkTertiary)
            }
            .padding(.top, 8)
        }
    }

    private func starter(_ k: CompareKind, _ title: String, _ detail: String) -> some View {
        Button {
            kind = k
            requests = k == .several ? max(requests, 2) == 2 ? 8 : requests : 1
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).fontWeight(.semibold)
                Text(detail).font(.callout).foregroundStyle(Spectral.inkSecondary)
            }
            .glassCard(cornerRadius: Spectral.Radius.inner, padding: 13)
            .overlay(RoundedRectangle(cornerRadius: Spectral.Radius.inner, style: .continuous).strokeBorder(kind == k ? Spectral.cobalt : .clear, lineWidth: 2))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(kind == k ? .isSelected : [])
    }

    // MARK: results

    private func charts(_ columns: [CompareColumn]) -> some View {
        let layout = narrow ? AnyLayout(VStackLayout(spacing: 12)) : AnyLayout(HStackLayout(alignment: .top, spacing: 12))
        return layout {
            if let c = CompareCharts.steps(columns) { chart(c) }
            if kind != .tests { chart(CompareCharts.trail(columns)) }
            CompareDetails(kind: kind, sides: columns, requests: shown, judged: !busy, queueSaid: !busy && verdict?.note.contains("at a time") == true)
                .glassCard(cornerRadius: Spectral.Radius.inner, padding: 14)
                .frame(maxWidth: narrow || kind == .tests ? .infinity : 390)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func chart(_ c: DotChart) -> some View {
        c.frame(minHeight: 230, maxHeight: .infinity).glassCard(cornerRadius: Spectral.Radius.inner, padding: 14)
    }

    private var answers: some View {
        let layout = narrow ? AnyLayout(VStackLayout(spacing: 12)) : AnyLayout(HStackLayout(alignment: .top, spacing: 12))
        return layout {
            ForEach(0..<2, id: \.self) { i in answer(sides[i], name: names[i], color: CompareColumn.colors[i]) }
        }
    }

    /// The task as it was sent: the box below may have been changed since.
    private var sent: String { saved.first { $0.id == currentID }?.prompt ?? prompt }

    private func about(_ side: CompareSide) -> String {
        guard let a = measures[side.key]?.answers, a.indices.contains(request) else { return "the first request’s answer, kept to \(LoadTest.answerTokens) tokens" }
        let when = [a[request].wait.map { "waited " + CompareFigure.seconds($0) }, a[request].seconds.map { "done at " + CompareFigure.seconds($0) }].compactMap { $0 }
        return (["request \(request + 1)"] + when).joined(separator: ", ")
    }

    /// The answer to the request being looked at; the first one's until they have all been kept.
    private func turn(_ side: CompareSide) -> ChatTurn? {
        guard request > 0, let a = measures[side.key]?.answers, a.indices.contains(request) else { return results[side.key] }
        let r = a[request]
        var t = ChatTurn(role: "assistant", text: r.text, thinking: r.thinking, error: r.error)
        if let s = r.seconds, r.error == nil {
            t.stats = RouterChat.Stats(seconds: s)
            t.stats?.timeToFirstToken = r.wait; t.stats?.tokensPerSecond = r.tokensPerSecond; t.stats?.completionTokens = r.tokens
        }
        return t
    }

    private func answer(_ side: CompareSide, name: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 7) {
                Circle().fill(color).frame(width: 9, height: 9)
                Text(name).fontWeight(.semibold).lineLimit(1).truncationMode(.middle)
                if kind == .several { Text(about(side)).font(.caption).foregroundStyle(Spectral.inkTertiary).lineLimit(1) }
            }
            if let r = turn(side) {
                TurnView(turn: r)
                if kind == .several, r.text.isEmpty, !r.thinking.isEmpty, r.stats != nil {
                    Text("It was still thinking when it reached \(LoadTest.answerTokens) tokens. Open its thinking to read what it wrote.").font(.caption).foregroundStyle(Spectral.inkTertiary)
                }
            }
            else if running == side.key { HStack { ProgressView().controlSize(.small); Text("Starting…").foregroundStyle(Spectral.inkSecondary) } }
            else { Text(busy ? "Waiting its turn." : "No answer.").foregroundStyle(Spectral.inkTertiary) }
        }
        .frame(maxWidth: .infinity, minHeight: 90, alignment: .topLeading)
        .glassCard(cornerRadius: Spectral.Radius.inner, padding: 14)
    }

    /// Engines that can run a model, by id.
    private func engines(for model: String) -> [String] {
        app.textModels.first { $0.name == model }?.engines ?? []
    }

    private func column(selection: Binding<String>, follows: Bool = false, engine: Binding<String>, context: Binding<Int>, side: CompareSide, color: Color) -> some View {
        let named = app.textModels.first { $0.name == left }.map(ModelNames.line) ?? left
        let same: [Dropdown<String>.Option] = !follows || left.isEmpty ? [] : [.init(value: Self.sameAsLeft, title: "Same model as the left  ·  \(named)", dividerAfter: true, symbol: "equal.circle", tint: .secondaryLabelColor)]
        let gone = selection.wrappedValue != Self.sameAsLeft && !selection.wrappedValue.isEmpty && !app.textModels.contains { $0.name == selection.wrappedValue }
        let goneEngine = side.engine.isEmpty || engines(for: side.model).contains(side.engine) ? [] : [(side.engine, "\(app.compareEngine(side.engine, measures[side.key])) (not available)")]
        let lost: [Dropdown<String>.Option] = gone ? [.init(value: selection.wrappedValue, title: "\(selection.wrappedValue) (no longer on this Mac)")] : []
        return VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 7) {
                Circle().fill(color).frame(width: 10, height: 10).accessibilityHidden(true)
                Dropdown(same + app.modelPickerOptions(showFormat: true) + lost, selection: selection, placeholder: "Choose a model")
            }
            // The same model can be raced against itself on another engine or context.
            HStack(spacing: 7) {
                Dropdown([("", "Any engine")] + engines(for: side.model).map { ($0, app.engineName($0)) } + goneEngine, selection: engine, compact: true)
                    .help("The engine. “Any engine” lets Ghost State pick, as it does for your tools.")
                Dropdown([(0, "Default context")] + [8192, 16384, 32768, 65536, 131072].map { ($0, "\($0 / 1024)K context") }, selection: context, compact: true)
            }
            .padding(.leading, 17)
        }
        .glassCard(cornerRadius: Spectral.Radius.inner, padding: 11)
        .overlay(alignment: .top) { UnevenRoundedRectangle(topLeadingRadius: 3, topTrailingRadius: 3).fill(color).frame(height: 3).padding(.horizontal, 14) }
    }

    /// Starts a side's model on its engine and context, and notes how long that took. Returns the
    /// engine it runs on, or nil (with the reason in `results`) when it could not start.
    private func prepare(_ side: CompareSide, requests: Int = 1) async -> String? {
        guard let model = app.textModels.first(where: { $0.name == side.model }) else {
            results[side.key] = ChatTurn(role: "assistant", text: "", error: "\(side.model) is no longer on this Mac.")
            return nil
        }
        guard let engine = side.engine.isEmpty ? app.preferredEngine(model) : side.engine else {
            results[side.key] = ChatTurn(role: "assistant", text: "", error: "No installed engine can run \(ModelNames.title(model)).")
            return nil
        }
        let context = side.context ?? app.router.routerModelContext?[model.id] ?? app.router.routerContextTokens ?? 32768
        var options = LaunchOptions(contextTokens: context)
        if requests > 1 {
            options.parallel = requests
            // Most engines share one memory of the conversation between all the requests; the person's own are given what was chosen.
            if app.engines.first(where: { $0.id == engine })?.custom == nil, side.context == nil { options.contextTokens = max(context, requests * LoadTest.tokensEach) }
        }
        do {
            let seconds = try await app.startAndWait(model, on: engine, options: options)
            measures[side.key] = CompareMeasure(engine: engine, engineName: app.engineName(engine), loadSeconds: app.engines.first { $0.id == engine }?.isTheirs == true ? nil : seconds,   // a server was loaded already
                                                version: app.engines.first { $0.id == engine }?.custom?.release ?? app.version(engine)?.installed)
            return engine
        } catch is CancellationError {
            return nil
        } catch {
            results[side.key] = ChatTurn(role: "assistant", text: "", error: error.localizedDescription)
            return nil
        }
    }

    private func runSuite() {
        suite = [:]; measures = [:]; results = [:]; stages = [:]; shown = 1; currentID = nil; selection = nil
        kind = .tests; test = nil
        let sides = sides, port = app.routerPort
        suiteTask = Task {
            for side in sides {
                if Task.isCancelled { break }
                running = side.key
                guard let engine = await prepare(side) else { continue }
                suite[side.key] = []
                let key = side.key
                _ = await CodingSuite.run(model: side.model, port: port) { r in
                    Task { @MainActor in suite[key, default: []].append(r) }
                }
                if let memory = await app.engineMemory(engine) { measures[key]?.memoryBytes = memory; measures[key]?.peakBytes = memory }
            }
            let finished = !Task.isCancelled
            running = nil
            suiteTask = nil
            if finished {
                try? await Task.sleep(for: .milliseconds(200))   // let the last result land
                save()
            }
        }
    }

    /// Asks each side in turn, following it as it answers.
    private func run() {
        results = [:]; measures = [:]; stages = [:]; request = 0
        suite = [:]; currentID = nil; selection = nil
        kind = requests > 1 ? .several : .one
        let sides = sides, text = prompt, port = app.routerPort
        let rounds = requests == 1 ? [1] : stepUp ? LoadTest.steps(to: requests) : [requests]
        shown = rounds[0]
        task = Task {
            for side in sides {
                if Task.isCancelled { break }
                running = side.key
                // Start this side's exact setup first: the router then answers on it.
                guard let engine = await prepare(side, requests: requests) else { continue }
                let strained = app.state.map { $0.system.pressure != .normal } ?? false
                for n in rounds {
                    if Task.isCancelled { break }
                    if n > 1, !strained, app.state?.system.pressure == .warning || app.state?.system.pressure == .critical {
                        var l = LoadLevel(requests: n); l.problem = "Stopped before \(n) at once: this Mac is running short of memory."
                        measures[side.key]?.levels?.append(l)
                        break
                    }
                    await round(n, side: side, engine: engine, text: text, port: port)
                }
            }
            let finished = !Task.isCancelled
            running = nil
            task = nil
            if finished { save() }
        }
    }

    /// One round: `n` requests sent together, drawn while they are answered.
    private func round(_ n: Int, side: CompareSide, engine: String, text: String, port: Int) async {
        let key = side.key, meter = LoadMeter(requests: n), several = requests > 1
        shown = max(shown, n)
        results[key] = ChatTurn(role: "assistant", text: "")
        measures[key]?.trail = []
        let work = Task { await LoadTest.round(model: side.model, prompts: LoadTest.prompts(text, requests: n, shared: several), maxTokens: several ? LoadTest.answerTokens : nil, port: port, client: "Ghost State Compare", meter: meter) }
        let ended = LockedBox(false)
        Task { _ = await work.value; ended.set(true) }
        var counts = [0], stopped: String?, ticks = 0, peak: UInt64 = 0
        while !ended.get() {
            try? await Task.sleep(for: .milliseconds(250))
            if Task.isCancelled { work.cancel(); _ = await work.value; return }
            ticks += 1
            show(meter.now, key)
            if ticks % 2 == 0 {
                counts.append(meter.now.pieces)
                // Over the last second, so one late piece doesn't make it jump.
                let back = max(0, counts.count - 3)
                measures[key]?.trail?.append(Double(counts[counts.count - 1] - counts[back]) / (Double(counts.count - 1 - back) * CompareMeasure.trailStep))
                if let now = app.engines.first(where: { $0.id == engine })?.footprintBytes { peak = max(peak, now); measures[key]?.memoryBytes = now }
            }
            if n > 1, stopped == nil, app.state?.system.pressure == .critical {
                stopped = "Stopped at \(n) at once: this Mac ran short of memory."
                work.cancel()
            }
        }
        var level = await work.value
        let end = meter.now
        show(end, key)
        results[key]?.stats = end.stats
        // Several are kept short on purpose.
        if several { results[key]?.stats?.stoppedAtLimit = nil }
        results[key]?.error = end.error
        // Pieces are about a token each; now the real count is known.
        if end.pieces > 0, level.tokens > 0 {
            let k = Double(level.tokens) / Double(end.pieces)
            measures[key]?.trail = measures[key]?.trail?.map { $0 * k }
        }
        // Memory once it has answered, so the context it filled is counted.
        let memory = await app.engineMemory(engine)
        if let memory { measures[key]?.memoryBytes = memory; peak = max(peak, memory) }
        peak = max(peak, measures[key]?.peakBytes ?? 0)
        measures[key]?.peakBytes = peak > 0 ? peak : nil   // nothing is measured of a server the person runs
        if several {
            level.memoryBytes = memory
            if let stopped { level.problem = stopped }
            measures[key]?.levels = (measures[key]?.levels ?? []) + [level]
        }
    }

    private func show(_ s: LoadMeter.Snapshot, _ key: String) {
        if s.answers.count > 1 { measures[key]?.answers = s.answers }
        if stages[key] != s.stages { stages[key] = s.stages }
        guard results[key]?.text != s.text || results[key]?.thinking != s.thinking else { return }
        results[key]?.text = s.text
        results[key]?.thinking = s.thinking
    }

    private var columns: [CompareColumn] {
        zip(sides, names).map { side, name in
            let m = measures[side.key], r = results[side.key], st = stages[side.key] ?? [], tests = suite[side.key]
            let state: String
            if running == side.key {
                state = kind == .tests ? tests == nil ? "Starting…" : "Test \(min((tests?.count ?? 0) + 1, CodingSuite.tasks.count))"
                    : r == nil ? "Starting…" : st.allSatisfy { $0 == .waiting } ? "Reading the prompt…" : r?.text.isEmpty == true && r?.thinking.isEmpty == false ? "Thinking…" : "Answering…"
            } else if r?.error != nil { state = "Failed" }
            else if r?.stats?.stoppedAtLimit == true { state = "Cut off at its limit" }
            else if r?.stats != nil || m?.levels != nil || tests != nil { state = "Finished" }
            else { state = busy ? "Waiting its turn" : "Not run" }
            return CompareColumn(name: name, measure: m, stats: r?.stats, stages: st, tests: kind == .tests ? tests : nil, state: state)
        }
    }

    /// Engines of the person's own that will keep some requests waiting, or may.
    private var untold: [CustomEngine] {
        guard requests > 1, kind != .tests, !busy else { return [] }
        var seen: Set<String> = []
        return sides.compactMap { s in
            let id = s.engine.isEmpty ? app.textModels.first { $0.name == s.model }.flatMap { app.preferredEngine($0) } : s.engine
            return app.engines.first { $0.id == id }?.custom
        }
        .filter { !$0.isServer && !$0.toldRequests && ($0.requestLimit ?? 0) < requests && seen.insert($0.id).inserted }
    }

    private func warning(_ e: CustomEngine) -> some View {
        let fixed = e.tellingRequests(flag: requestFlags[e.id])
        let isRunning = app.engines.first { $0.id == e.id }?.run != nil
        return HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Spectral.amber).accessibilityHidden(true)
            Text(e.requestLimit.map { "\(e.name) is set to \($0) at a time, so the other \(requests - $0) will wait." }
                 ?? "\(e.name) isn't told how many requests to expect, so some may wait.")
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if let fixed {
                Button(fixing == e.id ? "Fixing…" : isRunning ? "Stop It and Fix" : "Fix") { fix(fixed, stop: isRunning) }
                    .disabled(fixing != nil)
                    .help("Changes its start options to: \(fixed.arguments)")
            } else {
                Text("If it has an option for that, add it to its start options with {requests}.").foregroundStyle(Spectral.inkSecondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .font(.callout)
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(Spectral.amber.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
        .disabled(busy)
        .task(id: e.program) {
            guard e.requestLimit == nil, requestFlags[e.id] == nil else { return }
            let program = e.program
            requestFlags[e.id] = await Task.detached { EngineHints.requestFlag(program: program) }.value
        }
    }

    private func fix(_ e: CustomEngine, stop: Bool) {
        fixing = e.id
        Task {
            if stop { await app.stopAndWait(e.id) }
            _ = await app.saveEngine(e)
            fixing = nil
        }
    }

    /// What to send, always in the same place.
    private var footer: some View {
        VStack(alignment: .leading, spacing: 8) {
            FlowRow(spacing: 12) {
                HStack(spacing: 6) {
                    Text("Requests at once").help("How many copies of the question are sent together. They share a long opening and end differently, like agents working on one project; each answer stops at \(LoadTest.answerTokens) tokens, so both engines do the same work.")
                    TextField("Requests at once", value: Binding { requests } set: { requests = min(max(1, $0), LoadTest.most) }, format: .number)
                        .textFieldStyle(.roundedBorder).multilineTextAlignment(.trailing).frame(width: 46)
                    Stepper("Requests at once", value: $requests, in: 1...LoadTest.most).labelsHidden()
                }
                Toggle(requests > 1 ? "Step up to it: \(LoadTest.steps(to: requests).map(String.init).joined(separator: ", "))" : "Step up to it", isOn: $stepUp)
                    .toggleStyle(.checkbox).disabled(requests == 1).frame(height: 24)
                    .help("Tries fewer first, and charts how each engine copes as more arrive.")
                if !before, let why = notReady { Text(why).foregroundStyle(Spectral.amber).frame(height: 24) }
            }
            .font(.callout)
            HStack(alignment: .bottom, spacing: 8) {
                TextField("Ask both the same thing", text: $prompt, axis: .vertical)
                    .lineLimit(1...6)
                    .textFieldStyle(.roundedBorder)
                // Until something has run, the button is up beside the question.
                if !before {
                    Button("Coding Tests", systemImage: "checklist") { runSuite() }
                        .disabled(!ready || busy)
                        .help("\(CodingSuite.tasks.count) small Python tasks for each model; their code is checked in a sandbox (no network, no writes outside a scratch folder)")
                    Button("Compare", systemImage: "play.fill", action: run)
                        .help("Starts each side with its engine and context and asks it, one after the other, so each has the whole Mac.")
                        .buttonStyle(.borderedProminent)
                        .disabled(!ready || prompt.isEmpty || busy)
                }
            }
        }
        .disabled(busy)
        .onChange(of: requests) { if before { kind = requests > 1 ? .several : kind == .several ? .one : kind } }
    }
}
