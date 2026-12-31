import Foundation
import Observation

/// The chosen folder and the playable files under it. Files play directly in place; Audio keeps
/// only a bookmark and never copies files into a separate library.
@Observable
final class Library {
    enum Status: Equatable {
        case noFolder
        case loading
        case ready
        /// The bookmark no longer opens, or the folder was moved to Trash / deleted.
        case unavailable
        /// macOS denied permission to read the folder.
        case permissionDenied
    }

    private(set) var status: Status = .noFolder
    private(set) var folderName: String?
    private(set) var folderPath: String?
    private(set) var folderURL: URL?
    private(set) var tracks: [Track] = [] {
        didSet { playlists = Playlist.playlists(from: tracks, folderIDs: folderIDs) }
    }
    /// Folder playlists sorted by name, followed by loose files if any exist.
    private(set) var playlists: [Playlist] = []
    /// Folders whose cloud files are currently being downloaded, along with completed / total counts.
    private(set) var playlistDownloads: [Playlist.ID: (completed: Int, total: Int)] = [:]

    /// Cloud files being fetched, so overlapping requests share one download.
    private var downloads: [Track.ID: Task<DownloadResult, Never>] = [:]
    /// Pending Trash operations, and per-path revisions that invalidate earlier downloads.
    private var trashing: Set<Track.ID> = []
    private var trashingPlaylists: Set<Playlist.ID> = []

    @ObservationIgnored private let source: FolderSource
    @ObservationIgnored private var folderIDs: [String: UInt64] = [:]
    @ObservationIgnored private var fileRevisions: [Track.ID: Int] = [:]
    @ObservationIgnored private var listingRevision = 0
    @ObservationIgnored private var scan: Task<Void, Never>?
    /// Set when a refresh or download lands while a scan is in flight, ensuring one follow-up scan runs.
    @ObservationIgnored private var needsRescan = false
    /// Bumped whenever the chosen folder changes so stale async results are ignored.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var monitor: FolderMonitor?
    @ObservationIgnored private let enableMonitoring: Bool

    /// Notified whenever the finished listing changes, so the player can reconcile renames, moves
    /// and removals.
    @ObservationIgnored var listingChanged: (([Playlist], [Track]) -> Void)?

    init(defaults: UserDefaults = .standard, keyPrefix: String = "", enableMonitoring: Bool = true) {
        self.source = FolderSource(defaults: defaults, keyPrefix: keyPrefix)
        self.enableMonitoring = enableMonitoring
        self.folderPath = source.savedPath
        if source.hasSavedBookmark {
            // Defer bookmark resolution and directory I/O off the main thread until refresh() runs,
            // so a slow cloud volume never stalls app launch.
            self.folderName = source.savedPath.map { URL(fileURLWithPath: $0).lastPathComponent }
            self.status = .loading
        }
    }

    var allTracksPlaylist: Playlist {
        Playlist(id: .all, tracks: tracks, fileID: nil)
    }

    var loosePlaylist: Playlist? {
        playlists.first { $0.id == .loose }
    }

    var folderPlaylists: [Playlist] {
        playlists.filter {
            if case .folder = $0.id { return true }
            return false
        }
    }

    /// Loose Files only appears as a separate sidebar destination when subfolder playlists also exist;
    /// otherwise it would duplicate All Tracks.
    var showsLooseDestination: Bool {
        loosePlaylist != nil && !folderPlaylists.isEmpty
    }

    /// Validates and switches to `url`, keeping the previous folder intact if `url` can't be opened.
    @discardableResult
    func choose(_ url: URL) -> Bool {
        switch source.validateDirectory(url) {
        case .ready(let validURL, _):
            close()
            _ = source.save(validURL)
            show(validURL)
            Task { await refresh() }
            return true
        case .permissionDenied:
            if folderURL == nil {
                status = .permissionDenied
            }
            return false
        case .unavailable, .none:
            if folderURL == nil {
                status = .unavailable
            }
            return false
        }
    }

    /// Attempts to reopen the persisted folder after an unavailable or permission-denied state.
    func retryOpen() {
        Task {
            await resolveSavedFolderIfNeeded(force: true)
            await refresh()
        }
    }

    func playlist(_ id: Playlist.ID) -> Playlist? {
        switch id {
        case .all:
            return status == .ready ? allTracksPlaylist : nil
        case .loose, .folder:
            return playlists.first { $0.id == id }
        }
    }

    func name(of id: Playlist.ID) -> String {
        switch id {
        case .all: "All Tracks"
        case .loose: "Loose Files"
        case .folder(let name): name
        }
    }

    func url(for playlistID: Playlist.ID) -> URL? {
        guard let folderURL else { return nil }
        switch playlistID {
        case .all, .loose:
            return folderURL
        case .folder(let name):
            return folderURL.appending(component: name, directoryHint: .isDirectory)
        }
    }

    func isChosen(_ url: URL) -> Bool {
        source.isSameFolder(url)
    }

