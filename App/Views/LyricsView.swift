import SwiftUI

/// Aeri's karaoke lyrics: each word lights up as it's sung.
struct LyricsView: View {
    var track: Track
    @State private var sources: [Lyrics]?
    @State private var key: String?
    @State private var problem: String?
    @State private var active: Int?
    @State private var heldUntil = Date.distantPast
    @State private var player = Player.shared
    @State private var themes = Themes.shared

    private var shown: Lyrics? { sources?.first { $0.key == key } ?? sources?.first }

    var body: some View {
        Group {
            if let l = shown {
                page(l)
            } else if sources != nil || problem != nil {
                ContentUnavailableView(problem == nil ? "No lyrics for this song" : "Couldn't get the lyrics", systemImage: "quote.bubble", description: problem.map { Text($0) })
            } else {
                ProgressView().controlSize(.large).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: track.id) {
            (sources, key, problem, active) = (nil, nil, nil, nil)
            do { sources = try await Core.lyrics(track) } catch is CancellationError {} catch { problem = error.localizedDescription }
        }
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
    }

    private func page(_ l: Lyrics) -> some View {
        ScrollViewReader { scroll in
            ScrollView(showsIndicators: false) {
                LazyVStack(alignment: .leading, spacing: l.sync == .none ? 12 : 22) {
                    ForEach(Array(l.lines.enumerated()), id: \.offset) { i, line in
                        LineView(line: line, sync: l.sync, distance: l.sync == .none ? nil : i - (active ?? -1), held: heldUntil > .now, theme: themes.current)
                            .id(i)
                            .onTapGesture {
                                guard l.sync != .none else { return }
                                player.seek(to: Double(line.start) / 1000)
                                heldUntil = .distantPast
                            }
                    }
                    credits(l)
                }
                .padding(.vertical, 120)
            }
            .mask { LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.1), .init(color: .black, location: 0.86), .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom) }
            // Looking around on your own: it follows again a few seconds later.
            .simultaneousGesture(DragGesture(minimumDistance: 8).onChanged { _ in heldUntil = .now.addingTimeInterval(4) })
            .task(id: l.key + track.id) {
                guard l.sync != .none else { return }
                active = nil
                while !Task.isCancelled {
                    let ms = Int(player.now * 1000) + 120
                    let now = l.lines.lastIndex { $0.start <= ms }
                    if now != active { withAnimation(.easeInOut(duration: 0.4)) { active = now } }
                    if let now, heldUntil < .now, now != followed {
                        withAnimation(.smooth(duration: 0.6)) { scroll.scrollTo(now, anchor: UnitPoint(x: 0.5, y: 0.36)) }
                        followed = now
                    } else if heldUntil > .now { followed = nil }
                    try? await Task.sleep(for: .milliseconds(80))
                }
            }
        }
        .accessibilityIdentifier("lyrics")
    }

    /// The line last scrolled to.
    @State private var followed: Int?

    private func credits(_ l: Lyrics) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if !l.songwriters.isEmpty { Text("Written by " + l.songwriters.joined(separator: ", ")) }
            Menu {
                ForEach(sources ?? [], id: \.key) { s in
                    Button { key = s.key; followed = nil } label: {
                        Text("\(s.provider), \(["none": "not timed", "line": "by line", "word": "by word"][s.sync.rawValue] ?? "")")
                        if s.key == l.key { Image(systemName: "checkmark") }
                    }
                }
            } label: { Label("Lyrics from \(l.provider)", systemImage: "chevron.up.chevron.down") }
            if let u = l.link.flatMap(URL.init(string:)) { SwiftUI.Link("See them on \(l.provider)", destination: u) }
        }
        .font(.footnote).foregroundStyle(.white.opacity(0.6)).tint(.white.opacity(0.75)).padding(.top, 20)
    }
}

private struct LineView: View {
    var line: Lyrics.Line
    var sync: Lyrics.Sync
    /// Lines from the one being sung; nil when they aren't timed.
    var distance: Int?
    var held: Bool
    var theme: Theme

    var body: some View {
        let right = line.agent == "v2"
        VStack(alignment: right ? .trailing : .leading, spacing: 6) {
            if line.instrumental {
                if distance == 0 { Dots(line: line) }
            } else if distance == 0, sync == .word, !line.parts.isEmpty {
                TimelineView(.animation(minimumInterval: 1 / 40)) { _ in
                    let ms = Player.shared.now * 1000
                    VStack(alignment: right ? .trailing : .leading, spacing: 6) {
                        sung(line.parts.filter { !$0.bg }, ms)
                        if line.parts.contains(where: \.bg) { sung(line.parts.filter(\.bg), ms).font(.system(size: 19, weight: .semibold)) }
                    }
                }
            } else {
                Text(line.text).foregroundStyle(.white.opacity(distance == nil ? 0.92 : distance == 0 ? 1 : theme.lyricsDim))
            }
            if let r = line.romanization { Text(r).font(.system(size: 17, weight: .medium)).foregroundStyle(.white.opacity(distance == 0 ? 0.75 : theme.lyricsDim)) }
            if let t = line.translation { Text(t).font(.system(size: 16, weight: .medium)).foregroundStyle(.white.opacity(distance == 0 ? 0.65 : theme.lyricsDim)) }
        }
        .font(.system(size: distance == nil ? 21 : 29, weight: theme.lyricsBold))
        .multilineTextAlignment(right ? .trailing : .leading)
        .frame(maxWidth: .infinity, alignment: right ? .trailing : .leading)
        .scaleEffect(distance == 0 || distance == nil ? 1 : 0.96, anchor: right ? .trailing : .leading)
        .blur(radius: blur)
        .contentShape(.rect)
    }

    /// Further lines are softer, as the theme has it.
    private var blur: Double {
        guard let distance, distance != 0, !held, !theme.lyricsBlur.isEmpty else { return 0 }
        return min(4, theme.lyricsBlur[min(abs(distance), theme.lyricsBlur.count) - 1] * 0.45)
    }

    private func sung(_ parts: [Lyrics.Part], _ ms: Double) -> Text {
        parts.reduce(Text("")) { text, p in
            let done = p.dur > 0 ? min(1, max(0, (ms - Double(p.start)) / Double(p.dur))) : ms >= Double(p.start) ? 1 : 0
            return text + Text(p.text).foregroundStyle(.white.opacity(theme.lyricsDim + (1 - theme.lyricsDim) * done))
        }
    }
}

/// Three dots that fill over a break in the singing.
private struct Dots: View {
    var line: Lyrics.Line
    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30)) { _ in
            let done = min(1, max(0, (Player.shared.now * 1000 - Double(line.start)) / Double(max(1, line.dur))))
            HStack(spacing: 9) {
                ForEach(0..<3) { i in Circle().fill(.white.opacity(0.25 + 0.75 * min(1, max(0, done * 3 - Double(i))))).frame(width: 13, height: 13) }
            }
            .scaleEffect(1 + 0.08 * sin(done * 30))
        }
        .frame(height: 30)
    }
}
