import AVFoundation
import MediaPlayer
import Observation
import SwiftUI

/// The queue and what plays it: AVPlayer, with the next song made ready while one plays.
@MainActor @Observable
final class Player {
    static let shared = Player()

    enum Repeat: Int { case off, all, one }

    /// A place in the queue: a song can be in it twice.
    struct Entry: Identifiable, Hashable, Codable {
        var id = UUID()
        var track: Track
    }

    private(set) var queue: [Entry] = []
    private(set) var index = 0
    /// Whether the listener wants it playing, which it may still be loading for.
    private(set) var playing = false
    private(set) var loading = false
    private(set) var position = 0.0
    private(set) var duration = 0.0
    private(set) var shuffled = false
    private(set) var repeats = Repeat.off
    private(set) var tint: Color?
    /// The cover's liveliest color, which themes can highlight in.
    private(set) var vivid: Color?
    var problem: String?
    /// When the sleep timer stops the music; `sleepAtEnd` instead waits for the song's end.
    private(set) var sleepAt: Date?
    private(set) var sleepAtEnd = false

    var autoplay: Bool { didSet { UserDefaults.standard.set(autoplay, forKey: "autoplay") } }
    var evenVolume: Bool { didSet { UserDefaults.standard.set(evenVolume, forKey: "evenVolume"); applyVolume() } }

    var current: Track? { queue.indices.contains(index) ? queue[index].track : nil }
    /// Where it is this instant, for lyrics; `position` moves in steps.
    var now: Double {
        let t = av.currentTime().seconds
        return av.currentItem != nil && !seeking && t.isFinite ? t : position
    }
    var upNext: ArraySlice<Entry> { queue.dropFirst(index + 1) }

    @ObservationIgnored private let av = AVQueuePlayer()
    /// The queue as it was before it was shuffled.
    @ObservationIgnored private var unshuffled: [Entry] = []
    @ObservationIgnored private var items: [ObjectIdentifier: (entry: UUID, loudness: Double?, length: Double?)] = [:]
    /// The entry YouTube's history was told of.
    @ObservationIgnored private var reported: UUID?
    @ObservationIgnored private var streams: [String: (info: StreamInfo, at: Date)] = [:]
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var nextTask: Task<Void, Never>?
    @ObservationIgnored private var nextFor: UUID?
    @ObservationIgnored private var radioTask: Task<Void, Never>?
    @ObservationIgnored private var sleepTask: Task<Void, Never>?
    @ObservationIgnored private var watches: [NSKeyValueObservation] = []
    /// Fresh links asked for the entry that's playing, after its own stopped working.
    @ObservationIgnored private var retries: (entry: UUID?, count: Int) = (nil, 0)
    @ObservationIgnored private var failuresInRow = 0
    /// The listener chose the current song, rather than the queue coming to it.
    @ObservationIgnored private var picked = false
    @ObservationIgnored private var seeking = false
    @ObservationIgnored private var interrupted = false
    @ObservationIgnored private var artwork: (id: String, art: MPMediaItemArtwork)?