    /// Lists the folder again. Changes arriving mid-scan schedule exactly one follow-up scan, and
    /// unchanged files reuse their previously read tags.
    func refresh() async {
        if let scan {
            needsRescan = true
            await scan.value
            return
        }
        await resolveSavedFolderIfNeeded(force: false)
        guard let folder = folderURL else { return }
        let generation = generation
        let revision = listingRevision
        let existingByID = Dictionary(tracks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let scan = Task {
            do {
                var found = try await FolderScanner.scan(folder, reusing: existingByID)
                if found.tracks.isEmpty && status == .loading {
                    try? await Task.sleep(for: .milliseconds(400))
                    found = try await FolderScanner.scan(folder, reusing: existingByID)
                }
                guard generation == self.generation, revision == listingRevision else { return }
                list(found.tracks, folderIDs: found.folderIDs)
            } catch {
                guard generation == self.generation, revision == listingRevision else { return }
                folderIDs = [:]
                tracks = []
                status = FolderSource.isPermissionError(error) ? .permissionDenied : .unavailable
            }
        }
        self.scan = scan
        await scan.value
        if self.scan == scan {
            self.scan = nil
        }
        if needsRescan && generation == self.generation {
            needsRescan = false
            await refresh()
        }
    }

    func isTrashing(_ track: Track) -> Bool {
        trashing.contains(track.id) || trashingPlaylists.contains(Playlist.home(of: track))
    }

    func isTrashing(_ id: Playlist.ID) -> Bool {
        trashingPlaylists.contains(id)
    }

    /// Moves the original file to Trash. Never falls back to permanent removal.
    func trash(_ track: Track) async throws {
        guard let folder = folderURL, contains(track), !isTrashing(track), trashing.insert(track.id).inserted else {
            throw CocoaError(.fileWriteNoPermission)
        }
        let generation = generation
        fileRevisions[track.id, default: 0] += 1
        defer {
            if generation == self.generation { trashing.remove(track.id) }
        }
        try await FolderScanner.trash(track, in: folder)
        guard generation == self.generation else { return }
        listingRevision += 1
        scan = nil
        needsRescan = false
        list(tracks.filter { $0.id != track.id })
        await refresh()
    }

    /// Moves a top-level playlist folder and everything inside it to Trash.
    func trash(_ playlist: Playlist) async throws {
        guard case .folder(let name) = playlist.id, let folder = folderURL, contains(playlist),
            trashingPlaylists.insert(playlist.id).inserted
        else {
            throw CocoaError(.fileWriteNoPermission)
        }
        let generation = generation
        for track in tracks where Playlist.home(of: track) == playlist.id {
            fileRevisions[track.id, default: 0] += 1
        }
        defer {
            if generation == self.generation { trashingPlaylists.remove(playlist.id) }
        }
        try await FolderScanner.trash(playlist, in: folder)
        guard generation == self.generation else { return }
        listingRevision += 1
        scan = nil
        needsRescan = false
        var remainingFolderIDs = folderIDs
        remainingFolderIDs.removeValue(forKey: name)
        list(tracks.filter { Playlist.home(of: $0) != playlist.id }, folderIDs: remainingFolderIDs)
        await refresh()
    }

    func isDownloading(_ id: Track.ID) -> Bool {
        downloads[id] != nil
    }

    func isDownloadingPlaylist(_ id: Playlist.ID) -> Bool {
        playlistDownloads[id] != nil
    }

    /// Fetches a cloud file and reads its tags once downloaded.
    func download(_ track: Track) async -> DownloadResult {
        await download(track, in: generation)
    }

    private func download(_ track: Track, in generation: Int) async -> DownloadResult {
        guard generation == self.generation else { return .superseded }
        if status == .loading {
            await refresh()
            guard generation == self.generation else { return .superseded }
        }
        guard !isTrashing(track),
            let current = tracks.first(where: {
                $0.id == track.id && (track.fileID == nil || $0.fileID == track.fileID)
            })
        else { return .failed }
        let track = current
        let revision = fileRevisions[track.id, default: 0]
        if let running = downloads[track.id] {
            let result = await running.value
            guard generation == self.generation else { return .superseded }
            return checkedDownload(result, for: track, revision: revision)
        }
        let task = Task {
            defer {
                if generation == self.generation {
                    downloads[track.id] = nil
                }
            }
            do {
                try await FolderScanner.download(track.url)
            } catch {
                return generation == self.generation ? DownloadResult.failed : .superseded
            }
            let downloaded = await FolderScanner.track(for: .downloaded(track))
            guard generation == self.generation else { return .superseded }
            guard revision == fileRevisions[track.id, default: 0], !isTrashing(track),
                contains(track) || contains(downloaded)
            else { return .failed }
            if let originalID = track.fileID, downloaded.fileID != originalID { return .failed }
            if let index = tracks.firstIndex(where: { $0.id == track.id }) {
                var updated = tracks
                updated[index] = downloaded
                list(updated)
            }
            if scan != nil {
                needsRescan = true
            }
            return .downloaded(downloaded)
        }
        downloads[track.id] = task
        let result = await task.value
        guard generation == self.generation else { return .superseded }
        return checkedDownload(result, for: track, revision: revision)
    }

    private func checkedDownload(_ result: DownloadResult, for track: Track, revision: Int) -> DownloadResult {
        guard revision == fileRevisions[track.id, default: 0], !isTrashing(track) else { return .failed }
        if case .downloaded(let downloaded) = result, !contains(downloaded) { return .failed }
        return result
    }

    /// Fetches all undownloaded cloud files in `playlist`, three at a time, updating progress.
    /// Returns how many couldn't be fetched.
    func download(_ playlist: Playlist) async -> Int {
        let missing = playlist.tracks.filter { !$0.isDownloaded }
        guard !missing.isEmpty, !isTrashing(playlist.id), playlistDownloads[playlist.id] == nil else {
            return 0
        }
        let generation = generation
        let total = missing.count
        playlistDownloads[playlist.id] = (0, total)
        defer {
            if generation == self.generation {
                playlistDownloads[playlist.id] = nil
            }
        }
        let failures = await withTaskGroup(of: DownloadResult.self) { group in
            var remaining = missing.makeIterator()
            for _ in 0..<Self.concurrentDownloads {
                guard let track = remaining.next() else { break }
                group.addTask { await self.download(track, in: generation) }
            }
            var completed = 0
            var failures = 0
            for await result in group {
                completed += 1
                if generation == self.generation {
                    playlistDownloads[playlist.id] = (completed, total)
                }
                if case .failed = result {
                    failures += 1
                }
                if let track = remaining.next() {
                    group.addTask { await self.download(track, in: generation) }
                }
            }
            return failures
        }
        guard generation == self.generation, !isTrashing(playlist.id) else { return 0 }
        return failures
    }

    private static let concurrentDownloads = 3

    /// Finds a track's file again after it was renamed or moved within the folder.
    func locate(_ track: Track) async -> Track? {
        if await resolveSavedFolderIfNeeded(force: false) {
            Task { await refresh() }
        }
        guard let folder = folderURL, let fileID = track.fileID else { return nil }
        let generation = generation
        let revision = fileRevisions[track.id, default: 0]
        guard !isTrashing(track),
            let file = await FolderScanner.find(fileID, in: folder), generation == self.generation
        else {
            return nil
        }
        let found = await FolderScanner.track(for: file)
        guard generation == self.generation, revision == fileRevisions[track.id, default: 0],
            !isTrashing(track)
        else { return nil }
        if found.url != track.url {
            Task { await refresh() }
        }
        return found
    }

    private func contains(_ track: Track) -> Bool {
        tracks.contains { $0.id == track.id && $0.url == track.url && $0.fileID == track.fileID }
    }

    private func contains(_ playlist: Playlist) -> Bool {
        playlists.contains { $0.id == playlist.id && $0.fileID == playlist.fileID }
    }

    private func list(_ found: [Track], folderIDs: [String: UInt64]? = nil) {
        let nextFolderIDs = folderIDs ?? self.folderIDs
        let nextPlaylists = Playlist.playlists(from: found, folderIDs: nextFolderIDs)
        let changed = found != tracks || nextPlaylists != playlists || status != .ready
        guard changed else { return }
        self.folderIDs = nextFolderIDs
        tracks = found
        status = .ready
        listingChanged?(playlists, tracks)
    }

    /// Resolves the persisted bookmark off the main actor when opening for the first time or after
    /// the folder disappears, moves, or is trashed. Returns whether the open root changed.
    @discardableResult
    private func resolveSavedFolderIfNeeded(force: Bool) async -> Bool {
        let needsResolution: Bool =
            force
            || folderURL.map {
                !FileManager.default.fileExists(atPath: $0.path(percentEncoded: false)) || FolderSource.isInTrash($0)
            } ?? source.hasSavedBookmark
        guard needsResolution else { return false }
        let generationBefore = generation
        let resolved = await source.resolveAsync()
        guard generation == generationBefore else { return false }
        switch resolved {
        case .ready(let url, _):
            close()
            show(url)
            return true
        case .unavailable:
            close()
            status = .unavailable
            return true
        case .permissionDenied:
            close()
            status = .permissionDenied
            return true
        case .none:
            return false
        }
    }

    private func show(_ url: URL) {
        folderURL = url
        folderPath = FolderSource.canonicalPath(of: url)
        folderName = FileManager.default.displayName(atPath: url.path(percentEncoded: false))
        folderIDs = [:]
        tracks = []
        status = .loading
        startMonitor(watching: url)
    }

    private func startMonitor(watching url: URL) {
        stopMonitor()
        guard enableMonitoring else { return }
        let monitor = FolderMonitor { [weak self] in
            Task { await self?.refresh() }
        }
        monitor.start(watching: url)
        self.monitor = monitor
    }

    private func stopMonitor() {
        monitor?.stop()
        monitor = nil
    }

    private func close() {
        stopMonitor()
        folderURL = nil
        scan = nil
        needsRescan = false
        downloads = [:]
        trashing = []
        trashingPlaylists = []
        folderIDs = [:]
        tracks = []
        fileRevisions = [:]
        playlistDownloads = [:]
        generation += 1
    }
}
