import GhostCore
import SwiftUI

/// Find GGUF models on Hugging Face. Opens on what is trending (filtered to what fits this Mac),
/// searches with sort and filters, shows a model card with the recommended quantization, and
/// queues downloads.
struct DiscoverView: View {
    @Environment(AppModel.self) private var app
    @State private var query = ""
    @FocusState private var searchFocused: Bool
    @State private var sort: HubSort = .trending
    /// How many of each format to ask Hugging Face for; Load More raises it (its limit is 1,000 at a time).
    @State private var wanted = 100
    @State private var mayHaveMore = false
    @State private var loadingMore = false
    @State private var results: [HubModel] = []
    /// Repositories in other formats, shown apart (Ghost State cannot run them) so a search never just comes up empty.
    @State private var others: [HubModel] = []
    @State private var trending: [HubModel] = []
    /// Read-aloud and transcription models (MLX), for the starting rows.
    @State private var audio: [HubModel] = []
    @State private var searching = false
    @State private var selected: String?
    @AppStorage("discoverFitsOnly") private var fitsOnly = true
    /// Which formats to look for: "both" (default), "gguf" or "mlx". MLX is usually fastest on Apple silicon.
    @AppStorage("discoverFormat") private var format = "both"
    @State private var size: SizeFilter = .any
    @State private var download: DownloadFilter = .any
    @State private var capabilities: Set<HubFacts.Capability> = []
    @State private var publisher = ""
    /// Show results as a sortable table (with "Runs on", likes, dates…) instead of the compact list.
    /// The "Add by URL" field under the bar, and what went wrong with the last link, if anything.
    @State private var showAddURL = false
    @State private var addURL = ""
    @State private var addURLProblem: String?
    @State private var addingURL = false
    /// "" any engine, "installed" one that is installed, or an engine's id.
    @State private var engine = ""
    /// The Liked filter's own order (nil: newest like first), how many to read up, and whether only what fits is listed.
    @State private var likedSort: HubSort?
    @State private var likedWanted = 100
    @State private var likedFitsOnly = false
    /// A copy opened from a liked model's card: read in the panel, so the list of likes stays put.
    @State private var opened: HubModel?
    private var likedOn: Bool { app.liked.on }
    private var fits: Bool { likedOn ? likedFitsOnly : fitsOnly }
    private func setFits(_ on: Bool) { if likedOn { likedFitsOnly = on } else { fitsOnly = on } }

    enum SizeFilter: String, CaseIterable, Identifiable {
        case any = "Any size", small = "Under 8B", medium = "8–20B", large = "20–40B", huge = "Over 40B"
        var id: String { rawValue }
        func contains(_ b: Double?) -> Bool {
            guard let b else { return self == .any }
            switch self {
            case .any: return true
            case .small: return b < 8
            case .medium: return b >= 8 && b < 20
            case .large: return b >= 20 && b <= 40
            case .huge: return b > 40
            }
        }
    }

    /// How much the download takes (unknown sizes only pass "any").
    enum DownloadFilter: String, CaseIterable, Identifiable {
        case any = "Any download size", small = "Under 5 GB", medium = "5–15 GB", large = "15–30 GB", huge = "Over 30 GB"
        var id: String { rawValue }
        func contains(_ bytes: Int64?) -> Bool {
            guard let bytes else { return self == .any }
            let gb = Double(bytes) / 1e9
            switch self {
            case .any: return true
            case .small: return gb < 5
            case .medium: return gb >= 5 && gb < 15
            case .large: return gb >= 15 && gb <= 30
            case .huge: return gb > 30
            }
        }
    }

    private var memoryBytes: UInt64 { UInt64(app.totalMemoryGB * 1_073_741_824) }
    private var isBrowsing: Bool { query.trimmingCharacters(in: .whitespaces).isEmpty }

    private func passes(_ m: HubModel) -> Bool {
        let f = m.facts
        // The one open in the panel stays listed even once it turns out too big, so it does not vanish while read.
        if likedOn, format != "both", m.hubFormat?.rawValue != format { return false }
        if fits, m.id != selected, app.likelyFits(m, memoryBytes: memoryBytes) == false { return false }
        if !size.contains(f.billions) { return false }
        if !download.contains(app.downloadBytes(m)) { return false }
        if !capabilities.isSubset(of: Set(f.capabilities)) { return false }
        if !publisher.isEmpty, f.publisher != publisher { return false }
        if !engine.isEmpty {
            let runs = app.adapters.contains { a in
                app.runs(a, m) && (engine == "installed" ? app.engines.first { $0.id == a.id }?.installed == true : a.id == engine)
            }
            if !runs { return false }
        }
        return true
    }

    private func isUnrunnable(_ m: HubModel) -> Bool { if case .no = m.runnable { return true }; return false }

    /// Every app recipe, as a row (its Hugging Face repository), so apps can be found without searching.
    private var appModels: [HubModel] {
        AppRecipes.all().map { r in trending.first { $0.id == r.huggingFace } ?? HubModel(id: r.huggingFace, pipelineTag: nil, tags: []) }
    }

    /// Recipes whose name, description or repository matches every word typed.
    private func matchingApps(_ q: String) -> [HubModel] {
        let words = q.lowercased().split(separator: " ")
        return AppRecipes.all().filter { r in
            let hay = (r.name + " " + r.summary + " " + r.huggingFace + " " + r.kind.label).lowercased()
            return !words.isEmpty && words.allSatisfy { hay.contains($0) }
        }.map { HubModel(id: $0.huggingFace) }
    }

