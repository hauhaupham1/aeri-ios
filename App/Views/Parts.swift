import AVKit
import SwiftUI

/// A cover, from the phone when the song is downloaded.
struct Cover: View {
    var url: String?
    var track: String?
    /// The side it's drawn at, in points.
    var side: CGFloat
    var round = false
    var radius: CGFloat?
    @State private var image: UIImage?
    @Environment(\.displayScale) private var scale

    private var px: Int {
        let wanted = Int(side * scale)
        return wanted <= 180 ? 180 : wanted <= 480 ? 480 : 720
    }

    var body: some View {
        Color.white.opacity(0.07)
            .overlay {
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                } else {
                    Image(systemName: round ? "person.fill" : "music.note").font(.system(size: side * 0.3)).foregroundStyle(.white.opacity(0.2))
                }
            }
            .frame(width: side, height: side)
            .clipShape(round ? AnyShape(Circle()) : AnyShape(RoundedRectangle(cornerRadius: radius ?? max(5, side * 0.055), style: .continuous)))
            .task(id: "\(track ?? "")|\(url ?? "")") {
                image = nil
                if let track, let file = Library.shared.artFile(track), let i = await Images.shared.load(file: file, px: px) {
                    image = i.squared()
                } else if let url {
                    image = await Images.shared.load(url, px: px)?.squared()
                }
            }
            .accessibilityHidden(true)
    }
}

/// "3:07"
func clock(_ seconds: Double) -> String {
    let s = Int(max(0, seconds.isFinite ? seconds : 0))
    return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
}

struct ExplicitBadge: View {
    var body: some View {
        Text("E").font(.system(size: 9, weight: .bold)).foregroundStyle(.black.opacity(0.8))
            .frame(width: 14, height: 14).background(.white.opacity(0.55), in: .rect(cornerRadius: 3))
            .accessibilityLabel("Explicit")
    }
}

/// How a song's download is going; nothing when it isn't one.
struct DownloadMark: View {
    var id: String
    @State private var library = Library.shared

    var body: some View {
        switch library.state(id) {
        case .none: EmptyView()
        case .waiting: Image(systemName: "clock").font(.caption2).foregroundStyle(.secondary).accessibilityLabel("Waiting to download")
        case let .downloading(p): Ring(share: p).frame(width: 12, height: 12).accessibilityLabel("Downloading")
        case .done: Image(systemName: "arrow.down.circle.fill").font(.caption2).foregroundStyle(Color.accent).accessibilityLabel("Downloaded")
        case .failed: Image(systemName: "exclamationmark.circle").font(.caption2).foregroundStyle(.yellow).accessibilityLabel("Download failed")
        }
    }
}

struct Ring: View {
    var share: Double
    var body: some View {
        ZStack {
            Circle().stroke(.white.opacity(0.2), lineWidth: 2)
            Circle().trim(from: 0, to: max(0.04, share)).stroke(Color.accent, style: .init(lineWidth: 2, lineCap: .round)).rotationEffect(.degrees(-90))
        }
        .animation(.linear(duration: 0.2), value: share)
    }
}

struct TrackRow: View {
    var track: Track
    /// Shown in place of the cover, on an album.
    var number: Int?
    var play: () -> Void
    @State private var player = Player.shared
    @State private var nav = Navigator.shared
    @State private var library = Library.shared

    private var isCurrent: Bool { player.current?.id == track.id }
    private var reachable: Bool { nav.online || library.state(track.id) == .done }

