import Network
import SwiftUI

/// A page a card or name opens.
enum Route: Hashable {
    case collection(id: String, album: Bool)
    case artist(String)
    case mood(Mood)
    case releases(title: String, ReleaseSource)
    case liked, downloads, settings, themes, history
}

enum Tab: Hashable { case home, search, library }

/// Which tab shows, the pages open in each, and whether the phone is online.
@MainActor @Observable
final class Navigator {
    static let shared = Navigator()
    var tab = Tab.home
    var paths: [Tab: [Route]] = [:]
    var nowPlaying = false
    private(set) var online = true
    @ObservationIgnored private let monitor = NWPathMonitor()

    private init() {
        monitor.pathUpdateHandler = { path in
            let online = path.status != .unsatisfied
            Task { @MainActor in Navigator.shared.online = online }
        }
        monitor.start(queue: .global())
    }

    /// A tap on a tab's icon. On the tab that's open already, it goes back to its first
    /// page, and on Search it then starts a search.
    func select(_ t: Tab) {
        guard t == tab else { return tab = t }
        let deep = !(paths[t] ?? []).isEmpty
        paths[t] = []
        guard t == .search else { return }
        Task {
            // The page has to be back before its search bar can take the keyboard.
            if deep { try? await Task.sleep(for: .milliseconds(550)) }
            for _ in 0..<5 {
                if Self.focusSearch() { return }
                try? await Task.sleep(for: .milliseconds(150))
            }
        }
    }

    /// Puts the cursor in the search bar on screen, with what's in it selected, so typing
    /// replaces it. (SwiftUI only offers this from iOS 18.)
    private static func focusSearch() -> Bool {
        func find(_ v: UIView) -> UISearchTextField? {
            if v.isHidden || v.alpha < 0.01 { return nil }
            if let f = v as? UISearchTextField { return f }
            return v.subviews.lazy.compactMap(find).first
        }
        let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
        guard let field = windows.first(where: \.isKeyWindow).flatMap(find), field.becomeFirstResponder() else { return false }
        field.selectAll(nil)
        return true
    }

    func open(_ r: Route) {
        nowPlaying = false
        paths[tab, default: []].append(r)
    }

    func open(_ c: Card) {
        switch c.kind {
        case .song: if let t = c.track { Player.shared.playWithRadio(t) }
        case .album: open(.collection(id: c.id, album: true))
        case .playlist: open(.collection(id: c.id, album: false))
        case .artist: open(.artist(c.id))
        }
    }

    func path(_ t: Tab) -> Binding<[Route]> {
        Binding { self.paths[t] ?? [] } set: { self.paths[t] = $0 }
    }
}

struct RootView: View {
    @State private var nav = Navigator.shared
    @State private var player = Player.shared

    var body: some View {
        TabView(selection: Binding { nav.tab } set: { nav.select($0) }) {
            page(.home) { HomeView() }.tabItem { Label("Home", systemImage: "house.fill") }.tag(Tab.home)
            page(.search) { SearchView() }.tabItem { Label("Search", systemImage: "magnifyingglass") }.tag(Tab.search)
            page(.library) { LibraryView() }.tabItem { Label("Library", systemImage: "square.stack.fill") }.tag(Tab.library)
        }
        .sheet(isPresented: $nav.nowPlaying) { NowPlayingView() }
        .overlay(alignment: .top) { ProblemBanner() }
        .modifier(AddsToPlaylists(over: false))
    }

    private func page(_ tab: Tab, @ViewBuilder root: () -> some View) -> some View {
        NavigationStack(path: nav.path(tab)) {
            root()
                .modifier(PageStyle())
                .navigationDestination(for: Route.self) { route in
                    Group {
                        switch route {
                        case let .collection(id, album): CollectionView(id: id, album: album)
                        case let .artist(id): ArtistView(id: id)
                        case let .mood(m): MoodView(mood: m)
                        case let .releases(title, source): ReleasesView(title: title, source: source)
                        case .liked: LikedView()
                        case .downloads: DownloadsView()
                        case .settings: SettingsView()
                        case .themes: ThemesView()
                        case .history: HistoryView()
                        }
                    }
                    .modifier(PageStyle())
                }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { if player.current != nil { MiniPlayer() } }
    }
}

/// Aeri's look: dark, colored from the top by the cover of what's playing.
struct PageStyle: ViewModifier {
    @State private var player = Player.shared

    func body(content: Content) -> some View {
        content
            .scrollContentBackground(.hidden)
            .background {
                ZStack {
                    Color.ground
                    LinearGradient(colors: [(player.tint ?? Color(red: 0.22, green: 0.16, blue: 0.24)).opacity(0.75), .clear], startPoint: .top, endPoint: UnitPoint(x: 0.5, y: 0.75))
                }
                .ignoresSafeArea()
            }
            .toolbarBackground(.hidden, for: .navigationBar)
    }
}

/// Says what went wrong, for a few seconds.
struct ProblemBanner: View {
    @State private var player = Player.shared

    var body: some View {
        if let p = player.problem {
            Text(p)
                .font(.subheadline)
                .padding(.horizontal, 16).padding(.vertical, 12)
                .background(.regularMaterial, in: .rect(cornerRadius: 16))
                .padding(.horizontal, 16)
                .onTapGesture { player.problem = nil }
                .transition(.move(edge: .top).combined(with: .opacity))
                .task(id: p) {
                    try? await Task.sleep(for: .seconds(5))
                    if !Task.isCancelled { withAnimation { player.problem = nil } }
                }
        }
    }
}
