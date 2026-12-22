import Foundation
import Observation

/// The signed-in Google account, and its library on YouTube Music.
@MainActor @Observable
final class Account {
    static let shared = Account()

    private(set) var info: AccountInfo?
    private(set) var library: AccountLibrary?
    private(set) var loading = false
    private(set) var problem: String?
    /// Changes with each sign-in, sign-out and channel: pages made for one load again.
    private(set) var version = 0
    /// Songs whose like is known or was changed here.
    private(set) var likes: [String: Bool] = [:]
    /// Songs being added to a playlist, while the list to pick from shows.
    var adding: Track?

    var signedIn: Bool { info?.signed_in == true }

    @ObservationIgnored private var kept = Date.distantPast
    private static let file = URL.applicationSupportDirectory.appending(path: "account.json")

    private struct Saved: Codable {
        var info: AccountInfo
        var library: AccountLibrary?
    }

    private init() {
        // Shown at once, and while offline.
        if Keychain.session != nil, let d = try? Data(contentsOf: Self.file), let s = try? JSONDecoder().decode(Saved.self, from: d) {
            info = s.info
            library = s.library
        }
        #if DEBUG
        if TestAudio.account {
            info = AccountInfo(signed_in: true, name: "Test Listener", premium: false)
            Task {
                if let r = try? await Core.search("hozier") { library = AccountLibrary(playlists: r.playlists, albums: r.albums, artists: r.artists) }
            }
        }
        #endif
    }

    private func save() {
        guard let info, info.signed_in else {
            try? FileManager.default.removeItem(at: Self.file)
            return
        }
        try? JSONEncoder().encode(Saved(info: info, library: library)).write(to: Self.file, options: .atomic)
    }

    func signIn(_ cookie: String) async throws {
        info = try await Core.signIn(cookie)
        changed()
        await reload()
    }

    func signOut() async {
        await Core.signOut()
        info = nil
        library = nil
        changed()
        save()
    }

    func use(channel id: String?) async {
        do {
            info = try await Core.switchChannel(id)
            library = nil
            changed()
            await reload()
        } catch { Player.shared.problem = error.localizedDescription }
    }

    private func changed() {
        likes = [:]
        version += 1
        save()
    }

    /// At launch and on coming back: keep the session alive, then read what's new.
    func wake() async {
        #if DEBUG
        if TestAudio.account { return }
        #endif
        guard Keychain.session != nil else { return }
        await keepAlive()
        guard Keychain.session != nil else { return }
        if let i = try? await Core.account(), i.signed_in, i.name != nil { info = i }
        await reload()
    }

    /// Google wants a session's cookies renewed while it's used, or takes it for a stolen one.
    func keepAlive() async {
        guard Keychain.session != nil, kept.timeIntervalSinceNow < -9 * 60 else { return }
        kept = .now
        if let s = try? await Core.refresh(), s.ended {
            info = nil
            library = nil
            changed()
            Player.shared.problem = "Google signed you out. Sign in again in Settings."
        }
    }

    func reload() async {
        guard signedIn, !loading else { return }
        loading = true
        defer { loading = false }
        do {
            library = try await Core.library()
            problem = nil
            save()
        } catch { problem = error.localizedDescription }
    }

    // MARK: Changes to the library

    private func change(_ act: @escaping () async throws -> Void) {
        Task {
            do { try await act() } catch { Player.shared.problem = error.localizedDescription }
        }
    }

    func like(_ id: String, _ on: Bool) {
        likes[id] = on
        change { try await Core.like(id, on) }
    }

    /// Whether the account likes the song that's playing.
    func learnLike(_ id: String) {
        guard signedIn, likes[id] == nil else { return }
        Task { if let l = try? await Core.rating(id), likes[id] == nil { likes[id] = l } }
    }

    func save(list id: String, _ on: Bool) {
        change {
            try await Core.save(list: id, on)
            await self.reload()
        }
    }

    func subscribe(_ channel: String, _ on: Bool) {
        change {
            try await Core.subscribe(channel, on)
            await self.reload()
        }
    }

    func add(_ t: Track, to playlist: String) { change { try await Core.add([t.id], to: playlist) } }

    func create(_ title: String, with t: Track?) {
        change {
            _ = try await Core.createPlaylist(title, t.map { [$0.id] } ?? [])
            // It takes a moment to be listed.
            try? await Task.sleep(for: .seconds(1))
            await self.reload()
        }
    }

    func delete(playlist id: String) {
        library?.playlists.removeAll { $0.id == id }
        change { try await Core.deletePlaylist(id) }
    }
}
