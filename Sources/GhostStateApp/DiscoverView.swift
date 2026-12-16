import GhostCore
import SwiftUI

/// Find GGUF models on Hugging Face, see which download fits this Mac, and download it.
struct DiscoverView: View {
    @Environment(AppModel.self) private var app
    @State private var query = ""
    @State private var results: [HubModel] = []
    @State private var searching = false
    @State private var selected: String?
    @State private var choices: [HubChoice] = []
    @State private var loadingChoices = false

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                HStack {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Search Hugging Face (e.g. qwen3 coder)", text: $query)
                        .textFieldStyle(.plain)
                        .onSubmit { Task { await search() } }
                    if searching { ProgressView().controlSize(.small) }
                }
                .padding(10)
                .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 8))
                .padding(12)
                List(results, selection: $selected) { m in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(m.id).lineLimit(1).truncationMode(.middle)
                        HStack(spacing: 8) {
                            if let d = m.downloads { Label(Self.count(d), systemImage: "arrow.down.circle") }
                            if let l = m.likes { Label(Self.count(l), systemImage: "heart") }
                            if m.gated == true { Label("Gated", systemImage: "lock").foregroundStyle(.orange) }
                        }
                        .font(.caption).foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 2)
                    .tag(m.id)
                }
                .overlay {
                    if results.isEmpty && !searching {
                        EmptyState(title: "Discover models", systemImage: "sparkle.magnifyingglass",
                                   message: "Search Hugging Face for GGUF models. Ghost State shows which downloads fit this Mac before you download.")
                    }
                }
            }
            .frame(width: 360)
            Divider()
            Group {
                if let repo = selected {
                    ChoicesView(repo: repo, choices: choices, loading: loadingChoices)
                } else {
                    EmptyState(title: "Choose a model", systemImage: "square.and.arrow.down",
                               message: "Pick a search result to see its sizes and quantizations.")
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .navigationTitle("Discover")
        .onChange(of: selected) { Task { await loadChoices() } }
        .onChange(of: app.runningJobs.count) { if selected != nil { Task { await loadChoices() } } }
    }

    static func count(_ n: Int) -> String {
        n >= 1_000_000 ? String(format: "%.1fM", Double(n) / 1e6) : n >= 1000 ? "\(n / 1000)K" : "\(n)"
    }

    private func search() async {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return }
        searching = true
        results = await app.hubSearch(q)
        searching = false
        selected = results.first?.id
    }

    private func loadChoices() async {
        guard let repo = selected else { choices = []; return }
        loadingChoices = true
        let c = await app.hubChoices(repo)
        if selected == repo { choices = c }
        loadingChoices = false
    }
}

struct ChoicesView: View {
    @Environment(AppModel.self) private var app
    let repo: String
    let choices: [HubChoice]
    let loading: Bool

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text(repo).font(.title3.weight(.semibold)).textSelection(.enabled)
                    Spacer()
                    if let url = URL(string: "https://huggingface.co/\(repo)") { Link("Model page", destination: url) }
                }
                Text("Smaller quantizations use less memory and run faster; larger ones are more accurate. Q4_K_M is a good default.")
                    .font(.callout).foregroundStyle(.secondary)
                if loading && choices.isEmpty { ProgressView() }
                if !loading && choices.isEmpty { Text("No GGUF files in this repository.").foregroundStyle(.secondary) }
                ForEach(choices, id: \.variant.name) { ch in
                    HStack(alignment: .top, spacing: 12) {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(ch.variant.name).font(.headline)
                                if !ch.variant.quant.isEmpty { Text(ch.variant.quant).font(.caption.monospaced()).foregroundStyle(.secondary) }
                            }
                            Text("\(Fmt.bytes(ch.variant.totalBytes))\(ch.variant.files.count > 1 ? " · \(ch.variant.files.count) files" : "")")
                                .font(.caption).foregroundStyle(.secondary)
                            FitLine(fit: ch.fit)
                        }
                        Spacer()
                        if ch.downloaded {
                            Label("Downloaded", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                        } else if let job = app.runningJobs.first(where: { $0.kind == "download" && $0.label.hasSuffix(ch.variant.name) }) {
                            ProgressView(value: job.progress ?? 0).frame(width: 120)
                        } else {
                            Button("Download") { app.download(repo: repo, variant: ch.variant.name) }
                                .disabled(app.runningJobs.contains { $0.kind == "download" })
                        }
                    }
                    .glassCard(cornerRadius: 12, padding: 12)
                }
                Text("Downloads go to ~/.ghoststate/models, resume if interrupted, and are checked against Hugging Face's checksums.")
                    .font(.caption).foregroundStyle(.tertiary)
            }
            .padding(16)
        }
    }
}