    private var listed: [HubModel] { likedOn ? app.liked.models : isBrowsing ? trending : results }
    private var shown: [HubModel] { listed.filter(passes) }
    /// The publishers worth filtering by: the ten with the most downloads among these results, leaving
    /// out one-off uploaders (one model, few downloads). The chosen one stays listed.
    private var publishers: [String] {
        var totals: [String: (count: Int, downloads: Int)] = [:]
        for m in listed {
            let p = m.facts.publisher
            totals[p, default: (0, 0)].count += 1
            totals[p, default: (0, 0)].downloads += m.downloads ?? 0
        }
        var top = totals.filter { $0.value.count >= 2 || $0.value.downloads >= 10_000 }
            .sorted { $0.value.downloads > $1.value.downloads }.prefix(10).map(\.key)
        if !publisher.isEmpty, !top.contains(publisher) { top.append(publisher) }
        return top
    }

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                searchBar
                filters
                Divider().opacity(0.5)
                // One view of the results: the table (it sorts by any column). What Ghost State can't run is
                // listed too, dimmed ("Nothing here runs it").
                if likedOn, app.liked.user == nil {
                    LikedWho { loadLiked() }
                } else if likedOn {
                    DiscoverTable(models: shown, selection: $selected, memoryBytes: memoryBytes, sort: $likedSort, showsLikes: true).id("liked")
                        .overlay { if shown.isEmpty { likedEmpty } }
                    likedBar
                } else {
                    DiscoverTable(models: shown + others.filter { o in !shown.contains { $0.id == o.id } }, selection: $selected, memoryBytes: memoryBytes,
                                  sort: Binding(get: { sort }, set: { if let s = $0 { sort = s } }))
                        .overlay { if shown.isEmpty && others.isEmpty && !searching { Text("No results match these filters").foregroundStyle(.secondary) } }
                    countBar
                }
                DownloadQueue()
            }
            .frame(minWidth: 400, idealWidth: 760, maxWidth: .infinity)
            Divider()
            Group {
                if likedOn, let opened {
                    VStack(alignment: .leading, spacing: 0) {
                        Button { self.opened = nil } label: { Label("Back to " + (selected?.split(separator: "/").last.map(String.init) ?? "Liked"), systemImage: "chevron.left").lineLimit(1) }
                            .buttonStyle(.plain).font(.callout).foregroundStyle(Spectral.cobalt).padding(.horizontal, 20).padding(.top, 14)
                        ModelCard(model: opened).id(opened.id)
                    }
                } else if let repo = selected, let model = ((likedOn ? app.liked.models : []) + results + others + trending + audio + appModels).first(where: { $0.id == repo }) {
                    ModelCard(model: model, onOpen: { m in
                        if likedOn { opened = m } else { query = m.id; Task { await search() } }
                    }, onShowAll: { name in app.liked.on = false; query = name }).id(repo)
                } else {
                    EmptyState(title: "Choose a model", systemImage: "square.and.arrow.down",
                               message: "Pick one on the left to see its sizes, what fits this Mac, and what it is for.")
                }
            }
            .frame(minWidth: 320, idealWidth: 360, maxWidth: 380, maxHeight: .infinity)
        }
        .navigationTitle("Discover")
        .task { if trending.isEmpty { await loadTrending() } }
        .task {
            await app.liked.findUser()
            if likedOn { await readLiked() } else { await app.liked.load(limit: 0, client: app.client) }   // which rows get a heart
        }
        .onChange(of: selected) { opened = nil }
        .task(id: (listed + others).map(\.id)) { await app.readSizes(of: listed + others) }
        .task(id: app.discoverRequest?.repo ?? app.discoverRequest?.query) { await followLink() }
        // Search as you type: after a short pause, so each keystroke doesn't send a request.
        // A new keystroke cancels the wait; Enter searches at once.
        .task(id: query) {
            wanted = 100
            let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
            if likedOn {
                guard app.liked.checkedAt != nil else { return }   // the first read is on its way
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled else { return }
                likedWanted = 100
                await readLiked()
                return
            }
            guard !q.isEmpty else { results = []; others = []; return }
            try? await Task.sleep(for: .milliseconds(q.count < 3 ? 700 : 350))
            guard !Task.isCancelled else { return }
            await search()
        }
        .onChange(of: sort) { wanted = 100; Task { if isBrowsing { await loadTrending() } else { await search() } } }
        .onChange(of: format) { wanted = 100; if likedOn { return }; Task { if isBrowsing { await loadTrending() } else { await search() } } }
    }

    // MARK: search and filters

    private var searchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField(likedOn ? "Search your likes" : "Search Hugging Face", text: $query)
                .focused($searchFocused)
                .textFieldStyle(.plain)
                .onSubmit { if !likedOn { Task { await search() } } }
                .background(Button("") { searchFocused = true }.keyboardShortcut("f").opacity(0).accessibilityHidden(true))
            if searching || (likedOn && app.liked.loading) { ProgressView().controlSize(.small) }
            if !query.isEmpty {
                Button { query = ""; results = []; others = [] } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).foregroundStyle(.secondary).help("Clear the search")
            }
        }
        .padding(10)
        .background(Spectral.inset, in: RoundedRectangle(cornerRadius: Spectral.Radius.control, style: .continuous))
        .padding(.horizontal, Spectral.pageInset).padding(.top, 12)
    }

    /// Sort, Filters, Liked and Add by URL on one line; `tight` for a small window.
    private func controls(tight: Bool) -> some View {
        HStack(spacing: 6) {
            if likedOn {
                Dropdown([(HubSort?.none, "Recently liked")] + [HubSort.updated, .created, .downloads, .likes].map { (Optional($0), $0.title) }, selection: $likedSort, compact: true)
                    .help("How your likes are ordered")
            } else {
                Dropdown(HubSort.allCases.map { ($0, $0.title) }, selection: $sort, compact: true)
                    .help("How results are ordered")
            }
            MenuButton(title: "Filters", systemImage: "line.3.horizontal.decrease", badge: activeFilters.count) { filterMenu }
                .help("Format, size, what it does, publisher, and whether it fits this Mac")
            likedButton(count: !tight)
            Spacer(minLength: 0)
            if activeFilters.count > 1 {
                Button("Clear") { clearFilters() }.buttonStyle(.plain).font(.callout).foregroundStyle(Spectral.cobalt)
            }
            Button { withAnimation(Spectral.quick) { showAddURL.toggle(); addURLProblem = nil } } label: {
                if tight { Image(systemName: "link").accessibilityLabel("Add by URL") } else { Label("Add by URL", systemImage: "link") }
            }
            .controlSize(.small)
            .help("Open a model from its Hugging Face link")
        }
    }

    /// Sort and Filters, each one menu; the filters that are on show below as chips, each removable.
    private var filters: some View {
        VStack(alignment: .leading, spacing: 8) {
            ViewThatFits(in: .horizontal) {
                controls(tight: false)
                controls(tight: true)
            }
            if showAddURL { addByURL }
            if !activeFilters.isEmpty {
                FlowRow(spacing: 6) {
                    ForEach(activeFilters, id: \.title) { f in
                        Button(action: f.remove) {
                            HStack(spacing: 4) {
                                Text(f.title).lineLimit(1)
                                Image(systemName: "xmark").font(.caption2.weight(.bold)).foregroundStyle(Spectral.inkTertiary)
                            }
                            .font(.caption)
                            .padding(.horizontal, 8).padding(.vertical, 3)
                            .background(Capsule().fill(Spectral.cobalt.opacity(0.14)))
                            .overlay(Capsule().strokeBorder(Spectral.cobalt.opacity(0.4)))
                            .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .help("Remove this filter")
                    }
                }
            }
        }
        .padding(.horizontal, Spectral.pageInset).padding(.vertical, 12)
    }

    private struct ActiveFilter { var title: String; var remove: () -> Void }

    /// The filters that narrow the results (format "GGUF and MLX", any size and any publisher are the defaults).
    private var activeFilters: [ActiveFilter] {
        var a: [ActiveFilter] = []
        if fits { a.append(ActiveFilter(title: "Fits my Mac") { setFits(false) }) }
        if format != "both" { a.append(ActiveFilter(title: formatTitle) { format = "both" }) }
        if !engine.isEmpty { a.append(ActiveFilter(title: "Runs on " + engineTitle) { engine = "" }) }
        if size != .any { a.append(ActiveFilter(title: size.rawValue) { size = .any }) }
        if download != .any { a.append(ActiveFilter(title: download.rawValue) { download = .any }) }
        for c in [HubFacts.Capability.coding, .vision, .reasoning, .images] where capabilities.contains(c) {
            a.append(ActiveFilter(title: c.title) { capabilities.remove(c) })
        }
        if !publisher.isEmpty { a.append(ActiveFilter(title: "by " + publisher) { publisher = "" }) }
        return a
    }

    private func clearFilters() { setFits(false); format = "both"; size = .any; download = .any; capabilities = []; publisher = ""; engine = "" }

    private var engineTitle: String {
        engine == "installed" ? "an installed engine" : app.adapters.first { $0.id == engine }?.displayName ?? engine
    }

    /// Engines that run downloads from Hugging Face, for the "Runs on" filter.
    private var downloadEngines: [any EngineAdapter] { app.adapters.filter { !$0.hubFormats.isEmpty } }

    private var formatTitle: String {
        switch format { case "gguf": "GGUF only"; case "mlx": "MLX only"; case "muse": "Muse only"; case "mflux": "mflux only"; default: "Any format" }
    }

    /// One entry per filter, each a sub-menu that shows what it is set to, so the menu stays short.
    private var filterMenu: [MenuEntry] {
        func label(_ title: String, _ value: String?) -> String { value.map { title + ": " + $0 } ?? title }
        let formats: [MenuEntry] = [("both", "Any format"), ("gguf", "GGUF only"), ("mlx", "MLX only"), ("muse", "Muse only"), ("mflux", "mflux only (pictures)")]
            .map { f in .item(f.1, checked: format == f.0) { format = f.0 } }
        let engines: [MenuEntry] = [.item("Any engine", checked: engine.isEmpty) { engine = "" },
                                    .item("An engine I have installed", checked: engine == "installed") { engine = "installed" }, .divider]
            + downloadEngines.map { a in .item(a.displayName, checked: engine == a.id) { engine = a.id } }
        let goodAt: [MenuEntry] = [HubFacts.Capability.coding, .vision, .reasoning, .images].map { c in
            .item(c.title, checked: capabilities.contains(c)) {
                if capabilities.contains(c) { capabilities.remove(c) } else { capabilities.insert(c) }
            }
        }
        var m: [MenuEntry] = [
            .item("Fits my Mac", checked: fits) { setFits(!fits) },
            .divider,
            .submenu(label("Format", format == "both" ? nil : formatTitle), formats),
            .submenu(label("Runs on", engine.isEmpty ? nil : engineTitle), engines),
            .submenu(label("Model size", size == .any ? nil : size.rawValue), SizeFilter.allCases.map { sz in .item(sz.rawValue, checked: size == sz) { size = sz } }),
            .submenu(label("Download size", download == .any ? nil : download.rawValue), DownloadFilter.allCases.map { d in .item(d.rawValue, checked: download == d) { download = d } }),
            .submenu(label("Good at", capabilities.isEmpty ? nil : capabilities.map(\.title).sorted().joined(separator: ", ")), goodAt),
        ]
        if publishers.count > 1 {
            m.append(.submenu(label("Publisher", publisher.isEmpty ? nil : publisher),
                              [.item("Any publisher", checked: publisher.isEmpty) { publisher = "" }, .divider]
                              + publishers.map { p in .item(p, checked: publisher == p) { publisher = p } }))
        }
        return m
    }

    @ViewBuilder private var resultsList: some View {
        List(selection: $selected) {
            if isBrowsing {
                // Each model once, through a known copy; repositories almost nobody uses are left out.
                let all = HubOpening.picks(shown)
                section("Apps", ArraySlice(appModels))
                section("Trending now", all.prefix(8))
                if format == "both" { section("Made for Mac (MLX)", all.filter { $0.model.runnable == .mlx }.prefix(6)) }
                if format == "both" { section("Meta's Muse (Muse Inference)", all.filter { $0.model.runnable == .muse }.prefix(4)) }
                if format != "gguf" { section("Speech and voice", audio.prefix(8)) }
                section("For coding", all.filter { $0.model.facts.capabilities.contains(.coding) }.prefix(6))
                section("Understands images", all.filter { $0.model.facts.capabilities.contains(.vision) }.prefix(6))
                section("Small and fast", all.filter { ($0.model.facts.billions ?? 99) < 8 }.prefix(6))
            } else {
                ForEach(shown) { m in ResultRow(model: m, memoryBytes: memoryBytes, date: rowDate(m)).tag(m.id) }
                if !others.isEmpty {
                    Section("Other formats · Ghost State can't run these") {
                        ForEach(others) { m in ResultRow(model: m, memoryBytes: memoryBytes, date: rowDate(m)).tag(m.id) }
                    }
                    .collapsible(false)
                }
            }
        }
        .listStyle(.sidebar)
        .scrollContentBackground(.hidden)
        .overlay {
            if shown.isEmpty && others.isEmpty && !searching {
                EmptyState(title: isBrowsing ? "Loading what's popular" : "Nothing matches",
                           systemImage: "sparkle.magnifyingglass",
                           message: isBrowsing ? "Ghost State lists GGUF models that are trending on Hugging Face and fit this Mac."
                                               : "Try fewer filters\(fitsOnly ? ", or turn off Fits my Mac" : ""), or paste the model's Hugging Face link.")
            }
        }
    }

    @ViewBuilder private func section(_ title: String, _ items: ArraySlice<HubModel>) -> some View {
        section(title, ArraySlice(items.map { HubPick(model: $0, versions: 1) }))
    }

    @ViewBuilder private func section(_ title: String, _ items: ArraySlice<HubPick>) -> some View {
        if !items.isEmpty {
            Section(title) {
                ForEach(items) { p in
                    ResultRow(model: p.model, memoryBytes: memoryBytes, date: rowDate(p.model), versions: p.versions, baseModel: p.baseModel).tag(p.id)
                }
            }
            .collapsible(false)
        }
    }

    /// A ghoststate://discover link: search for its text, or open its repository's card.
    private func followLink() async {
        guard let req = app.discoverRequest else { return }
        app.discoverRequest = nil
        app.liked.on = false
        if let repo = req.repo {
            query = repo
            results = await app.hubSearch(repo, sort: .downloads, limit: 10)
            if !results.contains(where: { $0.id == repo }) { results.insert(HubModel(id: repo), at: 0) }
            selected = repo
        } else if let q = req.query {
            query = q
            await search()
        }
    }

    /// GGUF and/or MLX results for the same query, together, most downloaded (or by the chosen sort) first.
    private func both(_ q: String, limit: Int) async -> [HubModel] {
        let s = sort
        let format = format   // read once here: the async lets below run off the main actor
        async let gguf = ["mlx", "muse", "mflux"].contains(format) ? [] : app.hubSearch(q, sort: s, limit: limit)
        async let mlx = ["gguf", "muse", "mflux"].contains(format) ? [] : app.hubSearch(q, sort: s, limit: format == "mlx" ? limit : limit / 2, mlx: true)
        async let muse = format == "both" || format == "muse" ? app.hubSearch(q, sort: s, limit: format == "muse" ? limit : 4, muse: true) : []
        async let mflux = format == "both" || format == "mflux" ? app.hubSearch(q, sort: s, limit: format == "mflux" ? limit : 12, mflux: true) : []
        let a = (await gguf).filter { !$0.isImage || $0.runnable == .gguf }  // an image model only when its other parts are known
        let b = (await mlx).filter { $0.runnable == .mlx }   // only what the MLX engine can load
        let m = (await muse).filter { $0.runnable == .muse }                 // Meta's Muse models, for Muse Inference
        let p = (await mflux).filter { $0.runnable == .mflux }               // image models, for mflux
        mayHaveMore = limit < 1000 && a.count + b.count + p.count >= limit / 3
        let ids = Set(a.map(\.id))
        let merged = a + b.filter { !ids.contains($0.id) } + m.filter { !ids.contains($0.id) } + p.filter { !ids.contains($0.id) }
        switch s {
        case .downloads: return merged.sorted { ($0.downloads ?? 0) > ($1.downloads ?? 0) }
        case .likes: return merged.sorted { ($0.likes ?? 0) > ($1.likes ?? 0) }
        case .trending: return merged.sorted { ($0.trendingScore ?? 0) > ($1.trendingScore ?? 0) }
        case .updated: return merged.sorted { ($0.lastModified ?? .distantPast) > ($1.lastModified ?? .distantPast) }
        case .created: return merged.sorted { ($0.createdAt ?? .distantPast) > ($1.createdAt ?? .distantPast) }
        }
    }

    private func loadTrending() async {
        searching = true
        let asked = sort
        let found = await both("", limit: wanted)
        guard asked == sort else { return }   // another order was chosen while this was out
        trending = found
        searching = false
        if format != "gguf" {
            async let voice = app.hubSearch("", sort: .trending, limit: 4, mlx: true, task: "text-to-speech")
            async let speech = app.hubSearch("", sort: .trending, limit: 4, mlx: true, task: "automatic-speech-recognition")
            audio = await voice + speech
            if let w = await app.hubModel(WhisperCppAdapter.repo) { audio.insert(w, at: 0) }
        }
        // Open on a model, never on an uncensored repack.
        if selected == nil { selected = HubOpening.firstChoice(HubOpening.picks(shown)) }
    }

    /// A field for a Hugging Face link, right under the bar (not a popup): it opens that model's card.
    private var addByURL: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Hugging Face link or name").font(.caption.weight(.semibold)).foregroundStyle(Spectral.inkSecondary)
                .help("A link to a model or to one of its files, or owner/name. Opens the model's card with its sizes and what fits.")
            HStack(spacing: 8) {
                TextField("https://huggingface.co/owner/model", text: $addURL)
                    .textFieldStyle(.roundedBorder)
                    .font(.callout.monospaced())
                    .onSubmit { Task { await openURL() } }
                    .onChange(of: addURL) { addURLProblem = nil }
                if addingURL { ProgressView().controlSize(.small) }
                Button("Open") { Task { await openURL() } }
                    .disabled(addURL.trimmingCharacters(in: .whitespaces).isEmpty || addingURL)
            }
            if let addURLProblem {
                Text(addURLProblem).font(.caption).foregroundStyle(Spectral.danger)
            } else {
                EmptyView()
            }
        }
        .padding(10)
        .background(Spectral.inset, in: RoundedRectangle(cornerRadius: Spectral.Radius.inner, style: .continuous))
    }

    private func openURL() async {
        guard let repo = HubModel.repo(fromInput: addURL) else {
            addURLProblem = "That isn't a Hugging Face model link. Try https://huggingface.co/owner/model or owner/model."
            return
        }
        addingURL = true
        defer { addingURL = false }
        guard let m = await app.hubModel(repo) else {
            addURLProblem = "Couldn't find \(repo) on Hugging Face. Check the link, or whether the model is private."
            return
        }
        app.liked.on = false
        // Its name goes in the search box, so the table lists it (with no search, the table shows trending).
        query = m.id
        if !isUnrunnable(m) || AppRecipes.forRepo(m.id) != nil { results = [m]; others = [] } else { results = []; others = [m] }
        selected = m.id
        addURL = ""
        withAnimation(Spectral.quick) { showAddURL = false }
    }

    private func search() async {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { results = []; others = []; return }
        searching = true
        defer { searching = false }
        // A pasted link (or owner/name): open that repository, whatever its format.
        if let repo = HubModel.repo(fromInput: q) {
            if let m = await app.hubModel(repo) {
                guard isCurrent(q) else { return }
                if !isUnrunnable(m) || AppRecipes.forRepo(m.id) != nil { results = [m]; others = [] } else { results = []; others = [m] }
                selected = m.id
                return
            }
        }
        // Apps first: found by name or description here, without waiting for Hugging Face.
        let apps = matchingApps(q)
        if !apps.isEmpty { results = apps; selected = apps[0].id }
        let asked = sort
        let found = await both(q, limit: wanted)
        guard isCurrent(q), asked == sort else { return }   // typing moved on while this was out
        results = apps + found.filter { m in !apps.contains { $0.id == m.id } }
        // Whisper's own repository has no tag any of these searches go by.
        let words = q.lowercased()
        if ["whisper", "speech", "transcri", "dictat"].contains(where: words.contains), !results.contains(where: { $0.id == WhisperCppAdapter.repo }), let w = await app.hubModel(WhisperCppAdapter.repo) {
            guard isCurrent(q) else { return }
            results.insert(w, at: apps.count)
        }
        // Few runnable results: also show what exists in other formats, marked as such.
        if results.filter(passes).count < 5 {
            let ids = Set(results.map(\.id))
            let more = await app.hubSearch(q, sort: sort, limit: 15, anyFormat: true).filter { isUnrunnable($0) && !ids.contains($0.id) }
            guard isCurrent(q) else { return }
            // Repositories an app recipe runs join the main results; the rest are listed apart.
            results += more.filter { AppRecipes.forRepo($0.id) != nil }
            others = more.filter { AppRecipes.forRepo($0.id) == nil }
        } else {
            others = []
        }
        if !loadingMore { selected = shown.first?.id ?? results.first?.id ?? others.first?.id }
    }

    /// Asks for more of the same list, keeping the model that is open.
    private func loadMore() async {
        wanted = min(1000, wanted + 200)
        loadingMore = true
        defer { loadingMore = false }
        if isBrowsing { await loadTrending() } else { await search() }
    }

    // MARK: likes

    private func likedButton(count: Bool) -> some View {
        Button { toggleLiked() } label: {
            HStack(spacing: 5) {
                Image(systemName: likedOn ? "heart.fill" : "heart").imageScale(.small)
                Text("Liked")
                if count, likedOn, !app.liked.dates.isEmpty { Text("\(app.liked.dates.count)").fontWeight(.bold).monospacedDigit() }
            }
            .padding(.horizontal, 10).padding(.vertical, 5)
            .foregroundStyle(likedOn ? Color.white : Spectral.ink)
            .background(RoundedRectangle(cornerRadius: Spectral.Radius.control, style: .continuous).fill(likedOn ? Color(red: 0.753, green: 0.188, blue: 0.416) : Spectral.inset))
            .overlay(RoundedRectangle(cornerRadius: Spectral.Radius.control, style: .continuous).strokeBorder(Spectral.hairline))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).fixedSize()
        .help(likedOn ? "Back to all of Hugging Face" : "Only the models you've liked on Hugging Face")
        .accessibilityAddTraits(likedOn ? .isSelected : [])
    }

    private func toggleLiked() {
        app.liked.on.toggle()
        opened = nil
        // The search box means the other list now: start it afresh.
        if !query.isEmpty { query = "" }
        if likedOn { selected = nil; loadLiked() } else { selected = HubOpening.firstChoice(HubOpening.picks(shown)) }
    }

    private func loadLiked(refresh: Bool = false) { Task { await readLiked(refresh: refresh) } }

    private func readLiked(refresh: Bool = false) async {
        await app.liked.load(query: query.trimmingCharacters(in: .whitespacesAndNewlines), limit: likedWanted, refresh: refresh, client: app.client)
        if likedOn, !shown.contains(where: { $0.id == selected }) { selected = shown.max { (app.liked.dates[$0.id] ?? .distantPast) < (app.liked.dates[$1.id] ?? .distantPast) }?.id }
    }

    /// Why the table of likes is empty.
    @ViewBuilder private var likedEmpty: some View {
        let l = app.liked
        VStack(spacing: 8) {
            if let p = l.problem {
                Text(p).multilineTextAlignment(.center)
                Button("Try Again") { loadLiked(refresh: true) }
            } else if l.loading || l.checkedAt == nil { Text("Reading your likes…")
            } else if l.dates.isEmpty { Text("\(l.user ?? "This account") hasn't liked any models on Hugging Face yet")
            } else if l.models.isEmpty && l.matching == 0 { Text("None of your likes match that search")
            } else { Text("No results match these filters") }
        }
        .foregroundStyle(.secondary).padding(24)
    }

    /// Under the likes: how many, and whose.
    private var likedBar: some View {
        let l = app.liked, hidden = l.models.count - shown.count
        return HStack(spacing: 8) {
            let more = l.models.count + l.gone < l.matching
            Text(more ? "\(shown.count) of \(l.matching) liked" : shown.count == 1 ? "1 liked model" : "\(shown.count) liked models").monospacedDigit().lineLimit(1).fixedSize()
            Group {
                if hidden > 0 { Text("· \(hidden) hidden by filters") }
                if l.gone > 0 { Text("· \(l.gone) no longer there").help("Removed from Hugging Face since you liked them, or made private") }
                if let user = l.user {
                    Text("· from \(user)").truncationMode(.middle)
                        .help("Your likes on Hugging Face" + (l.checkedAt.map { ", read " + $0.formatted(.relative(presentation: .named)) } ?? ""))
                }
            }
            .foregroundStyle(Spectral.inkTertiary).monospacedDigit().lineLimit(1)
            if !l.signedIn { Button("Change") { l.change() }.buttonStyle(.plain).fixedSize().foregroundStyle(Spectral.cobalt).help("Show another username's likes") }
            Spacer()
            if more { Button("Load More") { likedWanted += 100; loadLiked() }.controlSize(.small).fixedSize().disabled(l.loading) }
            Button("Refresh") { loadLiked(refresh: true) }.controlSize(.small).fixedSize().disabled(l.loading).help("Read your likes from Hugging Face again")
        }
        .font(.callout).foregroundStyle(Spectral.inkSecondary)
        .padding(.horizontal, 14).padding(.vertical, 7)
        .overlay(alignment: .top) { Divider().opacity(0.5) }
    }

    /// Under the table: how many are listed, and more of them.
    private var countBar: some View {
        HStack(spacing: 8) {
            let n = shown.count, hidden = (isBrowsing ? trending : results).count - n
            Text(n == 1 ? "1 model" : "\(n) models").monospacedDigit()
            if hidden > 0 { Text("· \(hidden) hidden by filters").foregroundStyle(Spectral.inkTertiary).monospacedDigit() }
            Spacer()
            if loadingMore { ProgressView().controlSize(.small) }
            if mayHaveMore { Button("Load More") { Task { await loadMore() } }.controlSize(.small).disabled(searching) }
        }
        .font(.callout).foregroundStyle(Spectral.inkSecondary)
        .padding(.horizontal, 14).padding(.vertical, 7)
        .overlay(alignment: .top) { Divider().opacity(0.5) }
    }

    /// The date a row shows when results are ordered by one.
    private func rowDate(_ m: HubModel) -> (label: String, date: Date)? {
        switch sort {
        case .updated: m.lastModified.map { ("Updated", $0) }
        case .created: (m.createdAt ?? m.lastModified).map { ("Published", $0) }
        default: nil
        }
    }

    /// Whether a search for `q` is still the one being typed (a slower, older one must not land on top).
    private func isCurrent(_ q: String) -> Bool { q == query.trimmingCharacters(in: .whitespacesAndNewlines) }

    static func count(_ n: Int) -> String {
        n >= 1_000_000 ? String(format: "%.1fM", Double(n) / 1e6) : n >= 1000 ? "\(n / 1000)K" : "\(n)"
    }
}

