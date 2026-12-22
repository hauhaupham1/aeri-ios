import SwiftUI

struct SearchView: View {
    @State private var text = ""
    @State private var searched: String?
    @State private var results: SearchResults?
    @State private var words: [String] = []
    @State private var problem: String?
    @State private var kind = Kind.all
    @State private var more = false
    @State private var library = Library.shared
    @State private var task: Task<Void, Never>?

    enum Kind: String, CaseIterable { case all = "Top", songs = "Songs", albums = "Albums", artists = "Artists", playlists = "Playlists" }

    var body: some View {
        Group {
            if text.isEmpty {
                start
            } else if searched == text {
                if let results { found(results) } else if let problem {
                    ContentUnavailableView { Label("Couldn't search", systemImage: "exclamationmark.triangle") } description: { Text(problem) } actions: { Button("Try again") { search(text) } }
                } else {
                    ProgressView().controlSize(.large).frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else {
                List(words, id: \.self) { w in
                    Button { search(w) } label: { Label(w, systemImage: "magnifyingglass").foregroundStyle(.primary) }.listRowBackground(Color.clear)
                }
                .listStyle(.plain)
            }
        }
        .navigationTitle("Search")
        .searchable(text: $text, placement: .navigationBarDrawer(displayMode: .always), prompt: "Songs, albums, artists")
        .autocorrectionDisabled()
        .onSubmit(of: .search) { search(text) }
        .task(id: text) {
            guard !text.isEmpty, text != searched else { return }
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled, let s = try? await Core.suggestions(text), !Task.isCancelled else { return }
            words = s.words
        }
    }

    private func search(_ query: String) {
        let query = query.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return }
        text = query
        searched = query
        results = nil
        problem = nil
        kind = .all
        library.remember(search: query)
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        task?.cancel()
        task = Task {
            do {
                let r = try await Core.search(query)
                if searched == query { results = r }
            } catch is CancellationError {
            } catch { if searched == query { problem = error.localizedDescription } }
        }
    }

    private var start: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 24) {
                if !library.searches.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("Recent").font(.title3.bold())
                            Spacer()
                            Button("Clear") { library.forgetSearches() }.font(.subheadline)
                        }
                        ForEach(library.searches.prefix(6), id: \.self) { s in
                            Button { search(s) } label: {
                                Label(s, systemImage: "clock.arrow.circlepath").frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 9).contentShape(.rect)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                MoodGrid()
            }
            .padding(16)
        }
    }

    private func found(_ r: SearchResults) -> some View {
        List {
            Section {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(Kind.allCases, id: \.self) { k in
                            Button(k.rawValue) { kind = k }
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(kind == k ? .black : .white)
                                .padding(.horizontal, 14).padding(.vertical, 8)
                                .background(kind == k ? Color.white : .white.opacity(0.12), in: .capsule)
                                .buttonStyle(.plain)
                        }
                    }
                }
                if let s = r.spelling {
                    if s.used {
                        Text("Showing results for **\(s.query)**").font(.subheadline).foregroundStyle(.secondary)
                    } else {
                        Button("Did you mean \(s.query)?") { search(s.query) }.font(.subheadline)
                    }
                }
            }
            .rowStyle()
            if kind == .all, let top = r.top { Section("Top result") { CardRow(card: top) }.rowStyle() }
            if kind == .all || kind == .songs {
                let songs = kind == .all ? Array(r.tracks.prefix(6)) : r.tracks
                if !songs.isEmpty {
                    Section("Songs") {
                        ForEach(Array(songs.enumerated()), id: \.offset) { _, t in TrackRow(track: t) { Player.shared.playWithRadio(t) } }
                        if kind == .songs, r.next != nil { ProgressView().frame(maxWidth: .infinity).onAppear(perform: loadMore) }
                    }
                    .rowStyle()
                }
            }
            cards("Artists", r.artists, .artists)
            cards("Albums", r.albums, .albums)
            cards("Playlists", r.playlists, .playlists)
        }
        .listStyle(.plain)
        .scrollDismissesKeyboard(.immediately)
    }

    @ViewBuilder private func cards(_ title: String, _ list: [Card], _ k: Kind) -> some View {
        if !list.isEmpty, kind == .all || kind == k {
            Section(title) { ForEach(Array((kind == .all ? Array(list.prefix(3)) : list).enumerated()), id: \.offset) { CardRow(card: $0.element) } }.rowStyle()
        }
    }

    private func loadMore() {
        guard !more, let token = results?.next else { return }
        more = true
        Task {
            defer { more = false }
            guard let p = try? await Core.searchMore(token) else { results?.next = nil; return }
            guard results?.next == token else { return }
            results?.tracks += p.tracks
            results?.next = p.tracks.isEmpty ? nil : p.next
        }
    }
}

extension View {
    func rowStyle() -> some View { listRowBackground(Color.clear).listRowSeparator(.hidden).listRowInsets(EdgeInsets(top: 5, leading: 16, bottom: 5, trailing: 10)) }
}

/// Moods and genres, to look around in.
struct MoodGrid: View {
    @State private var groups: [MoodGroup] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            // Something to appear, so that the loading below starts.
            if groups.isEmpty { Color.clear.frame(height: 1) }
            ForEach(groups, id: \.self) { g in
                VStack(alignment: .leading, spacing: 10) {
                    Text(g.title).font(.title3.bold())
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible())], spacing: 10) {
                        ForEach(g.moods, id: \.self) { m in
                            Button { Navigator.shared.open(.mood(m)) } label: {
                                HStack(spacing: 0) {
                                    Rectangle().fill(color(m.color)).frame(width: 5)
                                    Text(m.title).font(.subheadline.weight(.semibold)).lineLimit(1).padding(.horizontal, 12)
                                    Spacer(minLength: 0)
                                }
                                .frame(height: 48)
                                .background(.white.opacity(0.08))
                                .clipShape(.rect(cornerRadius: 8))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
        .task { if groups.isEmpty { groups = (try? await Core.moods()) ?? [] } }
    }

    private func color(_ argb: UInt32) -> Color {
        Color(red: Double(argb >> 16 & 255) / 255, green: Double(argb >> 8 & 255) / 255, blue: Double(argb & 255) / 255)
    }
}
