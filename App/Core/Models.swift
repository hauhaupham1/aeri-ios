import Foundation

/// What the core tells (core/src/dto.rs).
struct Link: Codable, Hashable {
    var name: String
    var id: String?
}

struct Track: Codable, Hashable, Identifiable {
    var id: String
    var title: String
    var artists: [Link]
    var album: Link?
    var duration: Int?
    var art: String?
    var explicit: Bool
    var video: Bool

    var artistLine: String { artists.map(\.name).joined(separator: ", ") }
}

struct Card: Codable, Hashable {
    enum Kind: String, Codable { case song, album, playlist, artist }
    var kind: Kind
    var id: String
    var title: String
    var subtitle: String
    var art: String?
    var round: Bool
    var track: Track?
}

struct ReleaseSource: Codable, Hashable {
    var browse_id: String
    var params: String
    var continuation: String?
    var single: Bool
}

struct Shelf: Codable, Hashable {
    var title: String
    var strapline: String?
    var cards: [Card]
    var tracks: [Track]
    var more: ReleaseSource?
}

struct Chip: Codable, Hashable {
    var title: String
    var params: String?
    var selected: Bool
}

struct HomePage: Codable {
    var chips: [Chip]
    var shelves: [Shelf]
    var next: String?
}

struct Spelling: Codable {
    var query: String
    var used: Bool
}

struct SearchResults: Codable {
    var top: Card?
    var spelling: Spelling?
    var tracks: [Track]
    var next: String?
    var albums: [Card]
    var artists: [Card]
    var playlists: [Card]
}

struct TrackPage: Codable {
    var tracks: [Track]
    var next: String?
    var set_ids: [String?]?
}

struct Suggestions: Codable {
    var words: [String]
    var hits: [Card]
}

/// An album or playlist.
struct MusicList: Codable, Hashable, Identifiable {
    var id: String
    var is_album: Bool
    var title: String
    var subtitle: String
    var artists: [Link]
    var description: String?
    var art: String?
    var tracks: [Track]
    var mix: String?
    var count: Int?
    var next: String?
    /// The account's own, which it can change.
    var owned: Bool?
    /// The playlist's id that saves an album to the library.
    var save_id: String?
    /// Each song's place in a playlist, for taking it out.
    var set_ids: [String?]?
}

struct ArtistPage: Codable {
    var id: String
    var name: String
    var art: String?
    var monthly_audience: Int?
    var mix: String?
    var description: String?
    var top: [Track]
    var top_playlist: String?
    var subscribed: Bool?
    var channel_id: String?
    var shelves: [Shelf]
}

struct ReleasePage: Codable {
    var cards: [Card]
    var more: ReleaseSource?
}

struct Mood: Codable, Hashable {
    var title: String
    var params: String
    var color: UInt32
}

struct MoodGroup: Codable, Hashable {
    var title: String
    var moods: [Mood]
}

struct MoodPage: Codable {
    var title: String
    var shelves: [Shelf]
}

struct StreamInfo: Codable {
    var hls: String?
    var file: String?
    var duration_ms: Int
    var loudness_db: Double?
    var user_agent: String
}

struct SavedFile: Codable {
    var ext: String
    var bytes: Int
    var duration_ms: Int
    var loudness_db: Double?
}

struct AccountInfo: Codable, Equatable {
    struct Channel: Codable, Hashable {
        var name: String
        var handle: String?
        var page_id: String?
    }
    var signed_in: Bool
    var name: String?
    var photo: String?
    var premium: Bool?
    var channels: [Channel]?
    var channel: String?
}

struct AccountLibrary: Codable {
    var playlists: [Card]
    var albums: [Card]
    var artists: [Card]
}

struct Rating: Codable { var liked: Bool? }
struct SessionState: Codable { var ended: Bool }
struct Created: Codable { var id: String }

struct Lyrics: Codable, Hashable {
    struct Part: Codable, Hashable {
        var start: Int
        var dur: Int
        var text: String
        /// Sung behind the lead.
        var bg: Bool
    }
    struct Line: Codable, Hashable {
        var start: Int
        var dur: Int
        var text: String
        var instrumental: Bool
        var agent: String?
        var parts: [Part]
        var romanization: String?
        var translation: String?
    }
    enum Sync: String, Codable { case none, line, word }
    var provider: String
    var key: String
    var sync: Sync
    var songwriters: [String]
    var link: String?
    var lines: [Line]
}

struct LyricsSet: Codable { var sources: [Lyrics] }

struct Nothing: Codable {}
