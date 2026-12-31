import AVFoundation
import AppKit
import Foundation
import Observation

/// Holds the fast-changing playback clock separately from `Player` so 4 Hz time updates only
/// invalidate the leaf scrubber view and never re-render track rows or the surrounding player bar.
@Observable
final class PlaybackProgress {
    var elapsed: TimeInterval = 0
    var duration: TimeInterval = 0
}

/// Plays a list of tracks in order using AVQueuePlayer. Keeps macOS media keys and Now Playing in
/// step, pauses when an audio output device disconnects, and reconciles live folder changes.
@Observable
final class Player {
    private(set) var current: Track?
    /// True while audio plays or is about to play.
    private(set) var isPlaying = false
    /// A short message about a file that couldn't play or download. Clears automatically.
    private(set) var notice: String?
    private(set) var queue: [Track] = []
    private(set) var index: Int?
    /// The destination playlist supplying the current queue.
    private(set) var playlistID: Playlist.ID?
    private(set) var repeatMode: RepeatMode
    private(set) var volume: Float
    private(set) var isMuted: Bool

    /// Dedicated observable clock; only leaf scrubber views should read from this.
    @ObservationIgnored let progress = PlaybackProgress()

    var elapsed: TimeInterval { progress.elapsed }
    var duration: TimeInterval { progress.duration }
    var hasNext: Bool { index.flatMap { trackIndex(after: $0, automatic: false) } != nil }
    var hasTrack: Bool { current != nil }

    /// Bumped on every user playback command so earlier in-flight downloads know they were overtaken.
    @ObservationIgnored private(set) var commandCount = 0
    /// Finds a track under its new name after a rename or move. Provided by Library.
    @ObservationIgnored var locate: ((Track) async -> Track?)?
    /// Fetches a cloud file and returns it with tags read. Provided by Library.
    @ObservationIgnored var download: ((Track) async -> DownloadResult)?

    private struct Entry {
        let item: AVPlayerItem
        let index: Int
        let fileID: UInt64?
        let observation: NSKeyValueObservation

        func at(_ index: Int) -> Entry {
            Entry(item: item, index: index, fileID: fileID, observation: observation)
        }
    }

    @ObservationIgnored private var player = AVQueuePlayer()
    @ObservationIgnored private var entries: [ObjectIdentifier: Entry] = [:]
    @ObservationIgnored private var currentItemID: ObjectIdentifier?
    @ObservationIgnored private var tailItemID: ObjectIdentifier?
    @ObservationIgnored private var failuresInARow = 0
    @ObservationIgnored private var relocatedFileID: UInt64?
    @ObservationIgnored private var relocatingFileID: UInt64?
    @ObservationIgnored private var orphanID: Track.ID?
    @ObservationIgnored private var playerObservations: [NSKeyValueObservation] = []
    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var notificationTokens: [any NSObjectProtocol] = []
    @ObservationIgnored private var wantsToPlay = false
    @ObservationIgnored private var seekGeneration = 0
    @ObservationIgnored private var isSeeking = false
    @ObservationIgnored private var pendingStart: (item: ObjectIdentifier, time: TimeInterval)?
    @ObservationIgnored private var queueGeneration = 0
    @ObservationIgnored private var lastSavedPosition: TimeInterval = 0
    @ObservationIgnored private var lastNonZeroVolume: Float
    @ObservationIgnored private var noticeTask: Task<Void, Never>?

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let nowPlaying: NowPlaying
    @ObservationIgnored private var outputDeviceMonitor: OutputDeviceMonitor?

    private static let trackKey = "lastTrack"
    private static let positionKey = "lastPosition"
    private static let fileIDKey = "lastFileID"
    private static let playlistKey = "lastPlaylist"
    private static let repeatKey = "repeatMode"
    private static let volumeKey = "playerVolume"
    private static let mutedKey = "playerMuted"
    private static let restartThreshold: TimeInterval = 3

