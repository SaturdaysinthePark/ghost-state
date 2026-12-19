import GhostCore
import SwiftUI

/// On Overview after a running model stopped on its own: what happened, in plain words, and a way
/// to start it again. Shown for half an hour, until it runs again, or until dismissed.
struct CrashBanner: View {
    @Environment(AppModel.self) private var app
    @State private var dismissed: Set<String> = []
    @State private var expanded = false

    /// The newest crash still worth showing.
    private var crash: JobRecord? {
        guard let job = app.state?.jobs.first(where: { $0.kind == "crash" }), !dismissed.contains(job.id),
              Date().timeIntervalSince(job.finished ?? job.started) < 30 * 60 else { return nil }
        if let engine = job.failure?.engineID, app.engines.first(where: { $0.id == engine })?.run != nil { return nil }
        return job
    }

    var body: some View {
        if let job = crash {
            let lines = (job.error ?? "").split(separator: "\n", omittingEmptySubsequences: false)
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "exclamationmark.octagon.fill").foregroundStyle(Spectral.danger).font(.title3)
                VStack(alignment: .leading, spacing: 4) {
                    Text(lines.first.map(String.init) ?? job.label).font(.callout.weight(.semibold))
                        .fixedSize(horizontal: false, vertical: true)
                    if lines.count > 1 {
                        Text(String(lines[1])).font(.caption).foregroundStyle(Spectral.inkSecondary).fixedSize(horizontal: false, vertical: true)
                    }
                    if expanded, lines.count > 2 {
                        Text(lines.dropFirst(2).joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines))
                            .font(.caption.monospaced()).foregroundStyle(Spectral.inkSecondary).textSelection(.enabled)
                            .padding(8).background(Spectral.inset, in: RoundedRectangle(cornerRadius: 6))
                    }
                    if lines.count > 2 {
                        Button(expanded ? "Hide the engine's output" : "Show the engine's output") { expanded.toggle() }
                            .buttonStyle(.link).font(.caption)
                    }
                }
                Spacer()
                if let f = job.failure, let engine = f.engineID, let model = f.modelID.flatMap(app.model(id:)) {
                    Button("Start Again") { app.start(model, on: engine) }.buttonStyle(.borderedProminent)
                }
                Button("Dismiss") { dismissed.insert(job.id) }
            }
            .spectralCard(padding: 14, radius: Spectral.Radius.inner)
        }
    }
}