    var body: some View {
        HStack(spacing: 12) {
            Button(action: play) {
                HStack(spacing: 12) {
                    if let number {
                        Group {
                            if isCurrent { Image(systemName: "speaker.wave.2.fill").foregroundStyle(Color.accent) } else { Text("\(number)").foregroundStyle(.secondary) }
                        }
                        .font(.callout.monospacedDigit()).frame(width: 28)
                    } else {
                        Cover(url: track.art, track: track.id, side: 48)
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        Text(track.title).lineLimit(1).foregroundStyle(isCurrent ? Color.accent : .primary)
                        HStack(spacing: 5) {
                            if track.explicit { ExplicitBadge() }
                            DownloadMark(id: track.id)
                            Text(track.artistLine).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    Spacer(minLength: 0)
                    if let d = track.duration { Text(clock(Double(d))).font(.caption.monospacedDigit()).foregroundStyle(.secondary) }
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("track")
            Menu { TrackMenu(track: track) } label: {
                Image(systemName: "ellipsis").foregroundStyle(Color.white.opacity(0.55)).frame(width: 32, height: 44).contentShape(.rect)
            }
            .accessibilityLabel("More for \(track.title)")
        }
        .opacity(reachable ? 1 : 0.4)
        .contextMenu { TrackMenu(track: track) }
    }
}

struct TrackMenu: View {
    var track: Track
    @State private var library = Library.shared

    var body: some View {
        let player = Player.shared
        Button("Play next", systemImage: "text.line.first.and.arrowtriangle.forward") { player.playNext([track]) }
        Button("Add to queue", systemImage: "text.append") { player.addToQueue([track]) }
        Button("Start radio", systemImage: "dot.radiowaves.left.and.right") { player.playWithRadio(track) }
        Divider()
        Button(library.isLiked(track.id) ? "Remove from Liked" : "Like", systemImage: library.isLiked(track.id) ? "heart.slash" : "heart") { library.toggleLike(track) }
        switch library.state(track.id) {
        case .none: Button("Download", systemImage: "arrow.down.circle") { library.download([track]) }
        case .failed: Button("Try download again", systemImage: "arrow.clockwise") { library.download([track]) }
        case .waiting, .downloading: Button("Cancel download", systemImage: "xmark.circle") { library.remove(track.id) }
        case .done: Button("Remove download", systemImage: "trash", role: .destructive) { library.remove(track.id) }
        }
        if Account.shared.signedIn { Button("Add to playlist", systemImage: "plus.rectangle.on.folder") { Account.shared.adding = track } }
        Divider()
        if let album = track.album, let id = album.id {
            Button("Go to album", systemImage: "square.stack") { Navigator.shared.open(.collection(id: id, album: true)) }
        }
        ForEach(track.artists.filter { $0.id != nil }, id: \.self) { a in
            Button("Go to \(a.name)", systemImage: "music.mic") { Navigator.shared.open(.artist(a.id ?? "")) }
        }
        if let url = URL(string: "https://music.youtube.com/watch?v=\(track.id)") { ShareLink(item: url) }
    }
}

struct CardView: View {
    var card: Card
    var side: CGFloat = 150

    var body: some View {
        Button { Navigator.shared.open(card) } label: {
            VStack(alignment: card.round ? .center : .leading, spacing: 4) {
                Cover(url: card.art, track: card.track?.id, side: side, round: card.round).padding(.bottom, 4)
                Text(card.title).font(.subheadline.weight(.semibold)).lineLimit(card.round ? 1 : 2)
                if !card.subtitle.isEmpty { Text(card.subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
            }
            .multilineTextAlignment(card.round ? .center : .leading)
            .frame(width: side, alignment: card.round ? .center : .topLeading)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("card")
        .contextMenu { if let t = card.track { TrackMenu(track: t) } }
    }
}

struct CardRow: View {
    var card: Card
    var body: some View {
        Button { Navigator.shared.open(card) } label: {
            HStack(spacing: 12) {
                Cover(url: card.art, track: card.track?.id, side: 52, round: card.round)
                VStack(alignment: .leading, spacing: 3) {
                    Text(card.title).lineLimit(1)
                    Text(card.subtitle).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
                Image(systemName: card.kind == .song ? "play.fill" : "chevron.right").font(.footnote).foregroundStyle(.tertiary)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}

/// The Play and Shuffle pair, and their like.
struct Pill: ButtonStyle {
    var filled = false
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .labelStyle(PillLabel())
            .font(.headline)
            .foregroundStyle(filled ? Color.onAccent : .white)
            .frame(maxWidth: .infinity).frame(height: 46)
            .background(filled ? Color.accent : .white.opacity(0.13), in: .capsule)
            .opacity(configuration.isPressed ? 0.7 : enabled ? 1 : 0.4)
    }
}

private struct PillLabel: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 7) { configuration.icon; configuration.title.lineLimit(1).minimumScaleFactor(0.8) }.padding(.horizontal, 8)
    }
}

struct SectionTitle: View {
    var title: String
    var strapline: String?
    var action: (() -> Void)?

    var body: some View {
        HStack(alignment: .lastTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                if let strapline { Text(strapline.uppercased()).font(.caption2.weight(.semibold)).foregroundStyle(.secondary) }
                Text(title).font(.title2.bold())
            }
            .accessibilityAddTraits(.isHeader)
            Spacer()
            if let action { Button("Show all", action: action).font(.subheadline) }
        }
        .padding(.horizontal, 16)
    }
}

struct ShelfView: View {
    var shelf: Shelf

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionTitle(title: shelf.title, strapline: shelf.strapline, action: shelf.more.map { more in { Navigator.shared.open(.releases(title: shelf.title, more)) } })
            if shelf.tracks.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 14) { ForEach(Array(shelf.cards.enumerated()), id: \.offset) { CardView(card: $0.element) } }
                        .padding(.horizontal, 16)
                }
            } else {
                // Columns of four, a swipe apart.
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHGrid(rows: Array(repeating: GridItem(.fixed(56), spacing: 4), count: min(4, shelf.tracks.count)), spacing: 16) {
                        ForEach(Array(shelf.tracks.enumerated()), id: \.offset) { i, t in
                            TrackRow(track: t) { Player.shared.play(shelf.tracks, at: i) }
                                .containerRelativeFrame(.horizontal) { w, _ in w - 48 }
                        }
                    }
                    .scrollTargetLayout()
                }
                .contentMargins(.horizontal, 16, for: .scrollContent)
                .scrollTargetBehavior(.viewAligned)
            }
        }
    }
}

