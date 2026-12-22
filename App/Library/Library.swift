import Foundation
import Observation
import UIKit

/// The songs kept on this phone: liked ones, downloads, and the albums and playlists they
/// were downloaded with.
@MainActor @Observable
final class Library {
    static let shared = Library()

    struct Download: Codable, Identifiable {
        var track: Track
        var file: String
        var bytes: Int
        var loudness: Double?
        var added: Date
        var id: String { track.id }
    }

    enum State: Equatable {
        case none, waiting, downloading(Double), done, failed(String)
    }

    private struct Saved: Codable {
        var liked: [Track] = []
        var downloads: [Download] = []
        /// Asked for and not done yet: picked up again at the next launch.
        var pending: [Track] = []
        var collections: [MusicList] = []
        var searches: [String] = []
    }

    private(set) var liked: [Track]
    private(set) var downloads: [Download]
    private(set) var pending: [Track]
    private(set) var collections: [MusicList]
    private(set) var searches: [String]
    private(set) var progress: [String: Double] = [:]
    private(set) var failures: [String: String] = [:]
    /// The songs of `failures`, to try again.
    private(set) var failed: [Track] = []

    @ObservationIgnored private var byID: [String: Download] = [:]
    @ObservationIgnored private var active: Set<String> = []
    @ObservationIgnored private var background: UIBackgroundTaskIdentifier = .invalid

    private static let folder = URL.applicationSupportDirectory.appending(path: "Songs")
    private static let index = URL.applicationSupportDirectory.appending(path: "library.json")
    private static let atOnce = 2

    private init() {
        var folder = Self.folder
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // Songs can be downloaded again: they don't belong in iCloud's backup.
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? folder.setResourceValues(values)

        let read = try? Data(contentsOf: Self.index)
        let saved = read.flatMap { try? JSONDecoder().decode(Saved.self, from: $0) } ?? Saved()
        if let read, (try? JSONDecoder().decode(Saved.self, from: read)) == nil {
            // Unreadable: kept beside it, rather than overwritten by an empty one.
            try? read.write(to: Self.index.appendingPathExtension("unreadable"))
        }
        liked = saved.liked
        downloads = saved.downloads.filter { FileManager.default.fileExists(atPath: Self.folder.appending(path: $0.file).path(percentEncoded: false)) }
        pending = saved.pending
        collections = saved.collections
        searches = saved.searches
        byID = Dictionary(downloads.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
    }

    private func save() {
        let all = Saved(liked: liked, downloads: downloads, pending: pending, collections: collections, searches: searches)
        try? JSONEncoder().encode(all).write(to: Self.index, options: .atomic)
    }

    // MARK: Liked songs

    /// On YouTube when signed in, as far as it's known, and on this phone.
    func isLiked(_ id: String) -> Bool { Account.shared.likes[id] ?? liked.contains { $0.id == id } }

    func toggleLike(_ t: Track) {
        let on = !isLiked(t.id)
        liked.removeAll { $0.id == t.id }
        if on { liked.insert(t, at: 0) }
        if Account.shared.signedIn { Account.shared.like(t.id, on) }
        save()
    }

    // MARK: Searches

    func remember(search: String) {
        searches.removeAll { $0.caseInsensitiveCompare(search) == .orderedSame }
        searches = Array(([search] + searches).prefix(12))
        save()
    }

    func forgetSearches() {
        searches = []
        save()
    }

    // MARK: Downloads

    func state(_ id: String) -> State {
        // Read through the observed lists, so views follow them.
        if downloads.contains(where: { $0.id == id }) { return .done }
        if let p = progress[id] { return .downloading(p) }
        if pending.contains(where: { $0.id == id }) { return .waiting }
        if let f = failures[id] { return .failed(f) }
        return .none
    }

    func file(_ id: String) -> URL? { byID[id].map { Self.folder.appending(path: $0.file) } }
    func loudness(_ id: String) -> Double? { byID[id]?.loudness }

    func artFile(_ id: String) -> URL? {
        guard byID[id] != nil else { return nil }
        let url = Self.folder.appending(path: "\(id).jpg")
        return FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) ? url : nil
    }

    var bytes: Int { downloads.reduce(0) { $0 + $1.bytes } }

    func download(_ tracks: [Track]) {
        for t in tracks where byID[t.id] == nil && !pending.contains(where: { $0.id == t.id }) {
            clearFailure(t.id)
            pending.append(t)
        }
        save()
        work()
    }