    init(defaults: UserDefaults = .standard, registerSystemObservers: Bool = true) {
        self.defaults = defaults
        self.nowPlaying = NowPlaying(isEnabled: registerSystemObservers)
        self.repeatMode = RepeatMode(rawValue: defaults.string(forKey: Self.repeatKey) ?? "") ?? .off
        let storedVolume = defaults.object(forKey: Self.volumeKey) as? Float ?? 1.0
        let clampedVolume = max(0, min(1, storedVolume))
        self.volume = clampedVolume
        self.lastNonZeroVolume = clampedVolume > 0.01 ? clampedVolume : 1.0
        self.isMuted = defaults.bool(forKey: Self.mutedKey)

        player.volume = self.volume
        player.isMuted = self.isMuted
        observePlayer()
        observePlaybackFailures()
        if registerSystemObservers {
            registerRemoteCommands()
            outputDeviceMonitor = OutputDeviceMonitor { [weak self] in
                guard let self, self.isPlaying else { return }
                self.pause()
            }
        }
    }

    // MARK: Controls

    /// Plays `track`, then the tracks after it in `playlist`.
    func play(_ track: Track, in playlist: Playlist) {
        let tracks = playlist.tracks
        guard let start = tracks.firstIndex(where: { $0.id == track.id }) else { return }
        commandCount += 1
        resetFailures()
        catchUpWithPlayer()
        playlistID = playlist.id
        queue = tracks
        wantsToPlay = false
        load(at: start, from: 0)
        startPlaying()
    }

    func togglePlayPause() {
        if isPlaying {
            pause()
        } else {
            resume()
        }
    }

    func resume() {
        commandCount += 1
        resetFailures()
        startPlaying()
    }

    private func startPlaying() {
        guard let index else { return }
        wantsToPlay = true
        guard relocatingFileID == nil || relocatingFileID != current?.fileID else {
            syncPlayState()
            return
        }
        if player.currentItem == nil || player.currentItem?.status == .failed {
            load(at: index, from: progress.elapsed)
        } else {
            // Always start with play() rather than setting rate = 1 directly so defaultRate is honored.
            player.play()
        }
        syncPlayState()
    }

    func pause() {
        commandCount += 1
        wantsToPlay = false
        player.pause()
        syncPlayState()
        savePosition()
    }

    func next() {
        catchUpWithPlayer()
        guard let index, let next = trackIndex(after: index, automatic: false) else { return }
        commandCount += 1
        resetFailures()
        load(at: next, from: 0)
    }

    /// Restarts the current track past 3 seconds, or moves to the previous track near the start.
    func previous() {
        catchUpWithPlayer()
        guard let index else { return }
        commandCount += 1
        resetFailures()
        if progress.elapsed > Self.restartThreshold || (index == 0 && repeatMode == .off) {
            seek(to: 0)
        } else {
            load(at: index == 0 ? queue.count - 1 : index - 1, from: 0)
        }
    }

    func cycleRepeatMode() {
        switch repeatMode {
        case .off: setRepeatMode(.all)
        case .all: setRepeatMode(.one)
        case .one: setRepeatMode(.off)
        }
    }

    func setRepeatMode(_ mode: RepeatMode) {
        guard mode != repeatMode else { return }
        catchUpWithPlayer()
        repeatMode = mode
        defaults.set(mode.rawValue, forKey: Self.repeatKey)
        requeueNext()
        updateCommands()
    }

    func seek(to time: TimeInterval) {
        catchUpWithPlayer()
        guard current != nil, time.isFinite else { return }
        pendingStart = nil
        let target = max(0, progress.duration > 0 ? min(time, progress.duration) : time)
        progress.elapsed = target
        guard let item = player.currentItem else {
            publishNowPlaying()
            return
        }
        if item.status == .unknown {
            pendingStart = (ObjectIdentifier(item), target)
            isSeeking = true
            seekGeneration += 1
            publishNowPlaying()
            return
        }
        isSeeking = true
        seekGeneration += 1
        let generation = seekGeneration
        player.seek(
            to: CMTime(seconds: target, preferredTimescale: 600),
            toleranceBefore: .zero,
            toleranceAfter: .zero
        ) { [weak self] finished in
            Task { @MainActor in self?.seekEnded(generation, finished: finished) }
        }
        publishNowPlaying()
    }