/// Loads a page and shows it, or says why it can't.
struct Loading<Value, Content: View>: View {
    var key: AnyHashable
    var load: () async throws -> Value
    @ViewBuilder var content: (Value) -> Content
    @State private var value: Value?
    @State private var problem: String?
    @State private var attempt = 0
    @State private var nav = Navigator.shared

    private struct Key: Hashable { var key: AnyHashable; var attempt: Int }

    var body: some View {
        Group {
            if let value {
                content(value)
            } else if let problem {
                ContentUnavailableView {
                    Label(nav.online ? "Couldn't load this" : "You're offline", systemImage: nav.online ? "exclamationmark.triangle" : "wifi.slash")
                } description: {
                    Text(nav.online ? problem : "Your downloads still play.")
                } actions: {
                    Button("Try again") { self.problem = nil; attempt += 1 }.buttonStyle(.borderedProminent)
                    if !nav.online { Button("Go to downloads") { nav.tab = .library; nav.paths[.library] = [.downloads] } }
                }
            } else {
                ProgressView().controlSize(.large).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: Key(key: key, attempt: attempt)) {
            if value != nil, attempt == 0 { return }
            do { value = try await load() } catch is CancellationError {} catch { problem = error.localizedDescription }
        }
        .onChange(of: nav.online) { _, online in
            if online, problem != nil { problem = nil; attempt += 1 }
        }
    }
}

struct RoutePicker: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let v = AVRoutePickerView()
        v.tintColor = .white.withAlphaComponent(0.8)
        v.activeTintColor = UIColor(Color.accent)
        return v
    }
    func updateUIView(_: AVRoutePickerView, context: Context) {}
}