    /// Keep a whole album or playlist: its page, and every song on it.
    func download(_ c: MusicList) {
        collections.removeAll { $0.id == c.id }
        collections.insert(c, at: 0)
        download(c.tracks)
    }

    func isSaved(_ collection: String) -> Bool { collections.contains { $0.id == collection } }
    func saved(_ collection: String) -> MusicList? { collections.first { $0.id == collection } }

    /// How much of a list is on the phone, 0 to 1.
    func share(of tracks: [Track]) -> Double {
        guard !tracks.isEmpty else { return 0 }
        let here = Set(downloads.map(\.id))
        let sum = tracks.reduce(0.0) { $0 + (here.contains($1.id) ? 1 : progress[$1.id] ?? 0) }
        return sum / Double(tracks.count)
    }

    func remove(_ id: String) {
        if active.contains(id) { Core.cancelDownload(id) }
        pending.removeAll { $0.id == id }
        progress[id] = nil
        clearFailure(id)
        if let d = byID.removeValue(forKey: id) {
            try? FileManager.default.removeItem(at: Self.folder.appending(path: d.file))
            try? FileManager.default.removeItem(at: Self.folder.appending(path: "\(id).jpg"))
            downloads.removeAll { $0.id == id }
        }
        save()
    }

    /// Remove a downloaded list, and its songs that no other downloaded list has.
    func remove(collection id: String) {
        guard let c = saved(id) else { return }
        collections.removeAll { $0.id == id }
        let kept = Set(collections.flatMap { $0.tracks.map(\.id) })
        for t in c.tracks where !kept.contains(t.id) { remove(t.id) }
        save()
    }

    func removeAll() {
        collections = []
        for t in pending { remove(t.id) }
        for d in downloads { remove(d.id) }
        failures = [:]
        failed = []
        save()
    }

    private func clearFailure(_ id: String) {
        failures[id] = nil
        failed.removeAll { $0.id == id }
    }

    /// Whether any of these is on its way.
    func isBusy(_ tracks: [Track]) -> Bool {
        let ids = Set(pending.map(\.id))
        return tracks.contains { ids.contains($0.id) }
    }

    /// Start what's waiting, a couple at a time.
    func work() {
        while active.count < Self.atOnce, let t = pending.first(where: { !active.contains($0.id) }) {
            active.insert(t.id)
            progress[t.id] = 0
            Task { await fetch(t) }
        }
        // Finish what's going on when the app is left (playing keeps it running anyway).
        if !active.isEmpty, background == .invalid {
            background = UIApplication.shared.beginBackgroundTask(withName: "Downloads") { [weak self] in
                MainActor.assumeIsolated { self?.endBackground() }
            }
        } else if active.isEmpty {
            endBackground()
        }
    }

    private func endBackground() {
        guard background != .invalid else { return }
        UIApplication.shared.endBackgroundTask(background)
        background = .invalid
    }

    private func fetch(_ t: Track) async {
        do {
            let f = try await Core.download(t.id, stem: Self.folder.appending(path: t.id)) { p in
                Task { @MainActor in
                    let me = Library.shared
                    if let had = me.progress[t.id], p > had { me.progress[t.id] = p }
                }
            }
            if let art = t.art, let image = await Images.shared.load(art, px: 720), let jpeg = image.jpegData(compressionQuality: 0.88) {
                try? jpeg.write(to: Self.folder.appending(path: "\(t.id).jpg"), options: .atomic)
            }
            // Kept by the core, so they show offline too.
            _ = try? await Core.lyrics(t)
            if pending.contains(where: { $0.id == t.id }) {
                var track = t
                if track.duration == nil, f.duration_ms > 0 { track.duration = f.duration_ms / 1000 }
                let d = Download(track: track, file: "\(t.id).\(f.ext)", bytes: f.bytes, loudness: f.loudness_db, added: .now)
                byID[t.id] = d
                downloads.insert(d, at: 0)
            } else {
                // Removed while its last part came.
                try? FileManager.default.removeItem(at: Self.folder.appending(path: "\(t.id).\(f.ext)"))
                try? FileManager.default.removeItem(at: Self.folder.appending(path: "\(t.id).jpg"))
            }
        } catch {
            if pending.contains(where: { $0.id == t.id }) {
                failures[t.id] = error.localizedDescription
                failed.append(t)
            }
        }
        active.remove(t.id)
        progress[t.id] = nil
        pending.removeAll { $0.id == t.id }
        save()
        work()
    }
}