    func seek(by delta: TimeInterval) {
        guard current != nil, progress.duration > 0 else { return }
        seek(to: progress.elapsed + delta)
    }

    func setVolume(_ newValue: Float) {
        let clamped = max(0, min(1, newValue))
        volume = clamped
        if clamped > 0.001 {
            lastNonZeroVolume = clamped
            if isMuted {
                isMuted = false
                player.isMuted = false
                defaults.set(false, forKey: Self.mutedKey)
            }
        }
        player.volume = clamped
        defaults.set(clamped, forKey: Self.volumeKey)
    }

    func adjustVolume(by delta: Float) {
        let base = isMuted ? 0 : volume
        setVolume(base + delta)
    }

    func toggleMute() {
        if isMuted || volume <= 0.001 {
            isMuted = false
            if volume <= 0.001 {
                volume = lastNonZeroVolume
                player.volume = volume
                defaults.set(volume, forKey: Self.volumeKey)
            }
            player.isMuted = false
            defaults.set(false, forKey: Self.mutedKey)
        } else {
            lastNonZeroVolume = volume
            isMuted = true
            player.isMuted = true
            defaults.set(true, forKey: Self.mutedKey)
        }
    }

    /// Reconciles the queue with a fresh listing of the folder. A playing file that is renamed or
    /// moved is followed by its file identity; a trashed file finishes playing as an orphan.
    func libraryChanged(to playlists: [Playlist], allTracks: [Track]) {
        catchUpWithPlayer()
        guard let current, let index else {
            restore(from: playlists, allTracks: allTracks)
            return
        }
        var tracks: [Track]
        if playlistID == .all {
            tracks = allTracks
        } else {
            let playlist =
                playlists.first { $0.id == playlistID }
                ?? Self.home(id: current.id, fileID: current.fileID, in: playlists)
            playlistID = playlist?.id ?? playlistID
            tracks = playlist?.tracks ?? []
        }
        if let match = Self.position(of: current, in: tracks, among: playlists) {
            orphanID = nil
            if current.isDownloaded && !tracks[match].isDownloaded && tracks[match].id == current.id
                && FileManager.default.fileExists(atPath: current.url.path(percentEncoded: false))
            {
                tracks[match] = current
            }
            adopt(tracks, at: match)
        } else {
            let following = queue[(index + 1)...].lazy
                .compactMap { Self.position(of: $0, in: tracks, among: playlists) }.first
            let position = following ?? tracks.endIndex
            tracks.insert(current, at: position)
            orphanID = current.id
            adopt(tracks, at: position)
        }
    }

    private static func position(of track: Track, in tracks: [Track], among playlists: [Playlist]) -> Int? {
        position(id: track.id, fileID: track.fileID, in: tracks, among: playlists)
    }

    private static func position(id: String, fileID: UInt64?, in tracks: [Track], among playlists: [Playlist])
        -> Int?
    {
        if let fileID {
            if let match = tracks.firstIndex(where: { $0.fileID == fileID }) {
                return match
            }
            if playlists.contains(where: { $0.tracks.contains { $0.fileID == fileID } }) {
                return nil
            }
        }
        return tracks.firstIndex { $0.id == id }
    }

    private static func home(id: String, fileID: UInt64?, in playlists: [Playlist]) -> Playlist? {
        playlists.first { position(id: id, fileID: fileID, in: $0.tracks, among: playlists) != nil }
    }

