import SwiftUI

struct MiniPlayer: View {
    @State private var player = Player.shared

    var body: some View {
        if let t = player.current {
            HStack(spacing: 12) {
                Button { Navigator.shared.nowPlaying = true } label: {
                    HStack(spacing: 12) {
                        Cover(url: t.art, track: t.id, side: 42)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(t.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                            Text(t.artistLine).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer(minLength: 0)
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("mini-player")
                PlayButton(size: 20).frame(width: 40, height: 40)
                Button("Next", systemImage: "forward.fill") { player.next() }.labelStyle(.iconOnly).buttonStyle(.plain).frame(width: 40, height: 40)
            }
            .padding(8)
            .background { RoundedRectangle(cornerRadius: 14, style: .continuous).fill(.ultraThinMaterial).overlay { RoundedRectangle(cornerRadius: 14, style: .continuous).fill((player.tint ?? .clear).opacity(0.35)) } }
            .overlay(alignment: .bottomLeading) {
                GeometryReader { g in
                    Capsule().fill(.white.opacity(0.8)).frame(width: g.size.width * (player.duration > 0 ? min(1, player.position / player.duration) : 0), height: 2)
                }
                .frame(height: 2).padding(.horizontal, 12)
            }
            .padding(.horizontal, 8).padding(.bottom, 6)
            .gesture(DragGesture(minimumDistance: 20).onEnded { d in if d.translation.height < -20 { Navigator.shared.nowPlaying = true } })
        }
    }
}

struct PlayButton: View {
    var size: CGFloat
    @State private var player = Player.shared

    var body: some View {
        Button { player.toggle() } label: {
            if player.loading, player.playing { ProgressView() } else {
                Image(systemName: player.playing ? "pause.fill" : "play.fill").font(.system(size: size)).contentTransition(.symbolEffect(.replace))
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(player.playing ? "Pause" : "Play")
        .accessibilityIdentifier("play-pause")
    }
}

struct NowPlayingView: View {
    @State private var player = Player.shared
    @State private var library = Library.shared
    @State private var showing = Showing.cover
    @State private var themes = Themes.shared
    enum Showing { case cover, lyrics, queue }

    var body: some View {
        GeometryReader { g in
            if let t = player.current {
                let side = min(g.size.width - 56, g.size.height * 0.46)
                VStack(spacing: 0) {
                    Button { Navigator.shared.nowPlaying = false } label: {
                        Capsule().fill(.white.opacity(0.35)).frame(width: 38, height: 5).padding(.horizontal, 40).padding(.top, 10).padding(.bottom, 8).contentShape(.rect)
                    }
                    .buttonStyle(.plain).padding(.bottom, -8)
                    .accessibilityLabel("Close player").accessibilityIdentifier("close-player")
                    if showing == .queue {
                        queue(t)
                    } else if showing == .lyrics {
                        HStack(spacing: 12) {
                            Cover(url: t.art, track: t.id, side: 52)
                            names(t)
                        }
                        .padding(.top, 18)
                        LyricsView(track: t)
                    } else {
                        Spacer(minLength: 12)
                        Cover(url: t.art, track: t.id, side: side, radius: themes.current.coverRadius)
                            .shadow(color: .black.opacity(themes.current.coverShadow), radius: 30, y: 16)
                            .scaleEffect(player.playing ? 1 : 0.86)
                            .animation(.spring(duration: 0.45, bounce: 0.25), value: player.playing)
                        Spacer(minLength: 12)
                        names(t)
                    }
                    Scrubber().padding(.top, 18)
                    controls.padding(.top, 14)
                    footer.padding(.top, 20).padding(.bottom, 14)
                }
                .padding(.horizontal, 28)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .presentationBackground { Backdrop(track: player.current, theme: themes.current) }
        .presentationDragIndicator(.hidden)
        .preferredColorScheme(.dark)
        .modifier(AddsToPlaylists(over: true))
        .onChange(of: player.current == nil) { _, gone in if gone { Navigator.shared.nowPlaying = false } }
    }

    private func names(_ t: Track) -> some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(t.title).font(.title2.bold()).lineLimit(1).accessibilityIdentifier("now-title")
                    if t.explicit { ExplicitBadge() }
                }
                Button { if let id = t.artists.first(where: { $0.id != nil })?.id { Navigator.shared.open(.artist(id)) } } label: {
                    Text(t.artistLine).font(.title3).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
                }
                .buttonStyle(.plain)
            }
            Spacer(minLength: 0)
            Button { library.toggleLike(t) } label: {
                Image(systemName: library.isLiked(t.id) ? "heart.fill" : "heart").font(.title2).foregroundStyle(library.isLiked(t.id) ? Color.accent : .white).symbolEffect(.bounce, value: library.isLiked(t.id))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(library.isLiked(t.id) ? "Remove from Liked" : "Like")
        }
    }

    private func queue(_ t: Track) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Cover(url: t.art, track: t.id, side: 60)
                names(t)
            }
            .padding(.top, 20)
            HStack {
                Text("Up next").font(.headline)
                Spacer()
                if !player.upNext.isEmpty { Button("Clear") { player.clearUpNext() }.font(.subheadline) }
            }
            .padding(.top, 8)
            List {
                ForEach(Array(player.upNext)) { e in
                    Button { player.jump(to: e.id) } label: {
                        HStack(spacing: 12) {
                            Cover(url: e.track.art, track: e.track.id, side: 42)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(e.track.title).font(.subheadline).lineLimit(1)
                                Text(e.track.artistLine).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                            Spacer(minLength: 0)
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .listRowBackground(Color.clear).listRowSeparator(.hidden).listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                }
                .onDelete { player.removeUpNext($0) }
                .onMove { player.moveUpNext($0, to: $1) }
            }
            .listStyle(.plain).scrollContentBackground(.hidden).environment(\.defaultMinListRowHeight, 44)
            .overlay { if player.upNext.isEmpty { Text("Nothing after this song").foregroundStyle(.secondary) } }
        }
    }

    private var controls: some View {
        HStack {
            Button { player.toggleShuffle() } label: { Image(systemName: "shuffle").font(.title3).foregroundStyle(player.shuffled ? Color.accent : .white.opacity(0.7)).frame(width: 44, height: 44) }
                .accessibilityLabel("Shuffle").accessibilityValue(player.shuffled ? "On" : "Off")
            Spacer()
            Button { player.previous() } label: { Image(systemName: "backward.fill").font(.title).frame(width: 56, height: 56) }.accessibilityLabel("Previous")
            Spacer()
            PlayButton(size: 30).foregroundStyle(.black).tint(.black).frame(width: 72, height: 72).background(.white, in: .circle)
            Spacer()
            Button { player.next() } label: { Image(systemName: "forward.fill").font(.title).frame(width: 56, height: 56) }.accessibilityLabel("Next")
            Spacer()
            Button { player.cycleRepeat() } label: { Image(systemName: player.repeats == .one ? "repeat.1" : "repeat").font(.title3).foregroundStyle(player.repeats == .off ? .white.opacity(0.7) : Color.accent).frame(width: 44, height: 44) }
                .accessibilityLabel("Repeat").accessibilityValue(["Off", "All", "One"][player.repeats.rawValue])
        }
        .buttonStyle(.plain)
    }

    private func toggle(_ icon: String, _ what: Showing, _ name: String) -> some View {
        let on = showing == what
        return Button { withAnimation(.snappy) { showing = on ? .cover : what } } label: {
            Image(systemName: icon).foregroundStyle(on ? .black : .white.opacity(0.8)).frame(width: 44, height: 36).background(on ? .white : .clear, in: .rect(cornerRadius: 9))
        }
        .accessibilityLabel(name).accessibilityIdentifier(name.lowercased())
    }

    private var footer: some View {
        HStack {
            Menu {
                if player.sleepAt != nil || player.sleepAtEnd { Button("Turn off", systemImage: "xmark") { player.sleep(minutes: nil) } }
                Button("End of this song") { player.sleepAtSongEnd() }
                ForEach([15, 30, 45, 60, 90], id: \.self) { m in Button("\(m) minutes") { player.sleep(minutes: m) } }
            } label: {
                Image(systemName: player.sleepAt != nil || player.sleepAtEnd ? "moon.fill" : "moon").foregroundStyle(player.sleepAt != nil || player.sleepAtEnd ? Color.accent : .white.opacity(0.8)).frame(width: 44, height: 44)
            }
            .accessibilityLabel("Sleep timer")
            Spacer()
            RoutePicker().frame(width: 44, height: 44)
            Spacer()
            toggle("quote.bubble", .lyrics, "Lyrics")
            Spacer()
            toggle("list.bullet", .queue, "Queue")
            Spacer()
            if let t = player.current {
                Menu { TrackMenu(track: t) } label: { Image(systemName: "ellipsis").foregroundStyle(.white.opacity(0.8)).frame(width: 44, height: 44) }.accessibilityLabel("More")
            }
        }
        .font(.title3)
        .buttonStyle(.plain)
    }
}

/// What's behind the player, as the theme has it: Aeri's drifting, blurred cover, the
/// cover itself, or a plain color.
struct Backdrop: View {
    var track: Track?
    var theme: Theme
    /// In a preview, nothing moves.
    var still = false
    @State private var image: UIImage?
    @State private var turned = false
    @Environment(\.accessibilityReduceMotion) private var calm

    private var moves: Bool {
        #if DEBUG
        // A test waits for the screen to come to rest.
        if ProcessInfo.processInfo.environment["AERI_TEST_AUDIO"] != nil { return false }
        #endif
        return !still && !calm
    }

    var body: some View {
        ZStack {
            Color(rgb: theme.ground)
            switch theme.backdrop {
            case .solid: EmptyView()
            case .accent_gradient:
                LinearGradient(colors: [(Player.shared.tint ?? .gray).opacity(0.8), .clear], startPoint: .top, endPoint: .bottom)
            case .cover_fullbleed:
                if let image { fill(image).opacity(0.75) }
                Color.black.opacity(0.35)
            case .cover_static:
                if let image { fill(image).saturation(theme.saturation).opacity(theme.brightness) }
            case .kawarp:
                if let image { drifting(image).saturation(theme.saturation).opacity(theme.brightness) }
            }
            LinearGradient(colors: [.black.opacity(0.08), .black.opacity(0.42)], startPoint: .top, endPoint: .bottom)
        }
        .clipped()
        .ignoresSafeArea()
        .task(id: "\(track?.id ?? "")|\(theme.backdrop.rawValue)") {
            guard let track else { return }
            var i: UIImage?
            if let f = Library.shared.artFile(track.id) { i = await Images.shared.load(file: f, px: 180) }
            if i == nil, let a = track.art { i = await Images.shared.load(a, px: 180) }
            let soft = await i?.squared().blurred(theme.backdrop == .cover_fullbleed ? 5 : theme.backdrop == .cover_static ? 16 : 12)
            guard !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: 0.8)) { image = soft }
        }
        .onAppear { if moves { withAnimation(.linear(duration: 70 / theme.speed).repeatForever(autoreverses: false)) { turned = true } } }
    }

    private func fill(_ i: UIImage) -> some View {
        Color.clear.overlay { Image(uiImage: i).resizable().scaledToFill().scaleEffect(1.1) }.clipped()
    }

    /// Soft copies of the cover turning against each other.
    private func drifting(_ i: UIImage) -> some View {
        GeometryReader { g in
            let side = max(g.size.width, g.size.height) * 1.5
            ZStack {
                Image(uiImage: i).resizable().frame(width: side, height: side).rotationEffect(.degrees(turned ? 360 : 0))
                soft(i, side * 0.85).rotationEffect(.degrees(turned ? -720 : 0)).offset(x: side * 0.2, y: -side * 0.16)
                soft(i, side * 0.7).rotationEffect(.degrees(turned ? 810 : 90)).offset(x: -side * 0.2, y: side * 0.2)
            }
            .frame(width: g.size.width, height: g.size.height)
        }
    }

    /// Fading out towards its edge, so no outline shows.
    private func soft(_ i: UIImage, _ side: CGFloat) -> some View {
        Image(uiImage: i).resizable().frame(width: side, height: side)
            .mask { RadialGradient(colors: [.black, .black.opacity(0.7), .clear], center: .center, startRadius: side * 0.12, endRadius: side * 0.5) }
    }
}

private struct Scrubber: View {
    @State private var player = Player.shared
    @State private var dragged: Double?

    var body: some View {
        let at = dragged ?? player.position
        VStack(spacing: 6) {
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.22))
                    Capsule().fill(.white.opacity(0.95)).frame(width: g.size.width * (player.duration > 0 ? min(1, max(0, at / player.duration)) : 0))
                }
                .frame(height: dragged == nil ? 6 : 11).frame(maxHeight: .infinity)
                .contentShape(.rect)
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { d in if player.duration > 0 { dragged = min(1, max(0, d.location.x / g.size.width)) * player.duration } }
                        .onEnded { _ in
                            if let dragged { player.seek(to: dragged) }
                            dragged = nil
                        }
                )
            }
            .frame(height: 24)
            .animation(.snappy(duration: 0.2), value: dragged == nil)
            HStack {
                Text(clock(at))
                Spacer()
                Text("-" + clock(player.duration - at))
            }
            .font(.caption.monospacedDigit()).foregroundStyle(.white.opacity(0.65))
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Position").accessibilityValue(clock(at)).accessibilityIdentifier("position")
        .accessibilityAdjustableAction { player.seek(to: player.position + ($0 == .increment ? 15 : -15)) }
    }
}
