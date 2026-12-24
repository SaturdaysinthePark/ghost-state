import AppKit
import GhostCore
import SwiftUI

/// "What's using memory": one dot bar by kind of app, then the biggest apps with how long since
/// each was used and a polite Quit. Refreshes every 10 seconds while on screen.
struct AppsMemoryCard: View {
    @Environment(AppModel.self) private var app
    @State private var showAll = false

    private var figures: String {
        "Activity Monitor's figures. They include memory macOS has compressed, so they add up to more than Apps on the Memory card. Quitting an app frees about \(Int(app.reclaimShare * 100))% of its figure right now."
    }

    var body: some View {
        let apps = app.appUsage
        let cats = AppMemory.byCategory(apps)
        let shown = Array(apps.filter { $0.bundlePath != nil }.prefix(showAll ? 20 : 6))
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                CardTitle(title: "What's using memory", systemImage: "square.stack.3d.up").help(figures)
                Spacer()
                if let t = app.appsUpdated {
                    Text("Updated \(t.formatted(date: .omitted, time: .shortened))").font(.caption).foregroundStyle(Spectral.inkTertiary)
                }
            }
            if apps.isEmpty {
                ProgressView().controlSize(.small)
            } else {
                HalftoneBar(segments: segments(cats))
                FlowRow(spacing: 14) {
                    ForEach(cats, id: \.0) { c, b in LegendItem(name: c.title, value: Fmt.memory(b), color: Self.color(c), info: figures) }
                    if let models = modelsBytes, models > 0 {
                        LegendItem(name: modelsOnDisk ? "Models (partly on disk)" : "Models", value: Fmt.memory(models), color: MemoryTint.models, info: "The models running now: their weights, context and working memory.")
                    }
                    if let wired = wiredBytes, wired > 0 {
                        LegendItem(name: "macOS itself", value: Fmt.memory(Int64(wired)), color: Self.macOSColor,
                                   info: "Wired memory: the kernel, graphics and system extensions. No app owns it and nothing can quit it.")
                    }
                }
                let background = AppMemory.biggestBackground(apps)
                if !background.isEmpty {
                    Text("Biggest background processes: " + background.map { "\($0.name) \(Fmt.memory(Int64($0.bytes)))" }.joined(separator: " · "))
                        .font(.caption).foregroundStyle(Spectral.inkSecondary).lineLimit(2)
                        .help("Processes outside any app: system services, and agents such as security or management software. Some run as another user and can't be quit from here.")
                }
                VStack(spacing: 0) {
                    ForEach(Array(shown.enumerated()), id: \.element.id) { i, a in
                        if i > 0 { Rectangle().fill(Spectral.hairline).frame(height: 1) }
                        AppRow(usage: a).padding(.vertical, 7)
                    }
                }
                HStack {
                    Spacer()
                    if apps.filter({ $0.bundlePath != nil }).count > 6 {
                        Button(showAll ? "Show Fewer" : "Show More") { withAnimation(Spectral.quick) { showAll.toggle() } }
                            .buttonStyle(.borderless)
                    }
                }
            }
        }
        .spectralCard(padding: 20)
        .task {
            while !Task.isCancelled {
                await app.refreshApps()
                try? await Task.sleep(for: .seconds(10))
            }
        }
    }

    private var modelsBytes: UInt64? { app.engines.compactMap(\.footprintBytes).reduce(0, +) }
    /// The bar's wired share: the same figure the legend names.
    private var wiredBytes: UInt64? {
        guard let m = app.memory else { return nil }
        // A model's mapped weights are wired while it runs; they are counted as the model.
        let models = app.engines.reduce(UInt64(0)) { sum, e in
            guard let f = e.footprintBytes, let k = e.workingBytes else { return sum }
            return sum + (f > k ? f - k : 0)
        }
        let wired = m.wiredBytes > models ? m.wiredBytes - models : 0
        return min(wired, m.totalBytes - min(m.totalBytes, m.availableBytes))
    }
    static let macOSColor = MemoryTint.macOS   // models and macOS look as they do on the Memory card

    /// Memory in use right now (what is not free).
    private var inUse: Double { app.memory.map { Double($0.totalBytes) - Double($0.availableBytes) } ?? 0 }
    /// A model's figure counts memory macOS has swapped out; when it is more than is in use, part is on disk.
    private var modelsOnDisk: Bool { Double(modelsBytes ?? 0) > inUse * 0.9 }

    /// The bar is what is in use: each kind's share of the apps' total, scaled to memory in use.
    private func segments(_ cats: [(AppCategory, UInt64)]) -> [HalftoneBar.Segment] {
        guard let m = app.memory else { return [] }
        let total = Double(m.totalBytes)
        // Everyone's figures (models' included) count memory macOS compressed or swapped to disk, so
        // together they add up to more than is in use: share what is in use out in proportion.
        let used = total - Double(m.availableBytes)
        let wired = min(Double(wiredBytes ?? 0), used)
        let models = Double(modelsBytes ?? 0)
        let sum = models + Double(cats.reduce(UInt64(0)) { $0 + $1.1 })
        let scale = sum > 0 ? max(0, used - wired) / sum : 0
        var out: [HalftoneBar.Segment] = [.init(fraction: models * scale / total, color: MemoryTint.models)]
        for (c, b) in cats { out.append(.init(fraction: Double(b) * scale / total, color: Self.color(c))) }
        out.append(.init(fraction: wired / total, color: Self.macOSColor))
        return out
    }

    static func color(_ c: AppCategory) -> Color {
        switch c {
        case .browsers: Spectral.rose
        case .office: Spectral.amber
        case .communication: Spectral.cyan
        case .creative: Spectral.dynamic(light: Spectral.hex(0x74841A), dark: Spectral.hex(0xC5D86D))
        case .developer: Spectral.mint
        case .other: Spectral.inkSecondary
        case .background: Spectral.inkTertiary
        }
    }
}