    private func restore(from playlists: [Playlist], allTracks: [Track]) {
        guard let saved = loadSavedPosition() else { return }
        if saved.playlistID == .all {
            if let start = Self.position(id: saved.trackID, fileID: saved.fileID, in: allTracks, among: playlists) {
                playlistID = .all
                queue = allTracks
                load(at: start, from: saved.position)
                return
            }
        }
        let playlist =
            playlists.first {
                $0.id == saved.playlistID
                    && Self.position(id: saved.trackID, fileID: saved.fileID, in: $0.tracks, among: playlists) != nil
            } ?? Self.home(id: saved.trackID, fileID: saved.fileID, in: playlists)
        guard let playlist,
            let start = Self.position(id: saved.trackID, fileID: saved.fileID, in: playlist.tracks, among: playlists)
        else { return }
        playlistID = playlist.id
        queue = playlist.tracks
        load(at: start, from: saved.position)
    }

    /// Stops and clears playback state, used when switching to a different root folder.
    func stop() {
        commandCount += 1
        wantsToPlay = false
        orphanID = nil
        relocatingFileID = nil
        player.pause()
        clearItems()
        queue = []
        index = nil
        playlistID = nil
        current = nil
        progress.elapsed = 0
        progress.duration = 0
        clearSavedPosition()
        syncPlayState()
        publishNowPlaying()
        updateCommands()
    }

    // MARK: Persistence (single load/save pair for easy future per-item resume)

    private struct SavedSession {
        let trackID: Track.ID
        let fileID: UInt64?
        let playlistID: Playlist.ID?
        let position: TimeInterval
    }

    func savePosition() {
        guard let current else { return }
        lastSavedPosition = progress.elapsed
        defaults.set(current.id, forKey: Self.trackKey)
        defaults.set(progress.elapsed, forKey: Self.positionKey)
        defaults.set(current.fileID.map(String.init), forKey: Self.fileIDKey)
        defaults.set(playlistID?.storedValue, forKey: Self.playlistKey)
    }

    private func loadSavedPosition() -> SavedSession? {
        guard let id = defaults.string(forKey: Self.trackKey) else { return nil }
        let fileID = defaults.string(forKey: Self.fileIDKey).flatMap { UInt64($0) }
        let playlist = defaults.string(forKey: Self.playlistKey).flatMap(Playlist.ID.init(storedValue:))
        return SavedSession(
            trackID: id,
            fileID: fileID,
            playlistID: playlist,
            position: defaults.double(forKey: Self.positionKey)
        )
    }

    private func clearSavedPosition() {
        defaults.removeObject(forKey: Self.trackKey)
        defaults.removeObject(forKey: Self.positionKey)
        defaults.removeObject(forKey: Self.fileIDKey)
        defaults.removeObject(forKey: Self.playlistKey)
    }

    // MARK: Queue

    private func load(at index: Int, from time: TimeInterval) {
        clearItems()
        select(index, at: time)
        if let item = enqueue(index) {
            currentItemID = ObjectIdentifier(item)
            start(item, at: time)
        }
        enqueueNext()
        trackChanged()
        startOrHold()
        dropOrphan()
    }

    private func select(_ index: Int, at time: TimeInterval) {
        self.index = index
        current = queue[index]
        progress.elapsed = time
        progress.duration = queue[index].duration ?? 0
    }

    private func dropOrphan() {
        guard let orphanID, current?.id != orphanID else { return }
        self.orphanID = nil
        guard let orphanIndex = queue.firstIndex(where: { $0.id == orphanID }), let index else { return }
        var tracks = queue
        tracks.remove(at: orphanIndex)
        adopt(tracks, at: index > orphanIndex ? index - 1 : index)
    }

    private func start(_ item: AVPlayerItem, at time: TimeInterval) {
        guard time > 0 else { return }
        pendingStart = (ObjectIdentifier(item), time)
        isSeeking = true
    }

    private func startOrHold() {
        if wantsToPlay {
            player.play()
        } else {
            player.pause()
        }
        syncPlayState()
    }

    private func empty() {
        player.pause()
        clearItems()
        syncPlayState()
    }