extension HubFacts.Capability {
    var title: String {
        switch self { case .coding: "Coding"; case .vision: "Vision"; case .reasoning: "Reasoning"; case .embedding: "Embeddings"; case .tools: "Tools"; case .images: "Makes pictures" }
    }
    var symbol: String {
        switch self {
        case .coding: "chevron.left.forwardslash.chevron.right"; case .vision: "eye"; case .reasoning: "brain"
        case .embedding: "point.3.connected.trianglepath.dotted"; case .tools: "wrench.and.screwdriver"; case .images: "photo"
        }
    }
}

/// A small toggle chip for filters.
struct Chip: View {
    let title: String
    var systemImage: String?
    let on: Bool
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let systemImage { Image(systemName: systemImage).imageScale(.small) }
                Text(title).lineLimit(1)
            }
            .font(.callout)
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(Capsule().fill(on ? Spectral.cobalt.opacity(0.18) : Spectral.inset))
            .overlay(Capsule().strokeBorder(on ? Spectral.cobalt.opacity(0.6) : Spectral.hairline))
            .foregroundStyle(on ? Spectral.ink : Spectral.inkSecondary)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// One repository in the list: its name, publisher, size and what it is for.
struct ResultRow: View {
    @Environment(AppModel.self) private var app
    let model: HubModel
    let memoryBytes: UInt64
    var date: (label: String, date: Date)? = nil
    /// Copies of the same model trending (Discover's opening list shows one).
    var versions = 1
    var baseModel: String? = nil
    var body: some View {
        let f = model.facts
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(model.id.split(separator: "/").last.map(String.init) ?? model.id).lineLimit(1).truncationMode(.middle)
                if model.gated == true { Image(systemName: "lock.fill").foregroundStyle(Spectral.amber).imageScale(.small).help("Needs access on Hugging Face") }
            }
            HStack(spacing: 8) {
                Text(f.publisher)
                if let b = f.billions { Text(Self.params(b, active: f.activeBillions)) }
                if versions > 1 {
                    Text("+\(versions - 1) more").help("\(versions - 1) other trending versions of \(baseModel ?? "this model"). Search \(model.baseName) to see them all.")
                }
                ForEach(f.capabilities.filter { $0 != .tools }, id: \.self) { Image(systemName: $0.symbol).help($0.title) }
                if let d = model.downloads { Label(DiscoverView.count(d), systemImage: "arrow.down").labelStyle(.titleAndIcon) }
                if let d = date { Text("\(d.label) \(d.date.formatted(.relative(presentation: .named)))") }
                if AppRecipes.forRepo(model.id) != nil {
                    Label("Runs as an app", systemImage: "cube.transparent").labelStyle(.titleAndIcon).foregroundStyle(Spectral.mint)
                } else if model.runnable == .mlx {
                    Text("MLX").fontWeight(.semibold).foregroundStyle(Spectral.cobalt)
                        .help("Apple's own format: usually fastest on Apple silicon. Runs on the MLX engine.")
                    if app.likelyFits(model, memoryBytes: memoryBytes) == false { Text("Too big").foregroundStyle(Spectral.danger) }
                } else if model.runnable == .muse {
                    Text("Muse").fontWeight(.semibold).foregroundStyle(Spectral.cobalt)
                        .help("Meta's own format for Muse models. Runs on the Muse Inference engine.")
                } else if model.runnable == .mflux {
                    Text("mflux").fontWeight(.semibold).foregroundStyle(Spectral.rose).help("An image model in Apple's MLX format. Runs on the mflux engine.")
                } else if model.runnable == .whisper {
                    Text("Whisper").fontWeight(.semibold).foregroundStyle(Spectral.cyan).help("Speech to text, as single files. Runs on whisper.cpp.")
                } else if model.runnable != .gguf {
                    Text("Can't run here").foregroundStyle(Spectral.inkTertiary)
                } else if app.likelyFits(model, memoryBytes: memoryBytes) == false {
                    Text("Too big").foregroundStyle(Spectral.danger)
                }
            }
            .font(.caption).foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
    }

    static func params(_ b: Double, active: Double?) -> String {
        let total = b < 1 ? String(format: "%.0fM", b * 1000) : b == b.rounded() ? String(format: "%.0fB", b) : String(format: "%.1fB", b)
        guard let a = active else { return total }
        return total + " · " + (a == a.rounded() ? String(format: "%.0fB", a) : String(format: "%.1fB", a)) + " active"
    }
}

