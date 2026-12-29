import GhostCore
import SwiftUI

/// The models this person likes on Hugging Face, for Discover's Liked filter and the hearts in its table.
@Observable @MainActor
final class LikedModels {
    /// Discover lists only these.
    var on = false
    /// Whose likes: the signed-in account's, or the username typed here once.
    private(set) var user: String?
    /// The name comes from the Hugging Face sign-in, not from what was typed.
    private(set) var signedIn = false
    private(set) var models: [HubModel] = []
    /// When each liked model was liked, by repository.
    private(set) var dates: [String: Date] = [:]
    private(set) var matching = 0
    private(set) var gone = 0
    private(set) var checkedAt: Date?
    private(set) var loading = false
    private(set) var problem: String?
    /// The latest request: a slower, older one must not land on top.
    private var turn = 0

    private static let key = "huggingFaceUser"

    /// Finds out whose likes to show.
    func findUser() async {
        if case .signedIn(let name, _) = await HubAccount.status(), HubLikes.validUser(name) { set(name, signedIn: true); return }
        let typed = UserDefaults.standard.string(forKey: Self.key).flatMap { HubLikes.validUser($0) ? $0 : nil }
        set(typed ?? (signedIn ? nil : user), signedIn: false)
    }

    private func set(_ name: String?, signedIn: Bool) {
        if name != user { forget() }
        user = name; self.signedIn = signedIn
    }

    private func forget() { turn += 1; models = []; dates = [:]; matching = 0; gone = 0; checkedAt = nil; loading = false; problem = nil }

    /// Reads the likes of whoever was typed, and keeps the name once Hugging Face knows it.
    func use(_ typed: String, keep: Bool = true, client: GhostClient?) async {
        guard let name = HubLikes.user(fromInput: typed) else { problem = "That isn't a Hugging Face username. It's the name in your profile's address."; return }
        forget()
        await load(as: name, client: client)
        guard problem == nil, checkedAt != nil else { return }
        user = name; signedIn = false
        if keep { UserDefaults.standard.set(name, forKey: Self.key) }
    }

    /// Asks for another username.
    func change() { UserDefaults.standard.removeObject(forKey: Self.key); set(nil, signedIn: false) }

    /// With a `limit` of 0, only which models are liked: enough for the hearts.
    func load(query: String = "", limit: Int = 100, refresh: Bool = false, client: GhostClient?) async {
        guard let user else { return }
        await load(as: user, query: query, limit: limit, refresh: refresh, client: client)
    }

    private func load(as name: String, query: String = "", limit: Int = 100, refresh: Bool = false, client: GhostClient?) async {
        guard let client else { return }
        turn += 1
        let mine = turn
        loading = limit > 0; problem = nil
        defer { if mine == turn { loading = false } }
        do {
            let r = try await client.hubLikes(user: name, query: query, limit: limit, refresh: refresh)
            guard mine == turn else { return }
            dates = Dictionary(r.likes.map { ($0.repo, $0.date) }, uniquingKeysWith: max)
            checkedAt = r.checkedAt
            if limit > 0 { models = r.models; matching = r.matching; gone = r.gone.count }
        } catch {
            // The hearts are an extra: not worth a word when they can't be read.
            if mine == turn, limit > 0, !Task.isCancelled { problem = error.localizedDescription }
        }
    }
}

/// In place of the table, until Ghost State knows whose likes to show.
struct LikedWho: View {
    @Environment(AppModel.self) private var app
    var onReady: () -> Void
    @State private var name = ""
    @State private var signingIn = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Show the models you like on Hugging Face").font(.headline)
            Text("Likes are public, so your username is enough.").foregroundStyle(Spectral.inkSecondary)
            HStack(spacing: 8) {
                TextField("Hugging Face username", text: $name).textFieldStyle(.roundedBorder).onSubmit(show)
                if app.liked.loading { ProgressView().controlSize(.small) }
                Button("Show Likes", action: show).buttonStyle(.borderedProminent)
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || app.liked.loading)
            }
            if let p = app.liked.problem { Text(p).font(.callout).foregroundStyle(Spectral.danger).fixedSize(horizontal: false, vertical: true) }
            HStack(spacing: 4) {
                Text("Or").foregroundStyle(Spectral.inkSecondary)
                Button("Sign In…") { signingIn = true }.buttonStyle(.plain).foregroundStyle(Spectral.cobalt)
                Text("and it finds your name by itself.").foregroundStyle(Spectral.inkSecondary)
            }
            .font(.callout)
        }
        .spectralCard(padding: 18)
        .frame(maxWidth: 440)
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .sheet(isPresented: $signingIn, onDismiss: { Task { await app.liked.findUser(); if app.liked.user != nil { onReady() } } }) { HuggingFaceSignIn() }
    }

    private func show() {
        guard !app.liked.loading else { return }
        Task { await app.liked.use(name, client: app.client) }
    }
}
