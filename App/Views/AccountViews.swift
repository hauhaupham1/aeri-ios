import SwiftUI
import WebKit

/// Google's own sign-in page. The app never sees the password: only the session YouTube
/// leaves behind once it's done, as Aeri on a computer does.
struct SignInView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var finishing = false
    @State private var problem: String?
    @State private var host = "accounts.google.com"

    var body: some View {
        NavigationStack {
            ZStack {
                if let problem {
                    ContentUnavailableView {
                        Label("Couldn't sign in", systemImage: "exclamationmark.triangle")
                    } description: { Text(problem) } actions: { Button("Try again") { self.problem = nil }.buttonStyle(.borderedProminent) }
                } else {
                    GooglePage(host: $host, done: finish).opacity(finishing ? 0 : 1).ignoresSafeArea(edges: .bottom)
                    if finishing { ProgressView("Getting your library…").controlSize(.large) }
                }
            }
            .navigationTitle(host)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
        .interactiveDismissDisabled()
        .preferredColorScheme(.dark)
    }

    private func finish(_ cookie: String) {
        guard !finishing else { return }
        finishing = true
        Task {
            do {
                try await Account.shared.signIn(cookie)
                dismiss()
            } catch {
                problem = error.localizedDescription
                finishing = false
            }
        }
    }
}

private struct GooglePage: UIViewRepresentable {
    @Binding var host: String
    var done: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> WKWebView {
        let c = WKWebViewConfiguration()
        // Nothing of the page's is kept: the session lives on in the app alone.
        c.websiteDataStore = .nonPersistent()
        let v = WKWebView(frame: .zero, configuration: c)
        v.customUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_7 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Mobile/15E148 Safari/604.1"
        v.navigationDelegate = context.coordinator
        v.accessibilityIdentifier = "google-page"
        if let u = URL(string: "https://accounts.google.com/ServiceLogin?service=youtube&continue=https%3A%2F%2Fmusic.youtube.com%2F") { v.load(URLRequest(url: u)) }
        return v
    }

    func updateUIView(_: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKNavigationDelegate {
        let page: GooglePage
        private var over = false
        init(_ page: GooglePage) { self.page = page }

        func webView(_ v: WKWebView, didCommit _: WKNavigation!) { look(v) }
        func webView(_ v: WKWebView, didFinish _: WKNavigation!) { look(v) }

        /// Signed in once it's on YouTube Music with the cookie only a session has.
        private func look(_ v: WKWebView) {
            let host = v.url?.host() ?? ""
            page.host = host
            guard !over, host == "music.youtube.com" else { return }
            v.configuration.websiteDataStore.httpCookieStore.getAllCookies { [weak self] all in
                let mine = all.filter { c in
                    let d = c.domain.lowercased().trimmingCharacters(in: ["."])
                    return d == "youtube.com" || d == "music.youtube.com"
                }
                guard let self, !self.over, mine.contains(where: { $0.name == "SAPISID" && !$0.value.isEmpty }) else { return }
                self.over = true
                v.stopLoading()
                self.page.done(mine.map { "\($0.name)=\($0.value)" }.joined(separator: "; "))
            }
        }
    }
}

/// The account, in Settings.
struct AccountSection: View {
    @State private var account = Account.shared
    @State private var signing = false
    @State private var leaving = false

    var body: some View {
        Section {
            if account.signedIn, let i = account.info {
                HStack(spacing: 12) {
                    Cover(url: i.photo, side: 44, round: true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(i.name ?? "Signed in").font(.headline)
                        Text(i.premium == true ? "YouTube Premium" : "YouTube Music").font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                if let channels = i.channels, channels.count > 1 {
                    Picker("Channel", selection: Binding { i.channel } set: { id in Task { await account.use(channel: id) } }) {
                        ForEach(channels, id: \.self) { Text($0.name).tag($0.page_id) }
                    }
                }
                Button("Sign out", role: .destructive) { leaving = true }
            } else {
                Button("Sign in with Google", systemImage: "person.crop.circle.badge.plus") { signing = true }
            }
        } header: { Text("Account") } footer: {
            if !account.signedIn { Text("For your playlists, likes and home feed, and age-restricted songs. You sign in on Google's own page. The session stays in this iPhone's Keychain.") }
        }
        .fullScreenCover(isPresented: $signing) { SignInView() }
        .confirmationDialog("Sign out?", isPresented: $leaving, titleVisibility: .visible) {
            Button("Sign out", role: .destructive) { Task { await account.signOut() } }
        } message: { Text("Your downloads stay.") }
    }
}

/// Which playlist a song goes into.
struct AddToPlaylistView: View {
    var track: Track
    @State private var account = Account.shared
    @State private var title = ""
    @State private var naming = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Button("New playlist", systemImage: "plus") { naming = true }
                ForEach(account.library?.playlists.filter { $0.id != "LM" } ?? [], id: \.id) { p in
                    Button {
                        account.add(track, to: p.id)
                        dismiss()
                    } label: {
                        HStack(spacing: 12) {
                            Cover(url: p.art, side: 44)
                            VStack(alignment: .leading) {
                                Text(p.title).lineLimit(1)
                                Text(p.subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                    }
                    .foregroundStyle(.primary)
                }
            }
            .navigationTitle("Add to playlist").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            .alert("New playlist", isPresented: $naming) {
                TextField("Name", text: $title)
                Button("Create") {
                    account.create(title, with: track)
                    dismiss()
                }
                .disabled(title.trimmingCharacters(in: .whitespaces).isEmpty)
                Button("Cancel", role: .cancel) {}
            } message: { Text("It's private until you change that on YouTube Music.") }
        }
        .presentationDetents([.medium, .large])
        .preferredColorScheme(.dark)
    }
}

/// `AddToPlaylistView` over whichever screen is in front.
struct AddsToPlaylists: ViewModifier {
    var over: Bool
    @State private var account = Account.shared
    @State private var nav = Navigator.shared

    func body(content: Content) -> some View {
        content.sheet(item: Binding { nav.nowPlaying == over ? account.adding : nil } set: { if $0 == nil { account.adding = nil } }) { AddToPlaylistView(track: $0) }
    }
}

struct HistoryView: View {
    var body: some View {
        Loading(key: "history") { try await Core.history() } content: { tracks in
            List(Array(tracks.enumerated()), id: \.offset) { _, t in TrackRow(track: t) { Player.shared.playWithRadio(t) }.rowStyle() }.listStyle(.plain)
        }
        .navigationTitle("History")
    }
}