/// One app: icon, name, kind, how long since it was used, its memory, and Quit.
struct AppRow: View {
    @Environment(AppModel.self) private var app
    let usage: AppUsage
    var compact = false

    var body: some View {
        let kept = usage.bundleID.map { app.keepApps.contains($0) } ?? false
        HStack(spacing: 10) {
            if let path = usage.bundlePath {
                Image(nsImage: NSWorkspace.shared.icon(forFile: path)).resizable().frame(width: 22, height: 22)
            }
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(usage.name).lineLimit(1)
                    if kept { Image(systemName: "pin.fill").font(.caption2).foregroundStyle(Spectral.inkTertiary).help("You keep this one: never suggested") }
                }
                if !compact {
                    Text(detail).font(.caption).foregroundStyle(Spectral.inkTertiary).lineLimit(1)
                }
            }
            Spacer()
            // In a suggestion, what quitting frees, so the rows add up to the sentence above them.
            Text(compact ? "frees " + Fmt.memory(app.reclaimable(usage)) : Fmt.memory(usage.bytes))
                .font(.callout.monospaced()).foregroundStyle(Spectral.inkSecondary)
                .help(compact ? "Activity Monitor shows \(Fmt.memory(usage.bytes)), counting memory macOS has compressed." : "")
            if canQuit {
                Button("Quit") { app.quit(usage) }
                    .controlSize(.small)
                    .help("Asks \(usage.name) to quit, as its own Quit command does: it can ask you to save first. Frees about \(Fmt.memory(app.reclaimable(usage))).")
            }
        }
        .font(.callout)
        .contextMenu {
            if usage.bundleID != nil {
                Button(kept ? "Allow Suggesting \(usage.name)" : "Never Suggest Quitting \(usage.name)") { app.setKeep(usage, !kept) }
            }
            if let p = usage.bundlePath { Button("Show in Finder") { app.reveal(p) } }
        }
        .accessibilityElement(children: .combine)
    }

    private var canQuit: Bool {
        guard let id = usage.bundleID, id != Bundle.main.bundleIdentifier else { return false }
        return NSRunningApplication.runningApplications(withBundleIdentifier: id).contains { $0.activationPolicy == .regular }
    }

    private var detail: String {
        var parts = [usage.category.title]
        if let id = usage.bundleID {
            if NSWorkspace.shared.frontmostApplication?.bundleIdentifier == id { parts.append("in use now") }
            else if let t = app.appLastActive[id] { parts.append("used " + t.formatted(.relative(presentation: .named))) }
        }
        if usage.processCount > 1 { parts.append("\(usage.processCount) processes") }
        return parts.joined(separator: " · ")
    }
}