/// The repository's card: facts, a summary from its README, the quality slider over its
/// quantizations (recommended one preselected), and download.
struct ModelCard: View {
    @Environment(AppModel.self) private var app
    let model: HubModel
    /// Opens another repository in Discover (a runnable version of this one).
    var onOpen: (HubModel) -> Void = { _ in }
    /// Lists every copy of this model in the table, by its name.
    var onShowAll: ((String) -> Void)? = nil
    @State private var copies: [HubModel] = []
    @State private var lookingForCopies = false

    /// GGUF and MLX versions of a model this Mac can't run as published: those that say they were made
    /// from it, else those with its name. The publisher's own first, then the most downloaded.
    private func findCopies() async {
        lookingForCopies = true
        defer { lookingForCopies = false }
        var made = await app.hubCopies(model.id)
        // whisper.cpp keeps every size in one repository, which names no original.
        if model.id.lowercased().hasPrefix("openai/whisper"), let w = await app.hubModel(WhisperCppAdapter.repo) { made.insert(w, at: 0) }
        if !made.isEmpty { copies = made; return }
        let base = model.baseName
        // Speech and voice models: look among MLX models of the same kind (MLX search keeps to text otherwise).
        let task = ["automatic-speech-recognition", "text-to-speech"].contains(model.pipelineTag ?? "") ? model.pipelineTag
            : AudioKinds.isSpeech(model.id) ? "automatic-speech-recognition" : AudioKinds.isVoice(model.id) ? "text-to-speech" : nil
        async let gguf = task == nil ? app.hubSearch(base, limit: 12) : []
        async let mlx = app.hubSearch(base, limit: 8, mlx: true, task: task)
        async let mflux = model.isImage ? app.hubSearch(base, limit: 8, mflux: true) : []
        let found = (await gguf + mlx + mflux).filter { c in
            c.id != model.id && [.gguf, .mlx, .mflux, .whisper].contains(c.runnable)
                && (c.id.split(separator: "/").last.map(String.init) ?? "").lowercased().hasPrefix(base.lowercased())
        }
        copies = Hub.ordered(found, of: model.id)
    }
    @State private var choices: [HubChoice] = []
    @State private var loading = true
    @State private var summary = ""
    @State private var index = 0
    /// The person picked a version themselves, so checking the files must not move it.
    @State private var picked = false
    @State private var startWhenDone = true
    @State private var verifying = false

