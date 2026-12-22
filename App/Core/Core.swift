import Foundation

/// What went wrong, in words for the listener.
struct CoreError: LocalizedError {
    var message: String
    var errorDescription: String? { message }
}

/// The Rust core (core/src/lib.rs): a request in, JSON out.
enum Core {
    static func start() {
        let dir = URL.applicationSupportDirectory.appending(path: "Core")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        aeri_init(
            dir.path(percentEncoded: false),
            TimeZone.current.identifier,
            Locale.current.language.languageCode?.identifier ?? "en",
            Locale.current.region?.identifier ?? "US",
            Keychain.session ?? "",
            { Keychain.session = $0.map { String(cString: $0) } }
        )
    }

    private final class Call {
        let done: CheckedContinuation<Data, Never>
        let progress: (@Sendable (Double) -> Void)?
        init(done: CheckedContinuation<Data, Never>, progress: (@Sendable (Double) -> Void)?) {
            self.done = done
            self.progress = progress
        }
    }

    private struct Progress: Decodable { var progress: Double }
    private struct Answer<T: Decodable>: Decodable {
        var ok: T?
        var error: String?
    }

    static func ask<T: Decodable>(_ op: String, _ args: [String: Any?] = [:], progress: (@Sendable (Double) -> Void)? = nil) async throws -> T {
        var request: [String: Any] = args.compactMapValues { $0 }
        request["op"] = op
        let body = String(decoding: try JSONSerialization.data(withJSONObject: request), as: UTF8.self)
        let data: Data = await withCheckedContinuation { c in
            let ctx = Unmanaged.passRetained(Call(done: c, progress: progress)).toOpaque()
            aeri_call(body, ctx) { ctx, json, last in
                guard let ctx, let json else { return }
                let data = Data(bytes: json, count: strlen(json))
                let call = Unmanaged<Call>.fromOpaque(ctx)
                if last {
                    call.takeRetainedValue().done.resume(returning: data)
                } else if let p = try? JSONDecoder().decode(Progress.self, from: data) {
                    call.takeUnretainedValue().progress?(p.progress)
                }
            }
        }
        try Task.checkCancellation()
        let answer = try JSONDecoder().decode(Answer<T>.self, from: data)
        if let ok = answer.ok { return ok }
        throw CoreError(message: answer.error ?? "YouTube Music gave no answer")
    }

    static func home(_ params: String?) async throws -> HomePage { try await ask("home", ["params": params]) }
    static func homeMore(_ token: String) async throws -> HomePage { try await ask("home_more", ["token": token]) }
    static func search(_ query: String) async throws -> SearchResults { try await ask("search", ["query": query]) }
    static func searchMore(_ token: String) async throws -> TrackPage { try await ask("search_more", ["token": token]) }
    static func suggestions(_ input: String) async throws -> Suggestions { try await ask("suggestions", ["input": input]) }
    static func artist(_ id: String) async throws -> ArtistPage { try await ask("artist", ["id": id]) }
    static func moods() async throws -> [MoodGroup] { try await ask("moods") }
    static func mood(_ params: String) async throws -> MoodPage { try await ask("mood", ["params": params]) }
    static func stream(_ id: String) async throws -> StreamInfo {
        #if DEBUG
        if let s = TestAudio.stream(id) { return s }
        #endif
        return try await ask("stream", ["id": id])
    }

    static func releases(_ s: ReleaseSource) async throws -> ReleasePage {
        let source: [String: Any] = ["browse_id": s.browse_id, "params": s.params, "continuation": s.continuation ?? NSNull(), "single": s.single]
        return try await ask("releases", ["source": source])
    }

    static func collection(_ id: String, album: Bool) async throws -> MusicList {
        try await ask(album ? "album" : "playlist", ["id": id])
    }

    static func playlistMore(_ token: String) async throws -> TrackPage { try await ask("playlist_more", ["token": token]) }

    /// The songs of a list past those it came with.
    static func rest(of c: MusicList) async throws -> [Track] {
        var (tracks, next) = ([Track](), c.next)
        while let token = next {
            let page = try await playlistMore(token)
            if page.tracks.isEmpty { break }
            tracks += page.tracks
            next = page.next
        }
        return tracks
    }

    /// A song's radio, or with `mix` a list's or artist's own.
    static func radio(_ id: String, mix: String? = nil) async throws -> [Track] {
        let page: TrackPage = try await ask("radio", ["id": id, "mix": mix])
        return page.tracks
    }

    static func download(_ id: String, stem: URL, progress: @escaping @Sendable (Double) -> Void) async throws -> SavedFile {
        #if DEBUG
        if let f = try await TestAudio.download(to: stem) { return f }
        #endif
        return try await ask("download", ["id": id, "stem": stem.path(percentEncoded: false)], progress: progress)
    }

    // MARK: The signed-in account

    static func account() async throws -> AccountInfo { try await ask("account") }
    static func signIn(_ cookie: String) async throws -> AccountInfo { try await ask("sign_in", ["cookie": cookie]) }
    static func switchChannel(_ id: String?) async throws -> AccountInfo { try await ask("switch_channel", ["page_id": id]) }
    static func signOut() async { let _: Nothing? = try? await ask("sign_out") }
    static func refresh() async throws -> SessionState { try await ask("refresh") }
    static func library() async throws -> AccountLibrary { try await ask("library") }
    static func history() async throws -> [Track] {
        let p: TrackPage = try await ask("history")
        return p.tracks
    }
    static func rating(_ id: String) async throws -> Bool? {
        let r: Rating = try await ask("rating", ["id": id])
        return r.liked
    }
    static func like(_ id: String, _ on: Bool) async throws { let _: Nothing = try await ask("like", ["id": id, "on": on]) }
    static func save(list id: String, _ on: Bool) async throws { let _: Nothing = try await ask("save_list", ["id": id, "on": on]) }
    static func subscribe(_ channel: String, _ on: Bool) async throws { let _: Nothing = try await ask("subscribe", ["channel": channel, "on": on]) }
    static func add(_ ids: [String], to playlist: String) async throws { let _: Nothing = try await ask("add_to_playlist", ["playlist": playlist, "ids": ids]) }
    static func createPlaylist(_ title: String, _ ids: [String]) async throws -> String {
        let c: Created = try await ask("create_playlist", ["title": title, "ids": ids])
        return c.id
    }
    static func remove(_ items: [(String, String)], from playlist: String) async throws {
        let _: Nothing = try await ask("remove_from_playlist", ["playlist": playlist, "items": items.map { [$0.0, $0.1] }])
    }
    static func deletePlaylist(_ id: String) async throws { let _: Nothing = try await ask("delete_playlist", ["playlist": id]) }
    static func played(_ id: String) { Task { let _: Nothing? = try? await ask("played", ["id": id]) } }

    static func lyrics(_ t: Track) async throws -> [Lyrics] {
        let s: LyricsSet = try await ask("lyrics", ["id": t.id, "title": t.title, "artist": t.artistLine, "album": t.album?.name, "duration": t.duration])
        return s.sources
    }

    static func cancelDownload(_ id: String) {
        Task { let _: Nothing? = try? await ask("cancel_download", ["id": id]) }
    }
}
