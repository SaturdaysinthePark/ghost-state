import GhostCore
import SwiftUI

/// "Start this model?": what it will do to memory (and to other apps), how fast it should answer,
/// how long it takes to load, and what stops first. Shown before any start from a button.
struct StartPreview: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openSettings) private var openSettings
    @AppStorage("skipStartPreview") private var skipWhenFits = false
    let pending: AppModel.PendingStart

    var body: some View {
        let m = pending.model
        let impact = app.impact(m, engineID: pending.engineID, options: pending.options)
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Start \(m.name)?").font(.title2.weight(.semibold)).lineLimit(2)
                Text(m.path.hasPrefix("apple://") ? "Built into macOS" : "On \(app.engineName(pending.engineID)) · \(Fmt.tokens(pending.options.contextTokens ?? 32768)) tokens of context")
                    .foregroundStyle(Spectral.inkSecondary)
            }
            if m.path.hasPrefix("apple://") {
                // Apple's model: nothing to weigh up. macOS runs it, outside Ghost State's memory figures.
                VStack(spacing: 0) {
                    row("apple.logo", "Memory", value: "Run by macOS", detail: "Apple's model runs in macOS's own process, so it isn't counted here and doesn't stop other models.")
                    divider
                    row("text.alignleft", "Holds", value: "\(Fmt.tokens(m.contextLength ?? 4096)) tokens", detail: "Prompt and answer together.")
                }
                .background(Spectral.inset, in: RoundedRectangle(cornerRadius: Spectral.Radius.inner, style: .continuous))
            } else if let i = impact {
                VStack(spacing: 0) {
                    row("memorychip", "Memory", value: "Uses about \(gib(i.fit.totalBytes))",
                        detail: "Model \(gib(i.fit.weightsBytes)) in memory, context \(gib(i.fit.contextBytes)), working \(gib(i.fit.overheadBytes))")
                    divider
                    afterRow(i)
                    if let s = i.stops {
                        divider
                        row("stop.circle", "Stops first", value: s.name, detail: "Frees about \(gib(s.bytes)) for this model")
                    }
                    divider
                    speedRow(i)
                    divider
                    row("clock", "Loading", value: "About \(Int(i.loadSeconds.rounded())) seconds",
                        detail: i.loadMeasured ? "As long as it took last time" : "Reading \(Fmt.disk(i.fit.weightsBytes)) from disk; quicker if it ran recently")
                }
                .background(Spectral.inset, in: RoundedRectangle(cornerRadius: Spectral.Radius.inner, style: .continuous))
                if let need = app.shortfall(i.fit) { QuitSuggestion(need: need, fit: i.fit) }
            } else {
                ProgressView().controlSize(.small)
            }
            Toggle("Start right away when a model fits easily", isOn: $skipWhenFits)
                .toggleStyle(.checkbox).font(.callout).foregroundStyle(Spectral.inkSecondary)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(startTitle(impact)) {
                    app.start(m, on: pending.engineID, options: pending.options)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .tint(impact?.fit.verdict == .fits || impact == nil ? Spectral.cobalt : Spectral.amber)
            }
        }
        .padding(24)
        .frame(width: 560)
        .task { if app.appsUpdated.map({ Date().timeIntervalSince($0) > 15 }) ?? true { await app.refreshApps() } }
    }

    private func startTitle(_ i: StartImpact?) -> String {
        switch i?.fit.verdict {
        case .tight?: "Start Anyway"
        case .tooBig?: "Try Anyway"
        default: "Start"
        }
    }

    @ViewBuilder private func afterRow(_ i: StartImpact) -> some View {
        switch i.fit.verdict {
        case .fits:
            row("checkmark.circle", "After it starts", value: "About \(gib(i.leftBytes)) left free", tint: Spectral.ok,
                detail: "\(gib(i.fit.budgetBytes)) is free now\(i.stops == nil ? "" : ", counting what stopping the other model frees"). Other apps are not affected.")
        case .tight:
            row("exclamationmark.triangle", "After it starts", value: "Short by about \(gib(-i.leftBytes))", tint: Spectral.amber,
                detail: "macOS will compress or swap other apps' memory to make room: they may be slow to switch back to, and the model's first answers slower.")
        case .tooBig:
            row("xmark.octagon", "After it starts", value: "Does not fit", tint: Spectral.danger, detail: i.fit.message)
            if i.fit.overGPULimit == true { Button("GPU Memory Limit…") { app.settingsPane = .memory; openSettings() }.controlSize(.small).padding(.leading, 44).padding(.bottom, 10) }
        }
    }

    @ViewBuilder private func speedRow(_ i: StartImpact) -> some View {
        let tight = i.fit.verdict != .fits
        if let s = i.speed {
            let source: String = switch s.source {
            case .measured: "Measured with a benchmark" + (s.date.map { ", " + $0.formatted(.relative(presentation: .named)) } ?? "")
            case .observed: "From its recent answers to tools"
            case .estimated: "Estimated from how fast this Mac runs your other models"
            }
            row("speedometer", "Speed", value: (s.source == .estimated ? "About " : "") + s.text,
                detail: source + (tight ? ". Slower while memory is short." : "."))
        } else {
            row("speedometer", "Speed", value: "Not measured yet",
                detail: "Run a benchmark once it starts (Overview › Benchmark) and Ghost State will remember it.")
        }
    }

    private var divider: some View { Rectangle().fill(Spectral.hairline).frame(height: 1).padding(.leading, 44) }

    private func row(_ symbol: String, _ title: String, value: String, tint: Color = Spectral.inkSecondary, detail: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol).foregroundStyle(tint).frame(width: 20).padding(.top, 2)
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline) {
                    Text(title).foregroundStyle(Spectral.inkSecondary)
                    Spacer()
                    Text(value).font(.callout.weight(.semibold)).foregroundStyle(tint == Spectral.inkSecondary ? Spectral.ink : tint)
                        .multilineTextAlignment(.trailing)
                }
                Text(detail).font(.caption).foregroundStyle(Spectral.inkTertiary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .font(.callout)
        .padding(.horizontal, 12).padding(.vertical, 10)
        .accessibilityElement(children: .combine)
    }

    private func gib(_ b: Int64) -> String { Fmt.memory(UInt64(max(0, b))) }
}