    /// What Ghost State knows about this image model; nil for every other kind.
    private var imageSet: ImageModelSet? { !model.isImage ? nil : model.runnable == .mflux ? ImageModelSet.of(folder: model.id) : ImageModelSet.of(repo: model.id) }
    private var recommended: Int? { Hub.recommended(choices).flatMap { r in choices.firstIndex { $0.variant.name == r } } }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Spectral.Space.l) {
                header
                if !summary.isEmpty {
                    Text(summary).font(.callout).foregroundStyle(Spectral.inkSecondary).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if model.gated == true { GatedAccessRow(model: model) }
                let isAudio = ["text-to-speech", "automatic-speech-recognition"].contains(model.pipelineTag ?? "")
                    || AudioKinds.isVoice(model.id) || AudioKinds.isSpeech(model.id)
                let engine = model.runnable == .whisper ? (id: "whispercpp", name: "whisper.cpp", tool: "whisper.cpp")
                    : isAudio ? (id: "mlx-audio", name: "MLX Audio", tool: "mlx-audio")
                    : model.runnable == .muse ? (id: "muse", name: "Muse Inference", tool: "Meta's muse-inference")
                    : model.runnable == .mflux ? (id: "mflux", name: "mflux", tool: "mflux")
                    : model.isImage ? (id: "sdcpp", name: "stable-diffusion.cpp", tool: "")
                    : (id: "mlx", name: "MLX", tool: "Apple's mlx-lm")
                if [.mlx, .muse, .mflux, .whisper].contains(model.runnable) || (model.isImage && model.runnable == .gguf), app.engines.first(where: { $0.id == engine.id })?.installed != true {
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Image(systemName: "info.circle").foregroundStyle(Spectral.cobalt)
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Runs on the \(engine.name) engine, which isn't installed yet.").font(.callout.weight(.medium))
                            Text(engine.tool.isEmpty ? "Ghost State installs it from its GitHub release (about 50 MB). You can download the model first." : "Ghost State installs \(engine.tool) with \(engine.id == "whispercpp" ? "Homebrew" : "uv"). You can download the model first.")
                                .font(.caption).foregroundStyle(Spectral.inkSecondary)
                        }
                        Spacer()
                        if app.runningJobs.contains(where: { $0.kind == "install" && $0.label.hasSuffix(engine.name) }) {
                            ProgressView().controlSize(.small)
                        } else {
                            Button("Install \(engine.name)") { app.install(engine.id) }
                        }
                    }
                    .padding(12)
                    .background(Spectral.cobalt.opacity(0.07), in: RoundedRectangle(cornerRadius: Spectral.Radius.inner, style: .continuous))
                }
                if let recipe = AppRecipes.forRepo(model.id) {
                    RecipePanel(recipe: recipe).spectralCard(padding: 16, radius: Spectral.Radius.inner)
                } else if isUnrunnable(model) {
                    cannotRun
                } else if loading && choices.isEmpty {
                    HStack { ProgressView().controlSize(.small); Text("Listing downloads…").foregroundStyle(.secondary) }
                } else if choices.isEmpty {
                    cannotRun   // says why, and lists versions that do work
                } else {
                    picker
                    allChoices
                }
            }
            .padding(20)
        }
        .solidHeader()
        .task {
            async let s = app.hubReadme(model.id)
            if !isUnrunnable(model) { choices = await app.hubChoices(model.id) }
            loading = false
            index = recommended ?? choices.firstIndex { $0.fit.verdict != .tooBig } ?? 0
            // The list is up; now find out which files will run (reads their headers, a few seconds).
            if !choices.isEmpty { await verify() }
            summary = await s
        }
        .onChange(of: app.runningJobs.count) { Task { merge(await app.hubChoices(model.id)) } }
    }

    /// Adds the "will it run" verdicts to the list already on screen, keeping the person's choice.
    private func verify() async {
        verifying = true
        defer { verifying = false }
        let checked = await app.hubChoices(model.id, check: true)
        guard !checked.isEmpty else { return }
        let keep = choices.indices.contains(index) ? choices[index].variant.name : nil
        choices = checked
        if picked, let keep, let i = choices.firstIndex(where: { $0.variant.name == keep }) { index = i }
        else { index = recommended ?? choices.firstIndex { $0.fit.verdict != .tooBig } ?? 0 }
    }

    /// A refreshed quick list (a download started or finished) without losing verdicts already learned.
    private func merge(_ fresh: [HubChoice]) {
        guard !fresh.isEmpty else { return }
        let known = Dictionary(uniqueKeysWithValues: choices.map { ($0.variant.name, $0) })
        choices = fresh.map { c in
            var c = c
            if let old = known[c.variant.name] { c.unsupported = old.unsupported; c.needsEngine = old.needsEngine; c.onlyEngine = old.onlyEngine }
            return c
        }
    }

    /// For a repository in a format nothing here runs: why, and what to do instead.
    private func isUnrunnable(_ m: HubModel) -> Bool { if case .no = m.runnable { return true }; return false }

    private var cannotRun: some View {
        let name = model.id.split(separator: "/").last.map(String.init) ?? model.id
        return VStack(alignment: .leading, spacing: 10) {
            switch model.runnable {
            case .no where !copies.isEmpty:
                EmptyView()   // the copies say it all
            case .mlx:
                Label("Nothing here that Ghost State can load", systemImage: "info.circle")
                    .font(.callout.weight(.semibold))
                Text("It is tagged MLX, but Ghost State needs a config.json with safetensors weights (and, for speech models, their tokenizer). Older MLX uploads such as weights.npz don't load in today's engines. Versions that do are listed below, when there are any.")
                    .font(.callout).foregroundStyle(Spectral.inkSecondary).fixedSize(horizontal: false, vertical: true)
            case .no(let why):
                Label("Ghost State can't run \(name)", systemImage: "xmark.octagon").font(.callout.weight(.semibold)).foregroundStyle(Spectral.inkSecondary)
                Text(why).font(.callout).foregroundStyle(Spectral.inkSecondary).fixedSize(horizontal: false, vertical: true)
                Text(HubModel.whatRuns).font(.caption).foregroundStyle(Spectral.inkTertiary).fixedSize(horizontal: false, vertical: true)
            case .gguf, .muse, .mflux, .whisper:
                EmptyView()
            }
            if !copies.isEmpty {
                copyList
            } else if lookingForCopies {
                HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Looking for GGUF and MLX versions…").font(.caption).foregroundStyle(Spectral.inkTertiary) }
            }
            if copies.isEmpty, let url = URL(string: "https://huggingface.co/\(model.id)") {
                Link(destination: url) { Label("Open on Hugging Face", systemImage: "arrow.up.right.square") }.font(.callout)
            }
        }
        .task(id: model.id) { await findCopies() }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Spectral.inset, in: RoundedRectangle(cornerRadius: Spectral.Radius.inner, style: .continuous))
    }

    /// The copies, those this Mac can hold first; when none is, they are listed all the same, marked.
    @ViewBuilder private var copyList: some View {
        let memory = UInt64(app.totalMemoryGB * 1_073_741_824)
        let fitting = copies.filter { app.likelyFits($0, memoryBytes: memory) != false }
        Text(fitting.isEmpty ? "Copies, all too big for this Mac" : "Copies that run on this Mac").font(.headline)
        if case .no(let why) = model.runnable {
            Text(model.isOriginal ? "This is the original, made for GPU servers. These are the same model, made smaller." : "Ghost State can't run this one as it is. These are made from it.")
                .font(.callout).foregroundStyle(Spectral.inkSecondary).fixedSize(horizontal: false, vertical: true).help(why)
        }
        ForEach((fitting.isEmpty ? copies : fitting).prefix(6)) { c in
            Divider().overlay(Spectral.hairline)
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(c.id.split(separator: "/").last.map(String.init) ?? c.id).font(.callout.weight(.medium)).lineLimit(1).truncationMode(.middle).help(c.id)
                    Text(c.facts.publisher + (c.downloads.map { $0 == 0 ? "" : " · " + DiscoverView.count($0) + ($0 == 1 ? " download" : " downloads") } ?? ""))
                        .font(.caption).foregroundStyle(Spectral.inkTertiary).lineLimit(1)
                }
                Spacer(minLength: 4)
                VStack(alignment: .trailing, spacing: 2) {
                    Text(c.hubFormat?.title ?? "").font(.caption.weight(.semibold)).foregroundStyle(c.runnable == .gguf ? Spectral.mint : Spectral.cobalt)
                    switch app.likelyFits(c, memoryBytes: memory) {
                    case true? where app.fitsNow(c): Text("Fits").foregroundStyle(Spectral.ok)
                    case true?: Text("Close apps").foregroundStyle(Spectral.amber).help("Fits this Mac if you close apps")
                    case false?: Text("Too big").foregroundStyle(Spectral.danger)
                    case nil: EmptyView()
                    }
                }
                .font(.caption).fixedSize()
                Button("Open") { onOpen(c) }.accessibilityLabel("Open \(c.id)")
            }
        }
        if let onShowAll {
            Divider().overlay(Spectral.hairline)
            Button("Show All Copies in the Table") { onShowAll(model.baseName) }.buttonStyle(.plain).font(.callout).foregroundStyle(Spectral.cobalt)
                .help("Searches Hugging Face for \(model.baseName)")
        }
    }

    private var header: some View {
        let f = model.facts
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(model.id.split(separator: "/").last.map(String.init) ?? model.id)
                    .font(.title2.weight(.semibold)).textSelection(.enabled)
                Spacer()
                if let url = URL(string: "https://huggingface.co/\(model.id)") { Link("Model page", destination: url) }
            }
            FlowRow(spacing: 6) {
                Tag(text: "by " + f.publisher)
                if let b = f.billions { Tag(text: ResultRow.params(b, active: f.activeBillions)) }
                ForEach(f.capabilities, id: \.self) { Tag(text: $0.title, systemImage: $0.symbol) }
                if let d = model.downloads { Tag(text: DiscoverView.count(d) + " downloads", systemImage: "arrow.down") }
                if let d = app.liked.dates[model.id] {
                    Tag(text: "You liked it " + d.formatted(.dateTime.day().month(.abbreviated)), systemImage: "heart.fill", color: Spectral.rose)
                }
                if let l = model.likes { Tag(text: DiscoverView.count(l), systemImage: "heart") }
                if let m = model.lastModified { Tag(text: "Updated " + m.formatted(.relative(presentation: .named)), systemImage: "clock") }
                if model.gated == true { Tag(text: "Needs access", systemImage: "lock", color: Spectral.amber) }
            }
        }
    }

    private var picker: some View {
        let ch = choices[min(index, choices.count - 1)]
        return VStack(alignment: .leading, spacing: Spectral.Space.m) {
            HStack(alignment: .firstTextBaseline) {
                Text("Quality").font(.headline).help("Downloads go to ~/.ghoststate/models, resume if interrupted, and are checked against Hugging Face's checksums.")
                TermHelp(.quantization, .gguf, .mlx)
                let tier = QuantTier.label(ch.variant.label)
                if !tier.isEmpty { Text(tier).font(.headline).foregroundStyle(Spectral.cobalt).lineLimit(1).fixedSize() }
                Text(ch.variant.label).font(tier.isEmpty ? .headline : .callout)
                    .foregroundStyle(tier.isEmpty ? Spectral.cobalt : Spectral.inkSecondary)
                    .lineLimit(1).truncationMode(.middle)
                Spacer()
                Text(Fmt.disk(ch.variant.totalBytes)).font(Spectral.number(17)).lineLimit(1).fixedSize()
            }
            if index == recommended { Tag(text: "Recommended for this Mac", color: Spectral.mint) }
            QualitySlider(stops: choices.map(\.variant.label),
                          selection: Binding { index } set: { index = $0; picked = true }, recommended: recommended,
                          tint: { i in choices[i].unsupported != nil ? Spectral.danger : color(choices[i].fit.verdict) })
            if verifying {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Checking that this will run…").font(.caption).foregroundStyle(Spectral.inkTertiary)
                }
            }
            if let engine = ch.needsEngine, !ch.downloaded {
                HStack(spacing: 8) {
                    Label("This file runs only on the \(app.engineName(engine)) engine, which isn't installed yet.", systemImage: "info.circle.fill")
                        .font(.callout).foregroundStyle(Spectral.amber).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    if app.runningJobs.contains(where: { $0.kind == "install" && $0.label.hasSuffix(app.engineName(engine)) }) {
                        ProgressView().controlSize(.small)
                    } else {
                        Button("Install Engine") { app.install(engine) }.controlSize(.small)
                    }
                }
            }
            if let set = imageSet {
                if set.restricted {
                    Label("\(set.license). Read its licence on the model page before you use the pictures.", systemImage: "exclamationmark.circle").font(.callout).foregroundStyle(Spectral.amber).fixedSize(horizontal: false, vertical: true)
                }
                if let extra = ch.alsoNeeds, !ch.downloaded || !extra.isEmpty {
                    Label("Also downloads the \(ListFormatter.localizedString(byJoining: extra.map { "\($0.role.lowercased()) (\(Fmt.disk($0.bytes)))" })) it needs.", systemImage: "square.stack.3d.up").font(.callout).foregroundStyle(Spectral.inkSecondary).fixedSize(horizontal: false, vertical: true)
                }
                Text("Makes pictures on the Images screen.").font(.caption).foregroundStyle(Spectral.inkTertiary)
            }
            if let why = ch.unsupported {
                Label(why, systemImage: "xmark.octagon.fill")
                    .font(.callout).foregroundStyle(Spectral.danger).fixedSize(horizontal: false, vertical: true)
            } else {
                FitLine(fit: ch.fit)
            }
            if !ch.downloaded, let drive = app.downloadDrive {
                DriveCapacity(volume: drive, adding: ch.variant.totalBytes, compact: false)
                    .padding(12)
                    .background(Spectral.inset, in: RoundedRectangle(cornerRadius: Spectral.Radius.inner, style: .continuous))
            }
            HStack {
                Toggle("Start when done", isOn: $startWhenDone).toggleStyle(.checkbox)
                Spacer()
                action(for: ch)
            }
        }
        .spectralCard(padding: 18)
    }

    @ViewBuilder private func action(for ch: HubChoice) -> some View {
        if ch.downloaded {
            Label("Downloaded", systemImage: "checkmark.circle.fill").foregroundStyle(Spectral.ok)
        } else if ch.unsupported != nil {
            Button { } label: { Text("Won't Run Here").frame(minWidth: 90) }
                .buttonStyle(.bordered).disabled(true)
                .help("Checked before downloading: no engine on this Mac can read this file.")
        } else if let job = app.runningJobs.first(where: { $0.kind == "download" && $0.label == "Download \(ch.variant.name)" }) {
            HStack {
                if job.waiting == true { Text("Queued").foregroundStyle(.secondary) } else { ProgressView(value: job.progress ?? 0).frame(width: 140) }
                Button("Cancel") { app.cancel(job) }
            }
        } else {
            let failed = app.lastFailedDownload(ch.variant.name)
            VStack(alignment: .trailing, spacing: 4) {
                Button {
                    app.download(repo: model.id, variant: ch.variant.name, startWhenDone: startWhenDone)
                } label: {
                    Text(failed != nil ? "Try Again" : ch.fit.verdict == .tooBig ? "Download Anyway" : "Download").frame(minWidth: 90)
                }
                .buttonStyle(.borderedProminent)
                .tint(ch.fit.verdict == .tooBig ? Spectral.danger : Spectral.cobalt)
                .help(failed != nil ? "Downloads again from where it stopped: what has arrived is kept." : "")
                if let failed {
                    Label(failed, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption).foregroundStyle(Spectral.danger)
                        .multilineTextAlignment(.trailing).fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: 320, alignment: .trailing).textSelection(.enabled)
                }
            }
        }
    }

    /// Every size, listed under the slider that picks one.
    private var allChoices: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("All sizes (\(choices.count))").font(.headline)
            choiceRows
        }
    }

    private var choiceRows: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(choices.enumerated()), id: \.element.variant.name) { i, ch in
                Button { withAnimation(Spectral.quick) { index = i; picked = true } } label: {
                    HStack(spacing: 10) {
                        Circle().fill(ch.unsupported != nil ? Spectral.danger : color(ch.fit.verdict)).frame(width: 7, height: 7)
                        Text(ch.variant.label).lineLimit(1).truncationMode(.middle)
                            .foregroundStyle(ch.unsupported != nil ? Color.secondary : Color.primary)
                            .help(ch.variant.name)
                        let tier = QuantTier.label(ch.variant.label)
                        if !tier.isEmpty { Text(tier).font(.caption).foregroundStyle(Spectral.inkTertiary) }
                        if ch.unsupported != nil { Text("Won't run").font(.caption).foregroundStyle(Spectral.danger) }
                        if i == recommended { Text("Recommended").font(.caption).foregroundStyle(Spectral.mint) }
                        Spacer()
                        if ch.downloaded { Image(systemName: "checkmark.circle.fill").foregroundStyle(Spectral.ok) }
                        Text(Fmt.disk(ch.variant.totalBytes) + (ch.variant.files.count > 1 ? " · \(ch.variant.files.count) files" : ""))
                            .foregroundStyle(.secondary).monospacedDigit()
                    }
                    .padding(.vertical, 7).padding(.horizontal, 10)
                    .background(i == index ? Spectral.inset : .clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func color(_ v: FitEstimate.Verdict) -> Color {
        switch v { case .fits: Spectral.ok; case .tight: Spectral.amber; case .tooBig: Spectral.danger }
    }
}

/// A small read-only tag.
struct Tag: View {
    let text: String
    var systemImage: String?
    var color: Color = Spectral.inkSecondary
    var body: some View {
        HStack(spacing: 4) {
            if let systemImage { Image(systemName: systemImage).imageScale(.small) }
            Text(text)
        }
        .font(.caption)
        .padding(.horizontal, 8).padding(.vertical, 3)
        .background(Capsule().fill(Spectral.inset))
        .foregroundStyle(color)
    }
}

/// Downloads in progress and waiting, under the results.
/// Downloads in turn order. Waiting ones can be dragged into a new order or moved from their menu;
/// any one can be paused (it keeps its place and what has arrived) or cancelled.
struct DownloadQueue: View {
    @Environment(AppModel.self) private var app
    @State private var dropTarget: String?

    var body: some View {
        let jobs = app.downloadQueue
        if !jobs.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(jobs.count == 1 ? "Downloading" : "Downloads · \(jobs.count)")
                        .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    Spacer()
                    if jobs.count > 2 { Text("Drag to reorder").font(.caption2).foregroundStyle(.tertiary) }
                }
                ScrollView {
                    VStack(spacing: 2) {
                        ForEach(Array(jobs.enumerated()), id: \.element.id) { index, job in
                            row(job, index: index, count: jobs.count, movable: isMovable(job))
                        }
                    }
                }
                .frame(maxHeight: 210)
                .fixedSize(horizontal: false, vertical: jobs.count < 5)
            }
            .padding(12)
            .background(Spectral.inset)
        }
    }

    private func isMovable(_ job: JobRecord) -> Bool { job.waiting == true }
    private func name(_ job: JobRecord) -> String { job.label.replacingOccurrences(of: "Download ", with: "") }

    private func row(_ job: JobRecord, index: Int, count: Int, movable: Bool) -> some View {
        HStack(spacing: 8) {
            Image(systemName: movable ? "line.3.horizontal" : "arrow.down.circle.fill")
                .font(.caption)
                .foregroundStyle(movable ? AnyShapeStyle(.tertiary) : AnyShapeStyle(Spectral.mint))
                .frame(width: 14)
            VStack(alignment: .leading, spacing: 3) {
                Text(name(job)).font(.callout).lineLimit(1).truncationMode(.middle)
                status(job, index: index)
            }
            Spacer(minLength: 4)
            if job.paused == true {
                IconAction("Resume: it downloads when its turn comes", systemImage: "play.fill", tint: Spectral.mint, size: 24) { app.setPaused(job, false) }
            } else {
                IconAction("Pause: it keeps its place and what has arrived", systemImage: "pause.fill", tint: Spectral.amber, size: 24) { app.setPaused(job, true) }
            }
            IconAction("Cancel this download (what has arrived is kept, so downloading it again resumes)", systemImage: "xmark", tint: Spectral.danger, size: 24) { app.cancel(job) }
        }
        .padding(.vertical, 5).padding(.horizontal, 6)
        .background(dropTarget == job.id ? Spectral.cobalt.opacity(0.15) : .clear,
                    in: RoundedRectangle(cornerRadius: Spectral.Radius.control, style: .continuous))
        .overlay(alignment: .top) {
            if dropTarget == job.id { Rectangle().fill(Spectral.cobalt).frame(height: 2) }
        }
        .contentShape(Rectangle())
        .draggable(job.id) { Text(name(job)).padding(6) }
        .dropDestination(for: String.self) { ids, _ in
            guard let id = ids.first, let dragged = app.downloadQueue.first(where: { $0.id == id }), isMovable(dragged) else { return false }
            app.moveDownload(dragged, to: index)
            return true
        } isTargeted: { on in
            if on { dropTarget = job.id } else if dropTarget == job.id { dropTarget = nil }
        }
        .contextMenu {
            if movable {
                Button("Move to Top") { app.moveDownload(job, to: 0) }.disabled(index <= 1)
                Button("Move Up") { app.moveDownload(job, to: index - 1) }.disabled(index <= 1)
                Button("Move Down") { app.moveDownload(job, to: index + 1) }.disabled(index >= count - 1)
                Button("Move to Bottom") { app.moveDownload(job, to: count - 1) }.disabled(index >= count - 1)
                Divider()
            }
            Button(job.paused == true ? "Resume" : "Pause") { app.setPaused(job, job.paused != true) }
            Button("Cancel Download", role: .destructive) { app.cancel(job) }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(name(job)), \(statusText(job, index: index))")
        .accessibilityActions {
            if movable && index > 1 { Button("Move up") { app.moveDownload(job, to: index - 1) } }
            if movable && index < count - 1 { Button("Move down") { app.moveDownload(job, to: index + 1) } }
        }
    }

    @ViewBuilder private func status(_ job: JobRecord, index: Int) -> some View {
        if job.waiting == true {
            Text(statusText(job, index: index)).font(.caption).foregroundStyle(job.paused == true ? AnyShapeStyle(Spectral.amber) : AnyShapeStyle(.secondary))
        } else {
            PixelProgress(value: job.progress ?? 0).frame(height: 8)
        }
    }

    private func statusText(_ job: JobRecord, index: Int) -> String {
        if job.paused == true { return (job.progress ?? 0) > 0 ? "Paused at \(Int((job.progress ?? 0) * 100))%" : "Paused" }
        if job.waiting == true { return index <= 1 ? "Up next" : "Waiting · \(index) ahead" }
        return "Downloading · \(Int((job.progress ?? 0) * 100))%"
    }
}
