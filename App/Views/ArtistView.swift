import SwiftUI

struct ArtistView: View {
    var id: String

    var body: some View {
        Loading(key: id) { try await Core.artist(id) } content: { page($0) }
            .navigationBarTitleDisplayMode(.inline)
    }

    private func page(_ a: ArtistPage) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 28) {
                VStack(spacing: 10) {
                    Cover(url: a.art, side: 180, round: true).shadow(color: .black.opacity(0.4), radius: 20, y: 10)
                    Text(a.name).font(.largeTitle.bold()).multilineTextAlignment(.center)
                    if let n = a.monthly_audience { Text("\(n.formatted(.number.notation(.compactName))) monthly listeners").font(.subheadline).foregroundStyle(.secondary) }
                    HStack(spacing: 12) {
                        if !a.top.isEmpty {
                            Button { Player.shared.play(a.top) } label: { Label("Play", systemImage: "play.fill") }.buttonStyle(Pill(filled: true))
                        }
                        if let mix = a.mix {
                            Button { Player.shared.playMix(mix) } label: { Label("Radio", systemImage: "dot.radiowaves.left.and.right") }.buttonStyle(Pill())
                        }
                    }
                    .padding(.top, 6)
                    SubscribeButton(artist: a)
                }
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 16)
                if !a.top.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        SectionTitle(title: "Top songs", action: a.top_playlist.map { list in { Navigator.shared.open(.collection(id: list, album: false)) } })
                        ForEach(Array(a.top.enumerated()), id: \.offset) { i, t in
                            TrackRow(track: t) { Player.shared.play(a.top, at: i) }.padding(.leading, 16).padding(.trailing, 10)
                        }
                    }
                }
                ForEach(Array(a.shelves.enumerated()), id: \.offset) { ShelfView(shelf: $0.element) }
                if let d = a.description { Text(d).font(.footnote).foregroundStyle(.secondary).padding(.horizontal, 16) }
            }
            .padding(.vertical, 8)
        }
    }
}

private struct SubscribeButton: View {
    var artist: ArtistPage
    @State private var on: Bool?

    var body: some View {
        if Account.shared.signedIn, let channel = artist.channel_id {
            let subscribed = on ?? artist.subscribed ?? false
            Button(subscribed ? "Subscribed" : "Subscribe", systemImage: subscribed ? "checkmark" : "plus") {
                on = !subscribed
                Account.shared.subscribe(channel, !subscribed)
            }
            .font(.subheadline.weight(.semibold)).buttonStyle(.plain).padding(.top, 4)
        }
    }
}

/// All of an artist's albums or singles.
struct ReleasesView: View {
    var title: String
    var source: ReleaseSource

    var body: some View {
        Loading(key: source) { try await Core.releases(source) } content: { ReleaseGrid(page: $0) }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
    }
}

private struct ReleaseGrid: View {
    @State var page: ReleasePage

    var body: some View {
        GeometryReader { g in
            let side = (g.size.width - 48) / 2
            ScrollView {
                LazyVGrid(columns: [GridItem(.fixed(side), spacing: 16, alignment: .top), GridItem(.fixed(side), alignment: .top)], spacing: 20) {
                    ForEach(Array(page.cards.enumerated()), id: \.offset) { CardView(card: $0.element, side: side) }
                }
                .padding(16)
                if let more = page.more {
                    ProgressView().onAppear {
                        Task {
                            guard let next = try? await Core.releases(more) else { return page.more = nil }
                            guard page.more == more else { return }
                            page.cards += next.cards
                            page.more = next.cards.isEmpty ? nil : next.more
                        }
                    }
                }
            }
        }
    }
}
