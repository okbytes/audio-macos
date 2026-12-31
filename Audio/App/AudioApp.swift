import AppKit
import Observation
import SwiftUI

/// Coordinates the library, player, window navigation, dialogs, and commands across the app.
@Observable
final class AppModel {
    enum TrashTarget: Identifiable {
        case track(Track)
        case playlist(Playlist, name: String)

        var id: String {
            switch self {
            case .track(let track): "track/\(track.id)"
            case .playlist(let playlist, _): "playlist/\(playlist.id.storedValue)"
            }
        }
    }

    struct AlertMessage: Identifiable {
        let id = UUID()
        let title: String
        let message: String
    }

    let library: Library
    let player: Player

    var selectedDestination: Playlist.ID = .all {
        didSet {
            if oldValue != selectedDestination {
                showCompactTitle = false
                selectedTrackID = nil
            }
        }
    }
    var selectedTrackID: Track.ID?
    var searchText = "" {
        didSet {
            if oldValue != searchText {
                reconcileSearchSelection()
            }
        }
    }
    var showCompactTitle = false
    var isSearchFocused = false
    var scrollToCurrentToken = 0
    var focusSearchToken = 0

    var pendingTrash: TrashTarget?
    var pendingDropFolder: URL?
    var errorAlert: AlertMessage?

    @ObservationIgnored private var awaited: (track: Track.ID, playlist: Playlist.ID, commandCount: Int)?
    @ObservationIgnored private var hasActivatedOnce = false

    init(isTestHost: Bool = false) {
        let defaults: UserDefaults
        if isTestHost {
            let suite = "com.okbytes.Audio.TestHost.\(UUID().uuidString)"
            defaults = UserDefaults(suiteName: suite) ?? .standard
            defaults.removePersistentDomain(forName: suite)
        } else {
            defaults = .standard
        }

        let library = Library(defaults: defaults, enableMonitoring: !isTestHost)
        let player = Player(defaults: defaults, registerSystemObservers: !isTestHost)
        player.locate = { [weak library] track in
            await library?.locate(track)
        }
        player.download = { [weak library] track in
            await library?.download(track) ?? .failed
        }
        library.listingChanged = { [weak player] playlists, tracks in
            player?.libraryChanged(to: playlists, allTracks: tracks)
        }
        self.library = library
        self.player = player
    }

    var currentPlaylist: Playlist? {
        library.playlist(selectedDestination)
    }