    @discardableResult
    private func enqueue(_ index: Int) -> AVPlayerItem? {
        let track = queue[index]
        guard track.isDownloaded else {
            fetch(index)
            return nil
        }
        let asset = AVURLAsset(url: track.url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let item = AVPlayerItem(asset: asset)
        let id = ObjectIdentifier(item)
        let observation = item.observe(\.status) { [weak self] _, _ in
            Task { @MainActor in self?.itemStatusChanged(id) }
        }
        entries[id] = Entry(item: item, index: index, fileID: track.fileID, observation: observation)
        player.insert(item, after: nil)
        tailItemID = id
        return item
    }

    private func fetch(_ index: Int) {
        let track = queue[index]
        let generation = queueGeneration
        Task {
            let result = await download?(track) ?? .failed
            guard generation == queueGeneration else { return }
            let isCurrent = player.currentItem == nil && current?.id == track.id
            let slot = isCurrent ? (self.index ?? index) : index
            guard slot < queue.count, queue[slot].id == track.id else { return }
            let fetched: Track
            switch result {
            case .downloaded(let downloaded):
                fetched = downloaded
            case .failed:
                if isCurrent {
                    skip(slot, because: "“\(track.title)” couldn’t be downloaded.")
                }
                return
            case .superseded:
                if isCurrent {
                    load(at: slot, from: progress.elapsed)
                }
                return
            }
            queue[slot] = fetched
            if isCurrent {
                current = fetched
                if let duration = fetched.duration {
                    progress.duration = duration
                }
                publishNowPlaying()
            }
            guard isCurrent || follows(slot), let item = enqueue(slot) else { return }
            if isCurrent {
                currentItemID = ObjectIdentifier(item)
                start(item, at: progress.elapsed)
                enqueueNext()
                startOrHold()
            }
        }
    }

    private func follows(_ slot: Int) -> Bool {
        let items = player.items()
        guard items.count == 1, let entry = entries[ObjectIdentifier(items[0])] else { return false }
        return trackIndex(after: entry.index, automatic: true) == slot
    }

    private func enqueueNext() {
        guard let index, player.items().count == 1, let next = trackIndex(after: index, automatic: true) else {
            return
        }
        enqueue(next)
    }

    private func trackIndex(after index: Int, automatic: Bool) -> Int? {
        guard !queue.isEmpty else { return nil }
        switch repeatMode {
        case .one where automatic: return index
        case .off: return index + 1 < queue.count ? index + 1 : nil
        case .all, .one: return (index + 1) % queue.count
        }
    }

    private func catchUpWithPlayer() {
        if let item = player.currentItem, ObjectIdentifier(item) != currentItemID {
            syncCurrentItem()
        }
    }

    private func requeueNext() {
        guard player.currentItem != nil else { return }
        let queued = player.items().dropFirst()
        if let index, let next = trackIndex(after: index, automatic: true), queued.count == 1,
            let item = queued.first, let entry = entries[ObjectIdentifier(item)],
            (item.asset as? AVURLAsset)?.url == queue[next].url, entry.fileID == queue[next].fileID
        {
            entries[ObjectIdentifier(item)] = entry.at(next)
            return
        }
        for item in queued {
            player.remove(item)
            entries[ObjectIdentifier(item)] = nil
        }
        tailItemID = currentItemID
        queueGeneration += 1
        enqueueNext()
    }

    private func clearItems() {
        player.removeAllItems()
        entries.removeAll()
        currentItemID = nil
        tailItemID = nil
        queueGeneration += 1
        pendingStart = nil
        seekGeneration += 1
        isSeeking = false
    }

    private func adopt(_ tracks: [Track], at start: Int) {
        guard tracks != queue || start != index else { return }
        queue = tracks
        index = start
        current = tracks[start]
        if let currentItemID, let entry = entries[currentItemID] {
            entries[currentItemID] = entry.at(start)
        }
        requeueNext()
        savePosition()
        updateCommands()
        publishNowPlaying()
    }

    private func syncCurrentItem() {
        guard let item = player.currentItem else {
            if let tailItemID, let last = entries[tailItemID] {
                if let currentItemID, currentItemID != tailItemID, entries[currentItemID]?.item.status != .failed {
                    resetFailures()
                }
                if last.item.status == .failed {
                    skip(last)
                } else {
                    resetFailures()
                    advance(past: last.index)
                }
            }
            return
        }
        let id = ObjectIdentifier(item)
        let departed = currentItemID.flatMap { entries[$0] }
        let live = Set(player.items().map(ObjectIdentifier.init))
        entries = entries.filter { live.contains($0.key) }
        guard let entry = entries[id] else { return }
        if id != currentItemID {
            if let departed, departed.item.status == .failed {
                skip(departed)
                return
            }
            if departed != nil {
                resetFailures()
            }
            currentItemID = id
            select(entry.index, at: 0)
            trackChanged()
        }
        applyDuration(of: item)
        if item.status == .failed {
            skip(entry)
        } else {
            enqueueNext()
            dropOrphan()
        }
    }

    private func itemStatusChanged(_ id: ObjectIdentifier) {
        guard let entry = entries[id], entry.item == player.currentItem else { return }
        switch entry.item.status {
        case .failed:
            skip(entry)
        case .readyToPlay:
            applyDuration(of: entry.item)
            if let pendingStart, pendingStart.item == id {
                self.pendingStart = nil
                seek(to: pendingStart.time)
            }
        default:
            break
        }
    }

    private func applyDuration(of item: AVPlayerItem) {
        let itemDuration = item.duration
        guard item.status == .readyToPlay, itemDuration.isNumeric, itemDuration.seconds > 0,
            itemDuration.seconds != progress.duration
        else { return }
        progress.duration = itemDuration.seconds
        publishNowPlaying()
    }

    private func resetFailures() {
        failuresInARow = 0
        relocatedFileID = nil
    }

    private func skip(_ entry: Entry) {
        guard entry.index < queue.count else { return }
        let track = queue[entry.index]
        if let fileID = track.fileID, let locate {
            if fileID == relocatingFileID {
                empty()
                return
            }
            if fileID != relocatedFileID {
                relocate(
                    track,
                    at: entry.index,
                    failedURL: (entry.item.asset as? AVURLAsset)?.url ?? track.url,
                    wasCurrent: ObjectIdentifier(entry.item) == currentItemID,
                    fileID: fileID,
                    with: locate
                )
                return
            }
        }
        skip(entry.index, because: "“\(track.title)” can’t be played.")
    }

    private func relocate(
        _ track: Track,
        at index: Int,
        failedURL: URL,
        wasCurrent: Bool,
        fileID: UInt64,
        with locate: @escaping (Track) async -> Track?
    ) {
        if !wasCurrent {
            select(index, at: 0)
            trackChanged()
        }
        empty()
        relocatingFileID = fileID
        Task {
            let found = await locate(track)
            if let found, found.url != failedURL {
                for slot in queue.indices where queue[slot].fileID == fileID {
                    queue[slot] = found
                }
            }
            guard relocatingFileID == fileID else { return }
            relocatingFileID = nil
            guard let index = self.index, current?.isSameFile(as: track) == true else { return }
            relocatedFileID = fileID
            if let found, found.url != failedURL {
                load(at: index, from: self.progress.elapsed)
            } else if found != nil {
                skip(index, because: "“\(track.title)” can’t be played.")
            } else {
                skip(index, because: "“\(track.title)” isn’t in the folder any more.")
            }
        }
    }

    private func skip(_ index: Int, because message: String) {
        announce(message)
        failuresInARow += 1
        if wantsToPlay, failuresInARow < queue.count, let next = trackIndex(after: index, automatic: false) {
            load(at: next, from: 0)
        } else if queue.count == 1, queue[index].id == orphanID {
            // The whole playlist was deleted and its last loaded track is gone too: nothing is left to play.
            stop()
        } else {
            wantsToPlay = false
            failuresInARow = 0
            empty()
        }
    }

    private func advance(past index: Int) {
        if let next = trackIndex(after: index, automatic: true) {
            load(at: next, from: 0)
        } else {
            finished()
        }
    }

    private func finished() {
        wantsToPlay = false
        guard !queue.isEmpty else { return }
        load(at: 0, from: 0)
        savePosition()
    }

    private func trackChanged() {
        lastSavedPosition = progress.elapsed
        savePosition()
        updateCommands()
        publishNowPlaying()
    }

    func announce(_ message: String) {
        if let window = NSApp?.keyWindow ?? NSApp?.mainWindow {
            NSAccessibility.post(
                element: window,
                notification: .announcementRequested,
                userInfo: [
                    .announcement: message,
                    .priority: NSAccessibilityPriorityLevel.high.rawValue,
                ]
            )
        }
        notice = message
        noticeTask?.cancel()
        noticeTask = Task {
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled else { return }
            notice = nil
        }
    }

    // MARK: Player observation

    private func observePlayer() {
        playerObservations = [
            player.observe(\.timeControlStatus) { [weak self] _, _ in
                Task { @MainActor in self?.syncPlayState() }
            },
            player.observe(\.currentItem) { [weak self] _, _ in
                Task { @MainActor in self?.syncCurrentItem() }
            },
        ]
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(value: 1, timescale: 4),
            queue: .main
        ) { [weak self] time in
            MainActor.assumeIsolated { self?.tick(time) }
        }
    }

