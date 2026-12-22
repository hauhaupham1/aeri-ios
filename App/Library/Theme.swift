import Observation
import SwiftUI

/// One of Aeri's themes (App/Themes), as far as its look carries over to a phone.
struct Theme: Identifiable, Hashable {
    enum Accent: Hashable { case cover, color(UInt32), standard }
    enum Backdrop: String { case kawarp, cover_static, cover_fullbleed, accent_gradient, solid }

    var id: String
    var name: String
    var blurb: String
    var creators: [String]
    var accent: Accent
    var backdrop: Backdrop
    var ground: UInt32
    var saturation: Double
    /// How bright the backdrop stays behind the player.
    var brightness: Double
    var speed: Double
    var coverRadius: Double
    var coverShadow: Double
    var centered: Bool
    var lyricsDim: Double
    var lyricsBlur: [Double]
    var lyricsBold: Font.Weight

    init?(_ data: Data) {
        guard let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let id = j["id"] as? String, let name = j["name"] as? String else { return nil }
        func part(_ k: String) -> [String: Any] { j[k] as? [String: Any] ?? [:] }
        func num(_ v: Any?) -> Double? { (v as? NSNumber)?.doubleValue }
        let (bg, ly, co, np) = (part("background"), part("lyrics"), part("cover"), part("now_playing"))
        self.id = id
        self.name = name
        blurb = j["blurb"] as? String ?? ""
        creators = j["creators"] as? [String] ?? []
        accent = switch j["accent"] as? String {
        case "cover", nil: .cover
        case "system": .standard
        case let hex?: Self.hex(hex).map(Accent.color) ?? .cover
        }
        backdrop = Backdrop(rawValue: bg["mode"] as? String ?? "solid") ?? .solid
        ground = (bg["solid"] as? String).flatMap(Self.hex) ?? 0x0c0a0e
        saturation = min(num(bg["saturation"]) ?? 1.3, 2.2)
        brightness = num(bg["np_dim"]) ?? 0.7
        speed = min(max(num(bg["speed"]) ?? 1, 0.4), 4)
        coverRadius = num(co["radius"]) ?? 10
        coverShadow = num(co["shadow"]) ?? 0.4
        centered = np["title_align"] as? String == "center"
        lyricsDim = min(max(num(ly["dim_alpha"]) ?? 0.35, 0.18), 0.6)
        lyricsBlur = (ly["upcoming"] as? [[Any]] ?? []).compactMap { num($0.last) }
        lyricsBold = switch ly["weight"] as? String { case "semibold", "600": .semibold; case "medium", "500": .medium; case "heavy", "extrabold", "800": .heavy; default: .bold }
    }

    static func hex(_ s: String) -> UInt32? { s.hasPrefix("#") && s.count == 7 ? UInt32(s.dropFirst(), radix: 16) : nil }
}

extension Color {
    init(rgb: UInt32) { self.init(red: Double(rgb >> 16 & 255) / 255, green: Double(rgb >> 8 & 255) / 255, blue: Double(rgb & 255) / 255) }
}

@MainActor @Observable
final class Themes {
    static let shared = Themes()
    let all: [Theme]
    private(set) var current: Theme

    private init() {
        let files = Bundle.main.urls(forResourcesWithExtension: "json", subdirectory: "Themes") ?? []
        let read = files.compactMap { (try? Data(contentsOf: $0)).flatMap(Theme.init) }
        // Aeri's own first, then by name.
        let own = ["aeri": 0, "classic": 1]
        all = read.sorted { (own[$0.id] ?? 2, $0.name.lowercased()) < (own[$1.id] ?? 2, $1.name.lowercased()) }
        let id = UserDefaults.standard.string(forKey: "theme") ?? "aeri"
        // The app always has its own theme; a build without it can't run at all.
        current = all.first { $0.id == id } ?? all.first ?? Theme(Data(#"{"id":"aeri","name":"Aeri","accent":"cover","background":{"mode":"kawarp"}}"#.utf8))!
    }

    func use(_ t: Theme) {
        withAnimation { current = t }
        UserDefaults.standard.set(t.id, forKey: "theme")
    }

    func accent(of t: Theme) -> Color {
        switch t.accent {
        case .cover: Player.shared.vivid ?? Color(red: 1, green: 0.38, blue: 0.34)
        case .standard: Color(red: 0.3, green: 0.67, blue: 1)
        case let .color(c): Color(rgb: c)
        }
    }
}

extension Color {
    /// The theme's highlight.
    @MainActor static var accent: Color { Themes.shared.accent(of: Themes.shared.current) }
    /// Text on it: some themes highlight in white.
    @MainActor static var onAccent: Color {
        var (r, g, b): (CGFloat, CGFloat, CGFloat) = (0, 0, 0)
        UIColor(accent).getRed(&r, green: &g, blue: &b, alpha: nil)
        return 0.3 * r + 0.59 * g + 0.11 * b > 0.62 ? .black : .white
    }
    @MainActor static var ground: Color { Color(rgb: Themes.shared.current.ground) }
}

struct ThemesView: View {
    @State private var themes = Themes.shared

    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 14), GridItem(.flexible())], spacing: 18) {
                ForEach(themes.all) { t in
                    Button { themes.use(t) } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            preview(t)
                            Text(t.name).font(.subheadline.weight(.semibold)).lineLimit(1)
                            Text(t.creators.joined(separator: ", ")).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(t.name).accessibilityAddTraits(themes.current == t ? .isSelected : [])
                }
            }
            .padding(16)
            Text("Aeri's own themes and the Better Lyrics community's, fitted to the phone. Some details differ from the desktop app.").font(.footnote).foregroundStyle(.secondary).padding(.horizontal, 24).multilineTextAlignment(.center)
        }
        .navigationTitle("Themes")
    }

    private func preview(_ t: Theme) -> some View {
        ZStack {
            Backdrop(track: Player.shared.current, theme: t, still: true)
            VStack(alignment: .leading, spacing: 5) {
                Text("Every word").foregroundStyle(.white.opacity(t.lyricsDim))
                Text("lights up").foregroundStyle(.white)
                Text("as it's sung").foregroundStyle(.white.opacity(t.lyricsDim)).blur(radius: min(1.6, (t.lyricsBlur.first ?? 0) * 0.5))
                Capsule().fill(themes.accent(of: t)).frame(width: 60, height: 4).padding(.top, 6)
            }
            .font(.system(size: 17, weight: t.lyricsBold))
            .frame(maxWidth: .infinity, alignment: .leading).padding(14)
        }
        .frame(height: 118)
        .clipShape(.rect(cornerRadius: 14))
        .overlay { RoundedRectangle(cornerRadius: 14).stroke(themes.current == t ? Color.white : .white.opacity(0.1), lineWidth: themes.current == t ? 2.5 : 1) }
    }
}