/// Under a "doesn't fit" verdict: which apps to quit to make room, when quitting would be enough.
struct QuitSuggestion: View {
    @Environment(AppModel.self) private var app
    let need: UInt64
    let fit: FitEstimate

    var body: some View {
        let apps = app.quitSuggestions(need: need)
        let frees = apps.reduce(UInt64(0)) { $0 + app.reclaimable($1) }
        if !apps.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Label {
                    Text(QuitAdvice.sentence(names: AppModel.names(apps), frees: frees, need: need, fit: fit))
                        .fixedSize(horizontal: false, vertical: true)
                } icon: { Image(systemName: "lightbulb").foregroundStyle(Spectral.amber) }
                .font(.callout)
                ForEach(apps) { a in AppRow(usage: a, compact: true) }
                if apps.count > 1 {
                    Button("Quit All \(apps.count)") { apps.forEach(app.quit) }.controlSize(.small)
                        .help("Each app may ask you to save first")
                }
            }
            .padding(12)
            .background(Spectral.amber.opacity(0.08), in: RoundedRectangle(cornerRadius: Spectral.Radius.inner, style: .continuous))
        }
    }
}

/// The fit verdict, plus what to quit when that would make it fit. Reads app memory when first shown.
struct FitAdvice: View {
    @Environment(AppModel.self) private var app
    let fit: FitEstimate

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            FitLine(fit: fit)
            if let need = app.shortfall(fit) { QuitSuggestion(need: need, fit: fit) }
        }
        .task(id: fit.verdict) {
            if fit.verdict != .fits, app.appsUpdated.map({ Date().timeIntervalSince($0) > 15 }) ?? true { await app.refreshApps() }
        }
    }
}

/// On Overview while memory is short and a model runs: what quitting would free.
struct PressureBanner: View {
    @Environment(AppModel.self) private var app
    let notice: AppModel.PressureNotice

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Image(systemName: "gauge.with.dots.needle.67percent").foregroundStyle(Spectral.danger).font(.title3)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Memory is short while \(notice.model) runs").font(.callout.weight(.semibold))
                    Text("macOS is compressing and swapping, which slows the model. Quitting apps you are not using would free about \(Fmt.memory(notice.freesBytes)).")
                        .font(.caption).foregroundStyle(Spectral.inkSecondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            ForEach(notice.apps) { a in AppRow(usage: a, compact: true) }
        }
        .spectralCard(padding: 14, radius: Spectral.Radius.inner)
        .overlay(RoundedRectangle(cornerRadius: Spectral.Radius.inner, style: .continuous).strokeBorder(Spectral.danger.opacity(0.35)))
    }
}

/// Tools waiting for a different model while the one in memory finishes its answers.
struct WaitingBanner: View {
    let waiting: [WaitingRequest]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(waiting) { w in
                HStack(spacing: 12) {
                    Image(systemName: "hourglass").foregroundStyle(Spectral.amber).font(.title3)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(w.tool) is waiting for \(w.model)").font(.callout.weight(.semibold))
                        Text("\(w.busyModel) is finishing \(w.busyRequests == 1 ? "an answer" : "\(w.busyRequests) answers") first, so it isn't cut off. Ghost State switches models after that, or after 2 minutes at most.")
                            .font(.caption).foregroundStyle(Spectral.inkSecondary).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer()
                    Text(w.since, style: .timer).font(.callout.monospacedDigit()).foregroundStyle(Spectral.inkTertiary)
                }
                .accessibilityElement(children: .combine)
            }
        }
        .spectralCard(padding: 14, radius: Spectral.Radius.inner)
        .overlay(RoundedRectangle(cornerRadius: Spectral.Radius.inner, style: .continuous).strokeBorder(Spectral.amber.opacity(0.35)))
    }
}
