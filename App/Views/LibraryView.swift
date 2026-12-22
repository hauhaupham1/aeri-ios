import SwiftUI

struct LibraryView: View {
    @State private var library = Library.shared
    @State private var account = Account.shared
    @State private var signing = false
    @State private var kind = Kind.playlists
    enum Kind: String, CaseIterable { case playlists = "Playlists", albums = "Albums", artists = "Artists" }

    var body: some View {
        List {
            Section {
                row("Downloads", "arrow.down.circle.fill", library.downloads.count, .downloads)
                if account.signedIn {
                    row("Liked Music", "heart.fill", nil, .collection(id: "LM", album: false))
                    row("History", "clock.fill", nil, .history)
                } else {
                    row("Liked songs", "heart.fill", library.liked.count, .liked)
                }
            }
            .rowStyle()
            if !account.signedIn { invitation.rowStyle() }
            if !library.collections.isEmpty {
                Section("Downloaded albums and playlists") {
                    ForEach(library.collections) { c in
                        Button { Navigator.shared.open(.collection(id: c.id, album: c.is_album)) } label: {
                            HStack(spacing: 12) {
                                Cover(url: c.art, track: c.tracks.first?.id, side: 56)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(c.title).lineLimit(1)
                                    Text("\(c.is_album ? "Album" : "Playlist") • \(c.tracks.count) songs").font(.subheadline).foregroundStyle(.secondary)
                                }
                                Spacer(minLength: 0)
                                let share = library.share(of: c.tracks)
                                if share < 1 { if library.isBusy(c.tracks) { Ring(share: share).frame(width: 16, height: 16) } else { Image(systemName: "exclamationmark.circle").foregroundStyle(.yellow).accessibilityLabel("Not all downloaded") } }
                            }
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .swipeActions { Button("Remove", role: .destructive) { library.remove(collection: c.id) } }
                    }
                }
                .rowStyle()
            }
            if account.signedIn { mine }
        }
        .listStyle(.plain)
        .refreshable { await account.reload() }
        .fullScreenCover(isPresented: $signing) { SignInView() }
        .navigationTitle("Library")
        .toolbar { Button("Settings", systemImage: "gearshape") { Navigator.shared.open(.settings) } }
    }