    private func observePlaybackFailures() {
        let token = NotificationCenter.default.addObserver(
            forName: AVPlayerItem.failedToPlayToEndTimeNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let item = note.object as? AVPlayerItem else { return }
            let id = ObjectIdentifier(item)
            MainActor.assumeIsolated { self?.failedMidway(id) }
        }
        notificationTokens.append(token)
    }

    private func failedMidway(_ id: ObjectIdentifier) {
        guard let entry = entries[id], entry.item == player.currentItem else { return }
        skip(entry)
    }

    private func tick(_ time: CMTime) {
        guard !isSeeking, player.currentItem != nil, time.isNumeric else { return }
        progress.elapsed = time.seconds
        if abs(progress.elapsed - lastSavedPosition) >= 10 {
            savePosition()
        }
    }

    private func syncPlayState() {
        let playing = player.timeControlStatus != .paused
        guard playing != isPlaying else { return }
        isPlaying = playing
        if !isSeeking, player.currentItem != nil {
            let currentSeconds = player.currentTime().seconds
            progress.elapsed = max(0, currentSeconds.isFinite ? currentSeconds : progress.elapsed)
        }
        publishNowPlaying()
    }

    private func seekEnded(_ generation: Int, finished: Bool) {
        guard generation == seekGeneration else { return }
        isSeeking = false
        guard finished else { return }
        let time = player.currentTime()
        if time.isNumeric {
            progress.elapsed = time.seconds
        }
        publishNowPlaying()
        savePosition()
    }

    // MARK: System Now Playing & Media Keys

    private func registerRemoteCommands() {
        nowPlaying.register(
            NowPlaying.Commands(
                resume: { [weak self] in self?.resume() },
                pause: { [weak self] in self?.pause() },
                togglePlayPause: { [weak self] in self?.togglePlayPause() },
                next: { [weak self] in self?.next() },
                previous: { [weak self] in self?.previous() },
                seek: { [weak self] position in self?.seek(to: position) },
                setRepeatMode: { [weak self] mode in self?.setRepeatMode(mode) }
            )
        )
        updateCommands()
    }

    private func updateCommands() {
        nowPlaying.updateCommands(hasTrack: current != nil, hasNext: hasNext, repeatMode: repeatMode)
    }

    private func publishNowPlaying() {
        nowPlaying.publish(
            track: current,
            isPlaying: isPlaying,
            elapsed: progress.elapsed,
            duration: progress.duration,
            index: index,
            queueCount: queue.count,
            rate: player.defaultRate
        )
    }
}
