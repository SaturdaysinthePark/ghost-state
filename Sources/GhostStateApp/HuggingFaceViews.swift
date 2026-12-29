import GhostCore
import SwiftUI

/// On a gated model's card: whether this Mac may download it, and the next step when it may not.
struct GatedAccessRow: View {
    let model: HubModel
    @State private var access: HubAccount.Access?
    @State private var signingIn = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: access == .granted ? "lock.open" : "lock").foregroundStyle(access == .granted ? Spectral.ok : Spectral.amber)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.callout.weight(.medium))
                if let detail { Text(detail).font(.caption).foregroundStyle(Spectral.inkSecondary).fixedSize(horizontal: false, vertical: true) }
            }
            Spacer()
            switch access {
            case nil: ProgressView().controlSize(.small)
            case .granted?: EmptyView()
            case .signInNeeded?: Button("Sign In…") { signingIn = true }
            case .licenceNeeded?, .unknown?:
                if let url = URL(string: "https://huggingface.co/\(model.id)") { Link("Open Its Page", destination: url) }
                Button("Check Again") { Task { await check() } }
            }
        }
        .padding(12)
        .background((access == .granted ? Spectral.ok : Spectral.amber).opacity(0.07), in: RoundedRectangle(cornerRadius: Spectral.Radius.inner, style: .continuous))
        .task(id: model.id) { await check() }
        .sheet(isPresented: $signingIn, onDismiss: { Task { await check() } }) { HuggingFaceSignIn() }
    }

    private func check() async { access = nil; access = await HubAccount.access(repo: model.id) }

    private var title: String {
        switch access {
        case nil: "Checking your access to this model…"
        case .granted?: "You have access to this model"
        case .signInNeeded?: "This model needs a Hugging Face account"
        case .licenceNeeded?: "Accept this model's terms on its page first"
        case .unknown?: "Could not check your access to this model"
        }
    }
    private var detail: String? {
        switch access {
        case .signInNeeded?: "Its publisher asks you to accept terms before downloading. Sign in, then accept them on its page."
        case .licenceNeeded?: "Some publishers approve requests by hand, which can take a while."
        default: nil
        }
    }
}

/// Paste a token, check it with Hugging Face, keep it.
struct HuggingFaceSignIn: View {
    @Environment(\.dismiss) private var dismiss
    @State private var token = ""
    @State private var problem: String?
    @State private var checking = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Sign in to Hugging Face").font(.title3.weight(.semibold))
            Text("Make a token with **Read** access on Hugging Face, then paste it here. Ghost State uses it only to download models that need an account.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Link(destination: HubAccount.newTokenPage) { Label("Make a Token on huggingface.co", systemImage: "arrow.up.right.square") }
            SecureField("hf_…", text: $token).textFieldStyle(.roundedBorder).onSubmit(signIn).accessibilityLabel("Hugging Face token")
            if let problem { Text(problem).font(.callout).foregroundStyle(Spectral.danger).fixedSize(horizontal: false, vertical: true) }
            Text("Kept in \(Fmt.path(HubAccount.file().path)), where Hugging Face's own tools keep it, readable only by you.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                if checking { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Sign In", action: signIn).buttonStyle(.borderedProminent).disabled(token.isEmpty || checking).keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 440)
    }

    private func signIn() {
        guard !token.isEmpty, !checking else { return }
        checking = true; problem = nil
        Task {
            do { _ = try await HubAccount.signIn(token: token); token = ""; dismiss() }
            catch { problem = error.localizedDescription }
            checking = false
        }
    }
}

/// Settings › Hugging Face: who is signed in, and signing in or out.
struct HuggingFaceSettings: View {
    /// Asked for by Settings, whose sidebar shows it too.
    @Binding var status: HubAccount.Status?
    @State private var signingIn = false
    @State private var confirmOut = false

    var body: some View {
        Section("Account") {
            LabeledContent {
                switch status {
                case nil: ProgressView().controlSize(.small)
                case .signedIn(_, true)?: EmptyView()
                case .signedIn?, .unchecked?: Button("Sign Out…") { confirmOut = true }
                case .refused?, .signedOut?: Button("Sign In…") { signingIn = true }
                }
            } label: {
                Text(title)
                Text("Only needed for models whose publisher asks you to accept terms, and to see your likes in Discover.")
            }
        }
        .sheet(isPresented: $signingIn, onDismiss: refresh) { HuggingFaceSignIn() }
        .confirmationDialog("Sign out of Hugging Face on this Mac?", isPresented: $confirmOut) {
            Button("Sign Out", role: .destructive) { try? HubAccount.signOut(); refresh() }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Other tools that use the same sign-in (hf, MLX and others) are signed out too. The token itself stays valid until you delete it on huggingface.co.") }
    }

    private func refresh() { Task { status = await HubAccount.status() } }
    private var title: String {
        switch status {
        case nil: "Checking…"
        case .signedOut?: "Not signed in"
        case .signedIn(let name, let fixed)?: "Signed in as \(name)" + (fixed ? " (from HF_TOKEN)" : "")
        case .refused?: "Hugging Face no longer accepts the saved sign-in"
        case .unchecked?: "Signed in (couldn't reach Hugging Face to check)"
        }
    }
}