    private var invitation: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Your YouTube Music library").font(.headline)
            Text("Sign in to see your playlists, albums and likes, and to play age-restricted songs.").font(.subheadline).foregroundStyle(.secondary)
            Button { signing = true } label: { Label("Sign in with Google", systemImage: "person.crop.circle") }.buttonStyle(Pill(filled: true)).padding(.top, 4)
        }
        .padding(16).background(.white.opacity(0.07), in: .rect(cornerRadius: 16)).padding(.vertical, 12)
    }

    /// The account's own playlists, albums and artists.
    @ViewBuilder private var mine: some View {
        Section {
            Picker("Show", selection: $kind) { ForEach(Kind.allCases, id: \.self) { Text($0.rawValue).tag($0) } }.pickerStyle(.segmented).padding(.vertical, 6)
            if let l = account.library {
                let cards = kind == .playlists ? l.playlists.filter { $0.id != "LM" } : kind == .albums ? l.albums : l.artists
                if cards.isEmpty { Text("None yet").foregroundStyle(.secondary).padding(.vertical, 12) }
                ForEach(Array(cards.enumerated()), id: \.offset) { CardRow(card: $0.element) }
            } else if let p = account.problem {
                Text(p).foregroundStyle(.secondary)
                Button("Try again") { Task { await account.reload() } }
            } else {
                ProgressView().frame(maxWidth: .infinity).padding(.vertical, 20)
            }
        } header: { Text("On YouTube Music") }
        .rowStyle()
    }

    private func row(_ title: String, _ icon: String, _ count: Int?, _ to: Route) -> some View {
        Button { Navigator.shared.open(to) } label: {
            HStack(spacing: 14) {
                Image(systemName: icon).font(.title2).foregroundStyle(Color.accent).frame(width: 56, height: 56).background(.white.opacity(0.08), in: .rect(cornerRadius: 8))
                Text(title).font(.body.weight(.medium))
                Spacer()
                if let count { Text("\(count)").foregroundStyle(.secondary) }
                Image(systemName: "chevron.right").font(.footnote).foregroundStyle(.tertiary)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}

private struct SongList: View {
    var tracks: [Track]
    @State private var filter = ""

    private var shown: [Track] {
        filter.isEmpty ? tracks : tracks.filter { $0.title.localizedStandardContains(filter) || $0.artistLine.localizedStandardContains(filter) || ($0.album?.name.localizedStandardContains(filter) ?? false) }
    }

    var body: some View {
        let shown = shown
        Section {
            if tracks.count > 8 {
                TextField("Find in this list", text: $filter).textFieldStyle(.roundedBorder).autocorrectionDisabled()
            }
            HStack(spacing: 12) {
                Button { Player.shared.play(shown) } label: { Label("Play", systemImage: "play.fill") }.buttonStyle(Pill(filled: true))
                Button { Player.shared.play(shown, shuffle: true) } label: { Label("Shuffle", systemImage: "shuffle") }.buttonStyle(Pill())
            }
            .disabled(shown.isEmpty)
        }
        .rowStyle()
        ForEach(Array(shown.enumerated()), id: \.element.id) { i, t in
            TrackRow(track: t) { Player.shared.play(shown, at: i) }.rowStyle()
        }
    }
}

struct LikedView: View {
    @State private var library = Library.shared

    var body: some View {
        List { if !library.liked.isEmpty { SongList(tracks: library.liked) } }
            .listStyle(.plain)
            .overlay {
                if library.liked.isEmpty { ContentUnavailableView("No liked songs yet", systemImage: "heart", description: Text("Tap the heart on a song to keep it here.")) }
            }
            .navigationTitle("Liked songs")
            .toolbar {
                if !library.liked.isEmpty { Button("Download all", systemImage: "arrow.down.circle") { library.download(library.liked) } }
            }
    }
}

struct DownloadsView: View {
    @State private var library = Library.shared

    var body: some View {
        List {
            if !library.pending.isEmpty {
                Section("Downloading \(library.pending.count)") {
                    ForEach(library.pending.prefix(5)) { t in
                        HStack(spacing: 12) {
                            Cover(url: t.art, side: 40)
                            Text(t.title).lineLimit(1)
                            Spacer()
                            if case let .downloading(p) = library.state(t.id) { Text(p, format: .percent.precision(.fractionLength(0))).font(.caption.monospacedDigit()).foregroundStyle(.secondary) }
                            Button("Cancel", systemImage: "xmark") { library.remove(t.id) }.labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(.secondary)
                        }
                    }
                    if library.pending.count > 5 { Text("and \(library.pending.count - 5) more").font(.footnote).foregroundStyle(.secondary) }
                }
                .rowStyle()
            }
            if !library.failed.isEmpty {
                Section("Couldn't download \(library.failed.count)") {
                    if let why = library.failed.first.flatMap({ library.failures[$0.id] }) { Text(why).font(.footnote).foregroundStyle(.secondary) }
                    Button("Try again", systemImage: "arrow.clockwise") { library.download(library.failed) }
                    ForEach(library.failed) { t in TrackRow(track: t) { Player.shared.playWithRadio(t) } }
                }
                .rowStyle()
            }
            if !library.downloads.isEmpty { SongList(tracks: library.downloads.map(\.track)) }
        }
        .listStyle(.plain)
        .overlay {
            if library.downloads.isEmpty, library.pending.isEmpty, library.failed.isEmpty {
                ContentUnavailableView("No downloads yet", systemImage: "arrow.down.circle", description: Text("Download a song from its menu, or a whole album or playlist from its page. They play without a connection."))
            }
        }
        .navigationTitle("Downloads")
    }
}

struct SettingsView: View {
    @State private var player = Player.shared
    @State private var library = Library.shared
    @State private var asking = false

    var body: some View {
        Form {
            AccountSection()
            Section("Look") {
                Button { Navigator.shared.open(.themes) } label: {
                    LabeledContent("Theme") { HStack { Text(Themes.shared.current.name); Image(systemName: "chevron.right").font(.footnote) } }
                }
                .foregroundStyle(.primary)
            }
            Section {
                Toggle("Autoplay similar songs", isOn: Bindable(player).autoplay)
                Toggle("Even out loudness", isOn: Bindable(player).evenVolume)
            } header: { Text("Playback") } footer: { Text("Autoplay keeps the music going when your queue ends.") }
            Section("Downloads") {
                LabeledContent("Space used", value: Int64(library.bytes).formatted(.byteCount(style: .file)))
                Button("Remove all downloads", role: .destructive) { asking = true }.disabled(library.downloads.isEmpty && library.pending.isEmpty)
            }
            Section {
                LabeledContent("Version", value: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "")
                if let u = URL(string: "https://github.com/grapedjuice/ytm-rs") { SwiftUI.Link("Aeri for desktop", destination: u) }
                if let u = URL(string: "https://github.com/hauhaupham1/aeri-ios") { SwiftUI.Link("This app's source (GPL-3.0)", destination: u) }
            } header: { Text("About") } footer: { Text("An unofficial iPhone version of Aeri. Not made by YouTube, or by Aeri's developers.") }
        }
        .navigationTitle("Settings")
        .confirmationDialog("Remove all downloads?", isPresented: $asking, titleVisibility: .visible) {
            Button("Remove all", role: .destructive) { library.removeAll() }
        } message: { Text("They'll be deleted from this iPhone.") }
    }
}
