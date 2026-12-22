import SwiftUI

/// An album or playlist; a downloaded one opens offline.
struct CollectionView: View {
    var id: String
    var album: Bool

    var body: some View {
        Loading(key: id) { () -> MusicList in
            do { return try await Core.collection(id, album: album) } catch {
                if let kept = Library.shared.saved(id) { return kept }
                throw error
            }
        } content: { CollectionPage(list: $0) }
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct CollectionPage: View {
    @State var list: MusicList
    @State private var busy = false
    @State private var asking = false
    @State private var deleting = false
    @Environment(\.dismiss) private var dismiss
    @State private var library = Library.shared

    var body: some View {
        List {
            header.rowStyle()
            ForEach(Array(list.tracks.enumerated()), id: \.offset) { i, t in
                TrackRow(track: t, number: list.is_album ? i + 1 : nil) { play(at: i) }.rowStyle()
                    .swipeActions {
                        if list.owned == true, let place = list.set_ids?[safe: i] ?? nil {
                            Button("Remove", systemImage: "minus.circle", role: .destructive) { remove(i, place) }
                        }
                    }
            }
            if list.next != nil { ProgressView().frame(maxWidth: .infinity).rowStyle().onAppear { Task { await more() } } }
            if let d = list.description, !d.isEmpty { Text(d).font(.footnote).foregroundStyle(.secondary).padding(.top, 12).rowStyle() }
        }
        .listStyle(.plain)
        .confirmationDialog("Remove this download?", isPresented: $asking, titleVisibility: .visible) {
            Button("Remove download", role: .destructive) { library.remove(collection: list.id) }
        }
        .confirmationDialog("Delete “\(list.title)” from your YouTube account?", isPresented: $deleting, titleVisibility: .visible) {
            Button("Delete playlist", role: .destructive) {
                Account.shared.delete(playlist: list.id)
                dismiss()
            }
        } message: { Text("This can't be undone.") }
    }

    private func remove(_ i: Int, _ place: String) {
        let t = list.tracks.remove(at: i)
        list.set_ids?.remove(at: i)
        Task {
            do { try await Core.remove([(t.id, place)], from: list.id) } catch { Player.shared.problem = error.localizedDescription }
        }
    }

    private var header: some View {
        VStack(spacing: 10) {
            Cover(url: list.art, side: 220, radius: 12).shadow(color: .black.opacity(0.4), radius: 24, y: 12)
            Text(list.title).font(.title2.bold()).multilineTextAlignment(.center)
            HStack(spacing: 4) {
                ForEach(list.artists.filter { $0.id != nil }, id: \.self) { a in
                    Button(a.name) { Navigator.shared.open(.artist(a.id ?? "")) }.buttonStyle(.plain).foregroundStyle(Color.accent)
                }
            }
            .font(.subheadline.weight(.medium))
            if !list.subtitle.isEmpty { Text(list.subtitle).font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center) }
            HStack(spacing: 12) {
                Button { play(at: 0) } label: { Label("Play", systemImage: "play.fill") }.buttonStyle(Pill(filled: true))
                Button { play(at: 0, shuffle: true) } label: { Label("Shuffle", systemImage: "shuffle") }.buttonStyle(Pill())
                downloadButton
                Menu {
                    Button("Play next", systemImage: "text.line.first.and.arrowtriangle.forward") { Player.shared.playNext(list.tracks) }
                    Button("Add to queue", systemImage: "text.append") { Player.shared.addToQueue(list.tracks) }
                    if let mix = list.mix { Button("Start radio", systemImage: "dot.radiowaves.left.and.right") { Player.shared.playMix(mix) } }
                    if Account.shared.signedIn, list.id != "LM" {
                        if list.owned == true {
                            Button("Delete playlist", systemImage: "trash", role: .destructive) { deleting = true }
                        } else {
                            let id = list.save_id ?? list.id
                            let kept = Account.shared.library.map { ($0.playlists + $0.albums).contains { $0.id == list.id } } ?? false
                            Button(kept ? "Remove from library" : "Save to library", systemImage: kept ? "minus.circle" : "plus.circle") { Account.shared.save(list: id, !kept) }
                        }
                    }
                } label: { Image(systemName: "ellipsis").foregroundStyle(.white).frame(width: 40, height: 40).background(.white.opacity(0.1), in: .circle) }
                    .accessibilityLabel("More")
            }
            .padding(.top, 8)
        }
        .frame(maxWidth: .infinity)
        .padding(.bottom, 12)
    }

    private var downloadButton: some View {
        let saved = library.isSaved(list.id)
        let share = saved ? library.share(of: list.tracks) : 0
        let coming = saved && library.isBusy(list.tracks)
        return Button {
            if saved, share >= 1 || coming { asking = true } else { download() }
        } label: {
            Group {
                if busy { ProgressView() } else if coming { Ring(share: share).frame(width: 18, height: 18) } else if saved, share < 1 { Image(systemName: "arrow.clockwise").foregroundStyle(.yellow) } else {
                    Image(systemName: saved ? "checkmark" : "arrow.down").foregroundStyle(saved ? Color.accent : .white)
                }
            }
            .frame(width: 40, height: 40).background(.white.opacity(0.1), in: .circle)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(!saved ? "Download all" : share >= 1 ? "Remove download" : coming ? "Cancel download" : "Try the rest again")
        .accessibilityIdentifier("download-all")
    }

    private func play(at i: Int, shuffle: Bool = false) {
        Player.shared.play(list.tracks, at: i, shuffle: shuffle)
        // A long playlist's other pages follow into the queue.
        guard list.next != nil else { return }
        let start = Player.shared.current
        Task {
            guard let rest = try? await Core.rest(of: list), Player.shared.current == start else { return }
            Player.shared.addToQueue(shuffle ? rest.shuffled() : rest)
        }
    }

    private func more() async {
        guard let token = list.next else { return }
        guard let p = try? await Core.playlistMore(token) else { return list.next = nil }
        guard list.next == token else { return }
        list.tracks += p.tracks
        list.set_ids? += p.set_ids ?? []
        list.next = p.tracks.isEmpty ? nil : p.next
    }

    private func download() {
        busy = true
        Task {
            defer { busy = false }
            do {
                let rest = try await Core.rest(of: list)
                list.tracks += rest
                list.next = nil
                library.download(list)
            } catch { Player.shared.problem = error.localizedDescription }
        }
    }
}

extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}