    var filteredTracks: [Track] {
        guard let tracks = currentPlaylist?.tracks else { return [] }
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return tracks }
        return tracks.filter { $0.matches(query: query) }
    }

    /// Only resolves tracks currently visible in the filtered list so Return, Show in Finder, and
    /// Move to Trash never operate on rows hidden by Filter.
    var selectedTrack: Track? {
        guard let selectedTrackID else { return nil }
        return filteredTracks.first { $0.id == selectedTrackID }
    }

    var hasActiveAlert: Bool {
        pendingTrash != nil || pendingDropFolder != nil || errorAlert != nil
    }

    var isTextInputActive: Bool {
        if isSearchFocused { return true }
        return NSApp?.keyWindow?.firstResponder is NSTextView
    }

    var isCommandBlockedByInputOrAlert: Bool {
        isTextInputActive || hasActiveAlert
    }

    var canTogglePlayPause: Bool {
        player.hasTrack || selectedTrack != nil || !filteredTracks.isEmpty
    }

    var isEffectivelyMuted: Bool {
        player.isMuted || player.volume <= 0.001
    }

    // MARK: Lifecycle

    func handleBecomeActive() {
        if hasActivatedOnce {
            Task { await library.refresh() }
        } else {
            hasActivatedOnce = true
        }
    }

    func handleSleep() {
        if player.isPlaying {
            player.pause()
        } else {
            player.savePosition()
        }
    }

    func handleWake() {
        Task { await library.refresh() }
    }

    func handleWillTerminate() {
        player.savePosition()
    }

    // MARK: Folder management

    func chooseFolderPanel() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose"
        panel.message = "Choose a folder of audio files. Audio plays files in place without copying them."
        if let currentURL = library.folderURL {
            panel.directoryURL = currentURL.deletingLastPathComponent()
        }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        switchToFolder(url)
    }

    func handleIncomingFolder(_ url: URL, requireConfirmationIfPlaying: Bool) {
        if library.isChosen(url) {
            Task { await library.refresh() }
            return
        }
        if requireConfirmationIfPlaying && player.isPlaying {
            pendingDropFolder = url
            return
        }
        switchToFolder(url)
    }

    func confirmPendingDropFolder() {
        guard let url = pendingDropFolder else { return }
        pendingDropFolder = nil
        switchToFolder(url)
    }

    func switchToFolder(_ url: URL) {
        let sameFolder = library.isChosen(url)
        let hadFolder = library.folderURL != nil
        if library.choose(url) {
            if !sameFolder {
                player.stop()
                selectedDestination = .all
                selectedTrackID = nil
                searchText = ""
            }
        } else if hadFolder {
            player.announce("“\(url.lastPathComponent)” couldn’t be opened.")
        }
    }

    func reconcileSelection() {
        // Wait until a scan finishes before adjusting navigation, so transient loading states
        // during a root rename or Try Again do not discard the selected playlist.
        guard library.status == .ready else { return }
        switch selectedDestination {
        case .all:
            break
        case .loose:
            if !library.showsLooseDestination {
                selectedDestination = .all
            }
        case .folder:
            if library.playlist(selectedDestination) == nil {
                selectedDestination = .all
            }
        }
        reconcileSearchSelection()
    }

    private func reconcileSearchSelection() {
        if let selectedTrackID, !filteredTracks.contains(where: { $0.id == selectedTrackID }) {
            self.selectedTrackID = nil
        }
    }

    // MARK: Playback actions

    func play(_ track: Track, in playlistID: Playlist.ID) {
        guard !track.isDownloaded else {
            awaited = nil
            if let playlist = library.playlist(playlistID) {
                player.play(track, in: playlist)
            }
            return
        }
        awaited = (track.id, playlistID, player.commandCount)
        Task {
            let result = await library.download(track)
            guard let awaited, awaited.track == track.id, awaited.commandCount == player.commandCount else { return }
            self.awaited = nil
            switch result {
            case .downloaded(let downloaded):
                if let playlist = library.playlist(awaited.playlist) {
                    player.play(downloaded, in: playlist)
                }
            case .failed:
                player.announce("“\(track.title)” couldn’t be downloaded.")
            case .superseded:
                break
            }
        }
    }

    func playPlaylist(_ playlistID: Playlist.ID) {
        guard let playlist = library.playlist(playlistID), let first = playlist.tracks.first else { return }
        play(first, in: playlistID)
    }

    func playSelectedTrack() {
        guard let track = selectedTrack else { return }
        play(track, in: selectedDestination)
    }

    func togglePlayPauseOrStart() {
        if player.hasTrack {
            player.togglePlayPause()
        } else if let track = selectedTrack {
            play(track, in: selectedDestination)
        } else if let first = filteredTracks.first {
            play(first, in: selectedDestination)
        }
    }

    func showCurrentTrack() {
        guard let current = player.current else { return }
        if let playlistID = player.playlistID, library.playlist(playlistID) != nil {
            if playlistID == .loose && !library.showsLooseDestination {
                selectedDestination = .all
            } else {
                selectedDestination = playlistID
            }
        } else {
            selectedDestination = .all
        }
        if !searchText.isEmpty && !current.matches(query: searchText) {
            searchText = ""
        }
        selectedTrackID = current.id
        scrollToCurrentToken += 1
    }

    // MARK: Cloud downloads, Finder, Trash

    func downloadTrack(_ track: Track) {
        Task {
            if case .failed = await library.download(track) {
                player.announce("“\(track.title)” couldn’t be downloaded.")
            }
        }
    }

    func downloadPlaylist(_ playlist: Playlist) {
        Task {
            switch await library.download(playlist) {
            case 0: break
            case 1: player.announce("1 file couldn’t be downloaded.")
            case let failures: player.announce("\(failures) files couldn’t be downloaded.")
            }
        }
    }

    func revealInFinder(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    func revealSelectedInFinder() {
        if let track = selectedTrack {
            revealInFinder(track.url)
        } else if let url = library.url(for: selectedDestination) {
            revealInFinder(url)
        } else if let root = library.folderURL {
            revealInFinder(root)
        }
    }

    /// ⌘Delete only operates on a visibly selected track; folder Trash is reserved for the explicit
    /// sidebar context menu so deselecting a row never targets an entire folder unexpectedly.
    func requestTrashSelectedTrack() {
        guard let track = selectedTrack else { return }
        requestTrash(track)
    }

    func requestTrash(_ track: Track) {
        pendingTrash = .track(track)
    }

    func requestTrash(_ playlist: Playlist) {
        guard case .folder = playlist.id else { return }
        pendingTrash = .playlist(playlist, name: library.name(of: playlist.id))
    }

    func confirmPendingTrash() {
        guard let target = pendingTrash else { return }
        pendingTrash = nil
        switch target {
        case .track(let track):
            if awaited?.track == track.id { awaited = nil }
            Task {
                do {
                    try await library.trash(track)
                } catch {
                    errorAlert = AlertMessage(
                        title: "Couldn’t Move File to Trash",
                        message:
                            "“\(track.url.lastPathComponent)” couldn’t be moved to Trash. \(error.localizedDescription)"
                    )
                }
            }
        case .playlist(let playlist, let name):
            if awaited?.playlist == playlist.id { awaited = nil }
            Task {
                do {
                    try await library.trash(playlist)
                } catch {
                    errorAlert = AlertMessage(
                        title: "Couldn’t Move Folder to Trash",
                        message: "“\(name)” couldn’t be moved to Trash. \(error.localizedDescription)"
                    )
                }
            }
        }
    }
}

@main
struct AudioApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @Environment(\.openWindow) private var openWindow

    var body: some Scene {
        let app = appDelegate.app
        Window("Audio", id: "main") {
            LibraryView()
                .environment(app)
                .environment(app.library)
                .environment(app.player)
                .frame(minWidth: 700, minHeight: 440)
                .onAppear {
                    appDelegate.onReopenWindow = { [openWindow] in
                        openWindow(id: "main")
                    }
                }
        }
        .defaultSize(width: 1120, height: 720)
        .windowToolbarStyle(.unified(showsTitle: app.showCompactTitle))
        .commands {
            AudioCommands(app: app, openMainWindow: { openWindow(id: "main") })
        }
    }
}
