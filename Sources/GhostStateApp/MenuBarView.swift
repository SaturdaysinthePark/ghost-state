import GhostCore
import SwiftUI

/// The menu bar panel: memory at a glance, the running model, and quick starts.
struct MenuBarView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Ghost State").font(.headline)
                Spacer()
                if app.isBusy { ProgressView().controlSize(.small) }
            }

            if let s = app.state {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Memory").foregroundStyle(.secondary)
                        Spacer()
                        Text("\(Fmt.memory((app.memory ?? s.system).availableBytes)) free of \(ByteFormat.macMemory((app.memory ?? s.system).totalBytes))").monospacedDigit()
                    }
                    MemoryBar(memory: app.memory ?? s.system, height: 8)
                    if (app.memory ?? s.system).swapUsedGB > 0.5 || (app.memory ?? s.system).pressure != .normal {
                        Text("Swap \(Fmt.memory((app.memory ?? s.system).swapUsedBytes)) · pressure \((app.memory ?? s.system).pressure.label.lowercased())")
                            .font(.caption).foregroundStyle((app.memory ?? s.system).pressure.color)
                    }
                }
                .font(.callout)

                Divider()

                if let e = app.engines.first(where: { $0.status == .starting }) {
                    // A start in progress can be cancelled from here too, not only from Overview (LIFE-03).
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Starting \(e.run.map { ModelNames.title(name: $0.modelName) } ?? "a model")").font(.callout.weight(.medium)).lineLimit(2)
                            Text("on \(e.name)").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Cancel") { app.stop(e.id) }.controlSize(.small)
                            .help("Stops \(e.name) and frees what it has loaded so far")
                    }
                } else if !app.runningEngines.isEmpty {
                    ForEach(app.runningEngines) { e in if let run = e.run {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            StatusPill(text: e.status.label, color: e.status.color, pulsing: e.status != .running)
                            Text(e.name).foregroundStyle(.secondary)
                        }
                        Text(ModelNames.title(name: run.modelName)).font(.callout.weight(.medium)).lineLimit(2).help(run.modelName)
                        HStack(spacing: 6) {
                            Text(verbatim: "127.0.0.1:\(run.port)").font(.caption.monospaced()).foregroundStyle(.secondary)
                            CopyButton(text: "http://127.0.0.1:\(run.port)/v1")
                            Spacer()
                            if let b = app.latestBenchmark(engineID: e.id, modelID: run.modelID) {
                                Text(Fmt.tps(b.tokensPerSecond)).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        HStack {
                            if let web = e.webURL, let url = URL(string: web) {
                                Link("Open \(e.name)", destination: url)
                            } else {
                                IconAction("Benchmark", systemImage: "speedometer", tint: Spectral.cyan, size: 24) { app.benchmark(e.id) }.disabled(e.status != .running || app.isEngineWorkBusy)
                            }
                            Spacer()
                            IconAction("Stop \(e.run?.modelName ?? e.name)", systemImage: "stop.fill", tint: Spectral.danger, size: 24) { app.stop(e.id) }.disabled(e.status == .stopping)
                        }
                        .controlSize(.small)
                    }
                    } }
                } else {
                    Text("No model running").foregroundStyle(.secondary).font(.callout)
                    // Favorites, then recent, then the smallest; each with whether it fits now (UX B1).
                    ForEach(app.quickStartModels.prefix(5)) { m in
                        HStack {
                            FitDot(verdict: app.fitVerdict(m))
                            Text(ModelNames.title(m)).lineLimit(1).truncationMode(.middle).font(.callout).help(m.name)
                            Spacer()
                            StartButton(model: m, size: 24)
                        }
                    }
                }

                if let failed = s.jobs.first, failed.status == .failed, Date().timeIntervalSince(failed.finished ?? .distantPast) < 300 {
                    Label(failed.error.map { String($0.split(separator: "\n").first ?? "") } ?? failed.label,
                          systemImage: "exclamationmark.triangle")
                        .font(.caption).foregroundStyle(.red).lineLimit(3)
                }
            } else {
                ConnectionCard()
            }

            Divider()
            HStack {
                Button("Open Ghost State") {
                    openWindow(id: "main")
                    NSApp.activate()
                }
                Spacer()
                Menu {
                    Button("Quit, keep models running") { NSApp.terminate(nil) }
                    Button("Stop models and quit") {
                        Task { await app.stopAll(); NSApp.terminate(nil) }
                    }
                } label: {
                    Text("Quit")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
            }
            .controlSize(.small)
        }
        .padding(14)
        .frame(width: 320)
    }
}

/// The menu bar icon: a filled glyph while a model is loaded.
struct MenuBarIcon: View {
    @Environment(AppModel.self) private var app
    var body: some View {
        let running = app.runningEngine != nil
        Image(systemName: running ? "brain.head.profile.fill" : "brain.head.profile")
            .symbolEffect(.pulse, isActive: app.isBusy)
            .accessibilityLabel(running ? "Ghost State: model running" : "Ghost State")
    }
}

/// A small dot for whether a model fits in memory now: green, amber or red; grey when unknown.
struct FitDot: View {
    let verdict: FitEstimate.Verdict?
    var body: some View {
        let (color, words): (Color, String) = switch verdict {
        case .fits?: (Spectral.ok, "Fits in memory now")
        case .tight?: (Spectral.amber, "Fits if you close apps")
        case .tooBig?: (Spectral.danger, "Too big for this Mac right now")
        case nil: (Spectral.inkTertiary, "Fit not known")
        }
        Circle().fill(color).frame(width: 7, height: 7)
            .help(words)
            .accessibilityLabel(words)
    }
}
