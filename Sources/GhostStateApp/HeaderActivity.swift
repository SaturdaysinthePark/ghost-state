import GhostCore
import SwiftUI

/// Header button with a dropdown of background work. Long-running jobs (downloads, starts,
/// installs) and problems stay pinned at the top; finished items sit below; "View all activity"
/// opens the full page.
struct HeaderActivity: View {
    @Environment(AppModel.self) private var app
    @State private var open = false
    @State private var dismissed: Set<String> = []
    @State private var updatesDismissed = false

    private static let shown: Set<String> = ["download", "install", "update", "join", "benchmark", "start"]

    private var jobs: [JobRecord] {
        let live = app.state?.jobs ?? []
        let ids = Set(live.map(\.id))
        return (live + app.activity.filter { !ids.contains($0.id) }).filter { Self.shown.contains($0.kind) }
    }
    private var running: [JobRecord] { jobs.filter { $0.status == .running }.sorted { $0.started < $1.started } }
    private func problems(_ now: Date) -> [JobRecord] {
        var out = jobs.filter { j in
            j.status == .failed && j.error != "Cancelled" && !dismissed.contains(j.id)
                && now.timeIntervalSince(j.finished ?? j.started) < 1800
        }
        if let c = crash(now) { out.insert(c, at: 0) }
        return out.sorted { ($0.finished ?? $0.started) > ($1.finished ?? $1.started) }
    }
    private func crash(_ now: Date) -> JobRecord? {
        guard let job = app.state?.jobs.first(where: { $0.kind == "crash" }), !dismissed.contains(job.id),
              now.timeIntervalSince(job.finished ?? job.started) < 30 * 60 else { return nil }
        if let engine = job.failure?.engineID, app.engines.first(where: { $0.id == engine })?.run != nil { return nil }
        return job
    }
    private func recent(excluding pinned: Set<String>) -> [JobRecord] {
        jobs.filter { $0.status != .running && !pinned.contains($0.id) }
            .sorted { ($0.finished ?? $0.started) > ($1.finished ?? $1.started) }
            .prefix(6).map { $0 }
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 5)) { ctx in
            let bad = problems(ctx.date)
            Button { open.toggle() } label: { icon(problem: !bad.isEmpty) }
                .help(running.isEmpty ? "Activity" : "\(running.count) running · click for details")
                // Its own name: inside the toolbar's single item VoiceOver otherwise read the
                // neighbouring Start a Model menu's label for it (UX O6).
                .accessibilityLabel(running.isEmpty ? (bad.isEmpty ? "Activity" : "Activity, \(bad.count) problem\(bad.count == 1 ? "" : "s")")
                                    : "Activity, \(running.count) running")
                .popover(isPresented: $open, arrowEdge: .bottom) { content(now: ctx.date) }
        }
    }

    // MARK: button

    @ViewBuilder private func icon(problem: Bool) -> some View {
        ZStack(alignment: .topTrailing) {
            if running.isEmpty {
                Image(systemName: "clock.arrow.circlepath")
            } else if running.count == 1, let p = running[0].progress {
                ProgressView(value: p).progressViewStyle(.circular).controlSize(.small)
            } else {
                ProgressView().controlSize(.small)
            }
            if problem {
                Circle().fill(Spectral.danger).frame(width: 8, height: 8).offset(x: 4, y: -3)
            }
        }
        .frame(width: 20, height: 20)
    }

    // MARK: dropdown

    private func content(now: Date) -> some View {
        let bad = problems(now)
        let pinned = Set(bad.map(\.id))
        let past = recent(excluding: pinned)
        let updates = app.updatesAvailable
        return VStack(alignment: .leading, spacing: 0) {
            if running.isEmpty && bad.isEmpty && past.isEmpty && (updates == 0 || updatesDismissed) {
                Text("Nothing running. Downloads, starts and installs show here.")
                    .font(.callout).foregroundStyle(.secondary).padding(16).frame(width: 340, alignment: .leading)
            }
            if !running.isEmpty || !bad.isEmpty {
                sectionTitle("In progress")
                ForEach(bad) { problemRow($0) }
                ForEach(running) { runningRow($0) }
            }
            if updates > 0, !updatesDismissed {
                Divider()
                HStack(spacing: 8) {
                    Image(systemName: "arrow.down.circle").foregroundStyle(Spectral.cobalt)
                    Text("\(updates) engine update\(updates == 1 ? "" : "s") available").font(.callout)
                    Spacer()
                    Button("View") { open = false; app.linkScreen = .engines }.controlSize(.small)
                    IconAction("Hide", systemImage: "xmark", size: 20) { updatesDismissed = true }
                }
                .padding(.horizontal, 14).padding(.vertical, 8)
            }
            if !past.isEmpty {
                Divider()
                sectionTitle("Recent")
                ForEach(past) { recentRow($0) }
            }
            Divider()
            Button {
                open = false; app.linkScreen = .activity
            } label: {
                HStack { Text("View all activity"); Spacer(); Image(systemName: "chevron.right").font(.caption) }
                    .padding(.horizontal, 14).padding(.vertical, 10).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .frame(width: 360)
        .padding(.top, 4)
    }

    private func sectionTitle(_ t: String) -> some View {
        Text(t.uppercased()).font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
            .padding(.horizontal, 14).padding(.top, 10).padding(.bottom, 4)
    }

    private func runningRow(_ j: JobRecord) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                VStack(alignment: .leading, spacing: 1) {
                    Text(j.label).font(.callout).lineLimit(1).truncationMode(.middle)
                    Text(detail(j)).font(.caption).foregroundStyle(.secondary).monospacedDigit()
                }
                Spacer(minLength: 0)
                if j.kind == "download" {
                    IconAction(j.paused == true ? "Resume" : "Pause", systemImage: j.paused == true ? "play.fill" : "pause.fill", size: 22) {
                        app.setPaused(j, j.paused != true)
                    }
                }
                IconAction("Cancel", systemImage: "xmark", tint: Spectral.danger, size: 22) { app.cancel(j) }
            }
            if let p = j.progress { PixelProgress(value: p).frame(height: 6) }
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
    }

    private func detail(_ j: JobRecord) -> String {
        if j.paused == true { return "Paused" }
        if j.waiting == true { return "Waiting in queue" }
        if let p = j.progress { return "\(Int(p * 100))%" }
        return "Running for \(Fmt.duration(j.elapsed()))"
    }

    /// A failed job or a crash, with the whole reason (the footer used to cut it to one line).
    private func problemRow(_ j: JobRecord) -> some View {
        let isCrash = j.kind == "crash"
        let lines = (j.error ?? "").split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        return VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: isCrash ? "exclamationmark.octagon.fill" : "exclamationmark.triangle.fill").foregroundStyle(Spectral.danger)
                VStack(alignment: .leading, spacing: 2) {
                    Text(isCrash ? "A model stopped unexpectedly" : "\(j.label) failed").font(.callout.weight(.medium))
                        .fixedSize(horizontal: false, vertical: true)
                    if let first = lines.first, !first.isEmpty {
                        Text(first).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if lines.count > 1 {
                        Text(lines.dropFirst().joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines))
                            .font(.caption2.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                            .lineLimit(6).padding(6).frame(maxWidth: .infinity, alignment: .leading)
                            .background(Spectral.inset, in: RoundedRectangle(cornerRadius: 6))
                    }
                }
                Spacer(minLength: 0)
                if isCrash, let f = j.failure, let engine = f.engineID, let model = f.modelID.flatMap(app.model(id:)) {
                    IconAction("Start again", systemImage: "arrow.clockwise", size: 22) { open = false; app.start(model, on: engine) }
                }
                IconAction("Dismiss", systemImage: "xmark", size: 22) { dismissed.insert(j.id) }
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
    }

    private func recentRow(_ j: JobRecord) -> some View {
        let cancelled = j.error == "Cancelled"
        let ok = j.status == .done
        return HStack(spacing: 8) {
            Image(systemName: ok ? "checkmark.circle.fill" : cancelled ? "minus.circle" : "exclamationmark.triangle.fill")
                .foregroundStyle(ok ? Spectral.ok : cancelled ? Spectral.inkTertiary : Spectral.danger)
            Text(j.label).font(.callout).lineLimit(1).truncationMode(.middle)
                .foregroundStyle(cancelled ? .secondary : .primary)
            Spacer(minLength: 8)
            Text((j.finished ?? j.started).formatted(.relative(presentation: .numeric, unitsStyle: .abbreviated)))
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 14).padding(.vertical, 5)
    }
}