    private init() {
        let d = UserDefaults.standard
        autoplay = d.object(forKey: "autoplay") as? Bool ?? true
        evenVolume = d.object(forKey: "evenVolume") as? Bool ?? true
        av.actionAtItemEnd = .advance
        av.audiovisualBackgroundPlaybackPolicy = .continuesIfPossible
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default, policy: .longFormAudio)
        watch()
        commands()
        restore()
    }

    // MARK: Starting

    /// Play `tracks` from `start` on.
    func play(_ tracks: [Track], at start: Int = 0, shuffle: Bool = false) {
        guard !tracks.isEmpty else { return }
        radioTask?.cancel()
        queue = tracks.map { Entry(track: $0) }
        unshuffled = queue
        shuffled = shuffle
        if shuffle {
            queue.shuffle()
            index = 0
        } else {
            index = min(max(start, 0), queue.count - 1)
        }
        failuresInRow = 0
        picked = true
        load()
    }

    /// Play one song, then others like it.
    func playWithRadio(_ t: Track) {
        play([t])
        extendWithRadio()
    }

    /// A list's or artist's own mix.
    func playMix(_ mix: String) {
        radioTask?.cancel()
        radioTask = Task {
            do {
                let tracks = try await Core.radio("", mix: mix)
                if !Task.isCancelled { play(tracks) }
            } catch is CancellationError {
            } catch { problem = error.localizedDescription }
        }
    }

    func playNext(_ tracks: [Track]) {
        guard current != nil else { return play(tracks) }
        let entries = tracks.map { Entry(track: $0) }
        queue.insert(contentsOf: entries, at: index + 1)
        if let i = unshuffled.firstIndex(where: { $0.id == queue[index].id }) { unshuffled.insert(contentsOf: entries, at: i + 1) }
        changed()
    }

    func addToQueue(_ tracks: [Track]) {
        guard current != nil else { return play(tracks) }
        let entries = tracks.map { Entry(track: $0) }
        queue += entries
        unshuffled += entries
        changed()
    }

    // MARK: Queue

    func jump(to entry: UUID) {
        guard let i = queue.firstIndex(where: { $0.id == entry }) else { return }
        index = i
        failuresInRow = 0
        picked = true
        load()
    }

    /// `offsets` count from the song after the current one, as the Up next list shows them.
    func removeUpNext(_ offsets: IndexSet) {
        let gone = Set(offsets.compactMap { queue.indices.contains($0 + index + 1) ? queue[$0 + index + 1].id : nil })
        queue.removeAll { gone.contains($0.id) }
        unshuffled.removeAll { gone.contains($0.id) }
        changed()
    }

    func moveUpNext(_ from: IndexSet, to: Int) {
        var next = Array(upNext)
        next.move(fromOffsets: from, toOffset: to)
        queue.replaceSubrange((index + 1)..., with: next)
        if !shuffled { unshuffled = queue }
        changed()
    }

    func clearUpNext() {
        guard current != nil else { return }
        let gone = Set(upNext.map(\.id))
        queue.removeAll { gone.contains($0.id) }
        unshuffled.removeAll { gone.contains($0.id) }
        changed()
    }

    func toggleShuffle() {
        guard queue.indices.contains(index) else { return }
        let now = queue[index]
        shuffled.toggle()
        if shuffled {
            unshuffled = queue
            queue = [now] + queue.filter { $0.id != now.id }.shuffled()
            index = 0
        } else {
            queue = unshuffled
            index = queue.firstIndex { $0.id == now.id } ?? 0
        }
        changed()
    }

    func cycleRepeat() {
        repeats = Repeat(rawValue: (repeats.rawValue + 1) % 3) ?? .off
        changed()
    }

    /// The queue changed: what was made ready may no longer be next.
    private func changed() {
        prepareNext()
        store()
        updateNowPlaying()
    }

    // MARK: Controls

    func toggle() { playing ? pause() : resume() }

    func resume() {
        guard current != nil else { return }
        playing = true
        if av.currentItem == nil {
            retries = (nil, 0)
            failuresInRow = 0
            return load(from: position)
        }
        activate()
        av.play()
        updateNowPlaying()
    }

    func pause() {
        playing = false
        av.pause()
        store()
        updateNowPlaying()
    }

    func next() {
        guard let i = following(skipping: true) else {
            seek(to: 0)
            return pause()
        }
        failuresInRow = 0
        index = i
        picked = true
        load()
    }

    func previous() {
        if position > 4 || index == 0 { return seek(to: 0) }
        index -= 1
        failuresInRow = 0
        picked = true
        load()
    }

    func seek(to seconds: Double) {
        let to = max(0, duration > 0 ? min(seconds, duration - 0.5) : seconds)
        position = to
        guard av.currentItem != nil else { return }
        seeking = true
        av.seek(to: CMTime(seconds: to, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            Task { @MainActor in
                self?.seeking = false
                self?.updateNowPlaying()
            }
        }
    }

    func sleep(minutes: Int?) {
        sleepTask?.cancel()
        sleepAtEnd = false
        sleepAt = minutes.map { Date.now.addingTimeInterval(Double($0) * 60) }
        guard let minutes else { return }
        sleepTask = Task {
            try? await Task.sleep(for: .seconds(minutes * 60))
            guard !Task.isCancelled else { return }
            sleepAt = nil
            pause()
        }
    }

    func sleepAtSongEnd() {
        sleepTask?.cancel()
        sleepAt = nil
        sleepAtEnd = true
        prepareNext()
    }

    // MARK: Loading

    /// The place after the current one, as repeat has it. `skipping`: the listener asked,
    /// so Repeat one doesn't hold.
    private func following(skipping: Bool = false) -> Int? {
        if repeats == .one, !skipping { return index }
        if index + 1 < queue.count { return index + 1 }
        return repeats == .off || queue.isEmpty ? nil : 0
    }

    private func load(from start: Double = 0) {
        guard queue.indices.contains(index) else { return }
        let entry = queue[index]
        nextTask?.cancel()
        nextFor = nil
        loadTask?.cancel()
        if retries.entry != entry.id { retries = (entry.id, 0) }
        playing = true
        position = start
        duration = Double(entry.track.duration ?? 0)
        activate()

        // Already made ready: straight on to it, with no gap.
        if start == 0, let ready = av.items().dropFirst().first, items[ObjectIdentifier(ready)]?.entry == entry.id, ready.status != .failed {
            av.advanceToNextItem()
            av.play()
            began()
            return
        }
        loading = true
        av.pause()
        av.removeAllItems()
        items = [:]
        began()
        loadTask = Task {
            do {
                let item = try await makeItem(entry)
                guard !Task.isCancelled, queue.indices.contains(index), queue[index].id == entry.id else { return }
                av.removeAllItems()
                av.insert(item, after: nil)
                if start > 0 { await item.seek(to: CMTime(seconds: start, preferredTimescale: 600)) }
                applyVolume()
                if playing { av.play() }
                prepareNext()
            } catch is CancellationError {
            } catch {
                guard !Task.isCancelled else { return }
                failed(error.localizedDescription)
            }
        }
    }

    /// A new song is the current one.
    private func began() {
        store()
        applyVolume()
        updateNowPlaying()
        loadArtwork()
        if let id = current?.id { Account.shared.learnLike(id) }
        prepareNext()
        if autoplay, repeats == .off, index >= queue.count - 2 { extendWithRadio() }
    }

    private func makeItem(_ entry: Entry) async throws -> AVPlayerItem {
        let id = entry.track.id
        let asset: AVURLAsset
        var loudness: Double?
        var length: Double?
        if let file = Library.shared.file(id) {
            asset = AVURLAsset(url: file, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
            loudness = Library.shared.loudness(id)
        } else {
            let info = try await stream(id)
            guard let url = (info.hls ?? info.file).flatMap(URL.init(string:)) else { throw CoreError(message: "YouTube gave no audio for this song") }
            asset = AVURLAsset(url: url, options: [AVURLAssetHTTPUserAgentKey: info.user_agent])
            loudness = info.loudness_db
            // YouTube's plain files show twice their length: go by what it says.
            if info.hls == nil, info.duration_ms > 0 { length = Double(info.duration_ms) / 1000 }
        }
        let item = AVPlayerItem(asset: asset)
        item.audioTimePitchAlgorithm = .timeDomain
        if let length { item.forwardPlaybackEndTime = CMTime(seconds: length, preferredTimescale: 600) }
        items[ObjectIdentifier(item)] = (entry.id, loudness, length)
        return item
    }

    /// Where a song streams from. Links last some hours, but only on the network that asked.
    private func stream(_ id: String) async throws -> StreamInfo {
        if let s = streams[id], s.at.timeIntervalSinceNow > -30 * 60 { return s.info }
        let info = try await Core.stream(id)
        if streams.count > 40 { streams = [:] }
        streams[id] = (info, .now)
        return info
    }

    /// Make the next song ready behind the current one, so it starts without a gap.
    private func prepareNext() {
        let wanted = sleepAtEnd ? nil : following().map { queue[$0] }
        // Repeat one plays the same place again, from a new item.
        if let wanted, nextFor == wanted.id { return }
        nextTask?.cancel()
        nextFor = nil
        // At a song's end the player may not have moved on yet: the one behind is the current
        // one then, and stays.
        let behind = av.currentItem.map { !isCurrent($0) } ?? false
        for item in av.items().dropFirst() where !(behind && isCurrent(item)) {
            av.remove(item)
            items[ObjectIdentifier(item)] = nil
        }
        guard let wanted, av.currentItem != nil else { return }
        nextFor = wanted.id
        nextTask = Task {
            // Skipping through songs shouldn't ask for each one's neighbor.
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            guard let item = try? await makeItem(wanted), !Task.isCancelled, nextFor == wanted.id, av.items().count == 1, let now = av.currentItem, isCurrent(now) else {
                if nextFor == wanted.id { nextFor = nil }
                return
            }
            if av.canInsert(item, after: av.currentItem) { av.insert(item, after: av.currentItem) }
        }
    }

    /// Songs like the last in the queue, after it.
    private func extendWithRadio() {
        guard let last = queue.last?.track else { return }
        radioTask?.cancel()
        radioTask = Task {
            guard let more = try? await Core.radio(last.id), !Task.isCancelled else { return }
            let have = Set(queue.map(\.track.id))
            let entries = more.filter { !have.contains($0.id) }.prefix(25).map { Entry(track: $0) }
            guard !entries.isEmpty, queue.last?.track.id == last.id else { return }
            queue += entries
            unshuffled += entries
            changed()
        }
    }

    private func failed(_ why: String) {
        guard queue.indices.contains(index) else { return }
        let entry = queue[index]
        let at = position
        // A link can stop working (another network, or hours later): try a fresh one.
        if retries.entry == entry.id, retries.count < 2, Library.shared.file(entry.track.id) == nil {
            retries.count += 1
            streams[entry.track.id] = nil
            let count = retries.count
            loading = true
            loadTask?.cancel()
            loadTask = Task {
                try? await Task.sleep(for: .seconds(count))
                if !Task.isCancelled { load(from: at) }
            }
            return
        }
        loading = false
        problem = "Couldn't play “\(entry.track.title)”. \(why)"
        failuresInRow += 1
        // A song that was picked stays, to try again. In the queue's own course it goes on to
        // the next one, but not through a whole queue while offline.
        if !picked, failuresInRow < 3, let i = following(skipping: true), i != index {
            index = i
            load()
        } else {
            playing = false
            av.removeAllItems()
            updateNowPlaying()
        }
    }

    private func applyVolume() {
        let db = av.currentItem.flatMap { items[ObjectIdentifier($0)]?.loudness } ?? 0
        // As YouTube does: loud songs are turned down, quiet ones left alone.
        av.volume = evenVolume && db > 0 ? Float(pow(10, -db / 20)) : 1
    }

    private func activate() { try? AVAudioSession.sharedInstance().setActive(true) }

    // MARK: Watching the player

    private func watch() {
        av.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 4), queue: .main) { [weak self] time in
            MainActor.assumeIsolated { self?.tick(time.seconds) }
        }
        watches = [
            av.observe(\.timeControlStatus) { [weak self] _, _ in Task { @MainActor in self?.statusChanged() } },
            av.observe(\.currentItem) { [weak self] _, _ in Task { @MainActor in self?.itemChanged() } },
            av.observe(\.currentItem?.status) { [weak self] _, _ in Task { @MainActor in self?.itemStatusChanged() } },
        ]
        let center = NotificationCenter.default
        center.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: nil, queue: .main) { [weak self] n in
            let item = (n.object as? AVPlayerItem).map(ObjectIdentifier.init)
            MainActor.assumeIsolated { self?.ended(item) }
        }
        center.addObserver(forName: AVPlayerItem.failedToPlayToEndTimeNotification, object: nil, queue: .main) { [weak self] n in
            let item = (n.object as? AVPlayerItem).map(ObjectIdentifier.init)
            let why = (n.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error)?.localizedDescription ?? ""
            MainActor.assumeIsolated {
                guard let self, let now = self.av.currentItem, ObjectIdentifier(now) == item else { return }
                self.failed(why)
            }
        }
        center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] n in
            let type = (n.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt).flatMap(AVAudioSession.InterruptionType.init)
            let options = AVAudioSession.InterruptionOptions(rawValue: n.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0)
            MainActor.assumeIsolated { self?.interruption(type, resume: options.contains(.shouldResume)) }
        }
        center.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] n in
            let reason = (n.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt).flatMap(AVAudioSession.RouteChangeReason.init)
            // Headphones pulled out.
            if reason == .oldDeviceUnavailable { MainActor.assumeIsolated { self?.pause() } }
        }
    }

    private func tick(_ seconds: Double) {
        guard !seeking, !loading, seconds.isFinite, let item = av.currentItem, isCurrent(item) else { return }
        position = seconds
        if seconds > 3 {
            failuresInRow = 0
            if nextFor == nil { prepareNext() }
        }
        if seconds > 15 { retries.count = 0 }
        if seconds > 30, reported != queue[index].id {
            reported = queue[index].id
            if Account.shared.signedIn { Core.played(queue[index].track.id) }
            Task { await Account.shared.keepAlive() }
        }
        let d = items[ObjectIdentifier(item)]?.length ?? item.duration.seconds
        if d.isFinite, d > 0, abs(d - duration) > 0.5 {
            duration = d
            updateNowPlaying()
        }
    }

    private func isCurrent(_ item: AVPlayerItem) -> Bool {
        queue.indices.contains(index) && items[ObjectIdentifier(item)]?.entry == queue[index].id
    }

    private func statusChanged() {
        switch av.timeControlStatus {
        case .playing: loading = false
        case .waitingToPlayAtSpecifiedRate: if av.currentItem != nil { loading = true }
        default: if av.currentItem?.status == .readyToPlay { loading = false }
        }
        updateNowPlaying()
    }

    private func itemStatusChanged() {
        guard let item = av.currentItem, isCurrent(item) else { return }
        if item.status == .failed { failed(item.error?.localizedDescription ?? "") }
        if item.status == .readyToPlay, !playing { loading = false }
    }

    /// The song ended by itself; AVQueuePlayer goes on to the one made ready, if there is.
    private func ended(_ item: ObjectIdentifier?) {
        guard let item, let entry = items[item]?.entry, queue.indices.contains(index), queue[index].id == entry else { return }
        if sleepAtEnd {
            sleepAtEnd = false
            position = 0
            pause()
            if let i = following() { index = i }
            av.removeAllItems()
            items = [:]
            loadArtwork()
            updateNowPlaying()
            return
        }
        guard let i = following() else {
            playing = false
            position = 0
            // Play starts the last song again.
            av.removeAllItems()
            items = [:]
            updateNowPlaying()
            return
        }
        let ready = av.items().contains { ObjectIdentifier($0) != item && items[ObjectIdentifier($0)]?.entry == queue[i].id }
        index = i
        picked = false
        items[item] = nil
        if ready {
            position = 0
            duration = Double(queue[i].track.duration ?? 0)
            retries = (queue[i].id, 0)
            nextFor = nil
            nextTask?.cancel()
            // The queue player moves on once this notification is over.
            Task { began() }
        } else {
            load()
        }
    }

    private func itemChanged() {
        applyVolume()
        updateNowPlaying()
    }

    private func interruption(_ type: AVAudioSession.InterruptionType?, resume wanted: Bool) {
        switch type {
        case .began:
            interrupted = playing
            pause()
        case .ended:
            if interrupted, wanted { resume() }
            interrupted = false
        default: break
        }
    }

    // MARK: Lock screen and headphones

    private func commands() {
        let c = MPRemoteCommandCenter.shared()
        func on(_ command: MPRemoteCommand, _ act: @escaping @MainActor (Player) -> Void) {
            command.addTarget { [weak self] _ in
                Task { @MainActor in if let self { act(self) } }
                return .success
            }
        }
        on(c.playCommand) { $0.resume() }
        on(c.pauseCommand) { $0.pause() }
        on(c.togglePlayPauseCommand) { $0.toggle() }
        on(c.nextTrackCommand) { $0.next() }
        on(c.previousTrackCommand) { $0.previous() }
        c.changePlaybackPositionCommand.addTarget { [weak self] e in
            guard let to = (e as? MPChangePlaybackPositionCommandEvent)?.positionTime else { return .commandFailed }
            Task { @MainActor in self?.seek(to: to) }
            return .success
        }
    }

    private func updateNowPlaying() {
        let center = MPNowPlayingInfoCenter.default()
        guard let t = current else {
            center.nowPlayingInfo = nil
            return
        }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: t.title,
            MPMediaItemPropertyArtist: t.artistLine,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: position,
            MPNowPlayingInfoPropertyPlaybackRate: playing && !loading ? 1.0 : 0.0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: 1.0,
        ]
        if duration > 0 { info[MPMediaItemPropertyPlaybackDuration] = duration }
        if let album = t.album?.name { info[MPMediaItemPropertyAlbumTitle] = album }
        if let artwork, artwork.id == t.id { info[MPMediaItemPropertyArtwork] = artwork.art }
        center.nowPlayingInfo = info
        center.playbackState = playing ? .playing : .paused
    }

    /// Outside the main actor: the system asks for the picture on a thread of its own.
    private nonisolated static func artwork(_ image: UIImage) -> MPMediaItemArtwork {
        MPMediaItemArtwork(boundsSize: image.size) { _ in image }
    }

    private func loadArtwork() {
        guard let t = current, artwork?.id != t.id else { return }
        Task {
            var image: UIImage?
            if let file = Library.shared.artFile(t.id) { image = await Images.shared.load(file: file, px: 720) }
            if image == nil, let art = t.art { image = await Images.shared.load(art, px: 720) }
            guard let image, current?.id == t.id else { return }
            let square = image.squared()
            artwork = (t.id, Self.artwork(square))
            withAnimation(.easeInOut(duration: 0.8)) {
                tint = square.tint
                vivid = square.vivid
            }
            updateNowPlaying()
        }
    }

    // MARK: Between launches

    private struct Kept: Codable {
        var queue: [Entry]
        var index: Int
        var position: Double
        var shuffled: Bool
        var repeats: Int
        var unshuffled: [Entry]
    }

    private static let file = URL.applicationSupportDirectory.appending(path: "queue.json")

    func store() {
        let kept = Kept(queue: queue, index: index, position: position, shuffled: shuffled, repeats: repeats.rawValue, unshuffled: unshuffled)
        try? JSONEncoder().encode(kept).write(to: Self.file, options: .atomic)
    }

    private func restore() {
        guard let data = try? Data(contentsOf: Self.file), let k = try? JSONDecoder().decode(Kept.self, from: data), k.queue.indices.contains(k.index) else { return }
        (queue, index, position) = (k.queue, k.index, k.position)
        (shuffled, unshuffled, repeats) = (k.shuffled, k.unshuffled, Repeat(rawValue: k.repeats) ?? .off)
        duration = Double(current?.duration ?? 0)
        loadArtwork()
    }
}

extension UIImage {
    /// Its middle square: video thumbnails are wide.
    func squared() -> UIImage {
        guard let cg = cgImage, cg.width != cg.height else { return self }
        // A 4:3 thumbnail has bars above and below a 16:9 picture.
        let ratio = Double(cg.width) / Double(cg.height)
        let side = Int(ratio > 1.2 && ratio < 1.6 ? Double(cg.height) * 0.75 : Double(min(cg.width, cg.height)))
        let crop = CGRect(x: (cg.width - side) / 2, y: (cg.height - side) / 2, width: side, height: side)
        return cg.cropping(to: crop).map { UIImage(cgImage: $0) } ?? self
    }
}
