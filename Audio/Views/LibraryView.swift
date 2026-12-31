import SwiftUI
import UniformTypeIdentifiers

/// Main application view: first-run folder prompt when no folder is selected, or an Apple Music-style
/// NavigationSplitView with a persistent floating Liquid Glass player bar anchored at the bottom.
struct LibraryView: View {
    @Environment(AppModel.self) private var app
    @Environment(Library.self) private var library
    @Environment(Player.self) private var player

    @FocusState private var isSearchFocused: Bool
    @State private var isDropTargeted = false
    @State private var detailWidth: CGFloat = 860
    @State private var bottomBarHeight: CGFloat = 0
    @State private var showLoadingIndicator = false

    var body: some View {
        Group {
            if library.status == .noFolder {
                firstRunView
            } else {
                libraryShell
            }
        }
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.accentColor, lineWidth: 2.5)
                    .padding(6)
                    .allowsHitTesting(false)
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted, perform: handleDrop(providers:))
        .task {
            await library.refresh()
        }
        .task(id: library.status) {
            guard library.status == .loading else {
                showLoadingIndicator = false
                return
            }
            showLoadingIndicator = false
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled, library.status == .loading else { return }
            showLoadingIndicator = true
        }
        .onChange(of: library.playlists) { _, _ in
            app.reconcileSelection()
        }
        .onChange(of: library.status) { _, _ in
            app.reconcileSelection()
        }
        .onChange(of: isSearchFocused) { _, focused in
            app.isSearchFocused = focused
        }
        .onChange(of: app.focusSearchToken) { _, _ in
            isSearchFocused = true
        }
        .onDisappear {
            isSearchFocused = false
            app.isSearchFocused = false
        }
        .alert(
            trashConfirmationTitle,
            isPresented: Binding(
                get: { app.pendingTrash != nil },
                set: { if !$0 { app.pendingTrash = nil } }
            )
        ) {
            Button("Cancel", role: .cancel) {
                app.pendingTrash = nil
            }
            Button("Move to Trash", role: .destructive) {
                app.confirmPendingTrash()
            }
        } message: {
            Text(trashConfirmationMessage)
        }
        .alert(
            "Switch Folder?",
            isPresented: Binding(
                get: { app.pendingDropFolder != nil },
                set: { if !$0 { app.pendingDropFolder = nil } }
            )
        ) {
            Button("Cancel", role: .cancel) {
                app.pendingDropFolder = nil
            }
            Button("Switch Folder") {
                app.confirmPendingDropFolder()
            }
        } message: {
            if let folder = app.pendingDropFolder {
                Text("Opening “\(folder.lastPathComponent)” will stop current playback.")
            }
        }
        .alert(
            app.errorAlert?.title ?? "",
            isPresented: Binding(
                get: { app.errorAlert != nil },
                set: { if !$0 { app.errorAlert = nil } }
            )
        ) {
            Button("OK", role: .cancel) {
                app.errorAlert = nil
            }
        } message: {
            Text(app.errorAlert?.message ?? "")
        }
    }

    // MARK: First Run

    private var firstRunView: some View {
        ZStack(alignment: .bottom) {
            ContentUnavailableView {
                VStack(spacing: 12) {
                    Image(systemName: "folder")
                        .font(.system(size: 48, weight: .light))
                        .foregroundStyle(.secondary)
                    Text("Choose a Folder")
                        .font(.system(size: 22, weight: .semibold))
                }
            } description: {
                Text("Drop a folder here or choose one in Finder. Audio plays your files where they are.")
                    .frame(maxWidth: 360)
            } actions: {
                Button("Choose Folder…") {
                    app.chooseFolderPanel()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            if let notice = player.notice {
                NoticeView(message: notice)
                    .padding(.bottom, 20)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.snappy, value: player.notice)
        .navigationTitle("Audio")
    }

    // MARK: Split-View Library Shell

    private var libraryShell: some View {
        @Bindable var app = app

        return NavigationSplitView {
            LibrarySidebar()
        } detail: {
            detailContent
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .safeAreaBar(edge: .bottom, spacing: 0) {
                    bottomOverlay
                }
                .scrollEdgeEffectStyle(.soft, for: .bottom)
                .navigationTitle(library.name(of: app.selectedDestination))
                .toolbar {
                    ToolbarSpacer(.flexible)
                    DefaultToolbarItem(kind: .search, placement: .automatic)
                }
        }
        .searchable(text: $app.searchText, prompt: "Filter")
        .searchFocused($isSearchFocused)
    }

    @ViewBuilder private var detailContent: some View {
        switch library.status {
        case .noFolder:
            EmptyView()
        case .loading:
            if showLoadingIndicator {
                ProgressView()
                    .controlSize(.regular)
            } else {
                Color.clear
            }
        case .unavailable:
            ContentUnavailableView {
                Label("Folder Unavailable", systemImage: "questionmark.folder")
            } description: {
                Text("The folder may have been moved, renamed, or moved to Trash. Choose it again to keep listening.")
                    .frame(maxWidth: 380)
            } actions: {
                HStack(spacing: 10) {
                    Button("Try Again") {
                        library.retryOpen()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)

                    Button("Choose Folder…") {
                        app.chooseFolderPanel()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                }
            }
        case .permissionDenied:
            ContentUnavailableView {
                Label("Permission Needed", systemImage: "lock.document")
            } description: {
                Text(
                    "macOS denied access to this folder. Grant permission or choose the folder again to play its files."
                )
                .frame(maxWidth: 380)
            } actions: {
                HStack(spacing: 10) {
                    Button("Try Again") {
                        library.retryOpen()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)

                    Button("Choose Folder…") {
                        app.chooseFolderPanel()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                }
            }
        case .ready:
            readyDetail
        }
    }

    @ViewBuilder private var readyDetail: some View {
        if library.tracks.isEmpty {
            ContentUnavailableView {
                Label("No Audio Files", systemImage: "music.note")
            } description: {
                Text("Add MP3, M4A, WAV, AIFF, or FLAC files to this folder in Finder.")
            } actions: {
                if let url = library.folderURL {
                    Button("Show in Finder") {
                        app.revealInFinder(url)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                }
            }
        } else if let playlist = app.currentPlaylist {
            trackList(for: playlist)
        }
    }

    private func trackList(for playlist: Playlist) -> some View {
        @Bindable var app = app
        let displayedTracks = app.filteredTracks
        // Computed from the complete playlist so typing in Filter never shifts track titles.
        let showsArtwork = playlist.hasArtwork
        let showsTrackNumbers = !showsArtwork && !TrackRow.hasSequentialNumberPrefixes(playlist.tracks)
        let usesWideDuration = playlist.tracks.contains { ($0.duration ?? 0) >= 3600 }
        let numberLookup: [Track.ID: Int] =
            showsTrackNumbers
            ? Dictionary(
                playlist.tracks.enumerated().map { ($1.id, $0 + 1) },
                uniquingKeysWith: { first, _ in first }
            )
            : [:]
        let horizontalMargin: CGFloat = detailWidth < 600 ? 16 : 28

        return ScrollViewReader { proxy in
            List(selection: $app.selectedTrackID) {
                Section {
                    PlaylistHeader(
                        title: library.name(of: playlist.id),
                        folderName: library.folderName,
                        playlist: playlist,
                        detailWidth: detailWidth,
                        downloadProgress: library.playlistDownloads[playlist.id],
                        onPlay: { app.playPlaylist(playlist.id) },
                        onDownloadAll: { app.downloadPlaylist(playlist) },
                        onTitleVisibilityChanged: { visible in
                            app.showCompactTitle = !visible
                        }
                    )
                    .listRowInsets(EdgeInsets())
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
                }

                if displayedTracks.isEmpty && !app.searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    ContentUnavailableView.search(text: app.searchText)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 48)
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                } else {
                    Section {
                        ForEach(displayedTracks) { track in
                            let isCurrent = player.current?.id == track.id
                            TrackRow(
                                track: track,
                                trackNumber: showsTrackNumbers ? numberLookup[track.id] : nil,
                                detail: track.detail(in: playlist.id),
                                showsArtwork: showsArtwork,
                                usesWideDuration: usesWideDuration,
                                isCurrent: isCurrent,
                                isPlaying: isCurrent && player.isPlaying,
                                isDownloading: library.isDownloading(track.id),
                                onPlayOrToggle: {
                                    if isCurrent {
                                        player.togglePlayPause()
                                    } else {
                                        app.play(track, in: playlist.id)
                                    }
                                },
                                onDownload: {
                                    app.downloadTrack(track)
                                }
                            )
                            .id(track.id)
                            .tag(track.id)
                            .disabled(library.isTrashing(track))
                            .listRowInsets(
                                EdgeInsets(top: 0, leading: horizontalMargin, bottom: 0, trailing: horizontalMargin)
                            )
                        }
                    }
                }
            }
            .id(playlist.id)
            .listStyle(.plain)
            .contentMargins(.bottom, bottomBarHeight > 0 ? 12 : 0, for: .scrollContent)
            .contextMenu(forSelectionType: Track.ID.self) { selectedIDs in
                if let id = selectedIDs.first, let track = playlist.tracks.first(where: { $0.id == id }) {
                    Button("Play", systemImage: "play.fill") {
                        app.play(track, in: playlist.id)
                    }
                    if !track.isDownloaded && !library.isDownloading(track.id) {
                        Button("Download", systemImage: "icloud.and.arrow.down") {
                            app.downloadTrack(track)
                        }
                    }
                    Button("Show in Finder", systemImage: "finder") {
                        app.revealInFinder(track.url)
                    }
                    Divider()
                    Button("Move to Trash…", systemImage: "trash", role: .destructive) {
                        app.requestTrash(track)
                    }
                }
            } primaryAction: { selectedIDs in
                if let id = selectedIDs.first, let track = playlist.tracks.first(where: { $0.id == id }) {
                    app.play(track, in: playlist.id)
                }
            }
            .onChange(of: app.scrollToCurrentToken) { _, _ in
                if let currentID = player.current?.id {
                    withAnimation(.snappy) {
                        proxy.scrollTo(currentID, anchor: .center)
                    }
                }
            }
        }
    }

    // MARK: Bottom Liquid Glass Overlay

    private var bottomOverlay: some View {
        VStack(spacing: 8) {
            if let notice = player.notice {
                NoticeView(message: notice)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }

            if player.current != nil {
                PlayerBar(availableWidth: detailWidth) {
                    app.showCurrentTrack()
                }
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .frame(maxWidth: .infinity)
        .animation(.snappy, value: player.notice)
        .animation(.snappy, value: player.current == nil)
        // Measure the safe-area bar container directly: detailContent extends underneath macOS 27's
        // floating Liquid Glass sidebar, whereas safeAreaBar reports the true usable detail width.
        .onGeometryChange(for: CGSize.self) {
            $0.size
        } action: { size in
            if size.width > 0 {
                detailWidth = size.width
            }
            bottomBarHeight = size.height
        }
    }

    // MARK: Drag & Drop

    private func handleDrop(providers: [NSItemProvider]) -> Bool {
        let fileProviders = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }
        guard !fileProviders.isEmpty else { return false }
        guard fileProviders.count == 1, let provider = fileProviders.first else {
            player.announce("Drop a single folder to open it in Audio.")
            return false
        }
        _ = provider.loadObject(ofClass: URL.self) { resolvedURL, _ in
            guard let resolvedURL else { return }
            Task { @MainActor in
                var isDirectory: ObjCBool = false
                let resolved = resolvedURL.resolvingSymlinksInPath()
                let path = resolved.path(percentEncoded: false)
                if FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue {
                    app.handleIncomingFolder(resolved, requireConfirmationIfPlaying: true)
                } else {
                    player.announce("Drop a folder, not individual files.")
                }
            }
        }
        return true
    }

    // MARK: Confirmation copy

    private var trashConfirmationTitle: String {
        switch app.pendingTrash {
        case .track(let track):
            return "Move “\(track.url.lastPathComponent)” to Trash?"
        case .playlist(_, let name):
            return "Move “\(name)” to Trash?"
        case nil:
            return ""
        }
    }

    private var trashConfirmationMessage: String {
        switch app.pendingTrash {
        case .track:
            return
                "This moves the original file to Trash. If this folder syncs with other devices, the file will also be removed there."
        case .playlist:
            return
                "This moves the entire folder and everything inside it—including subfolders and non-audio files—to Trash. If this folder syncs with other devices, it will also be removed there."
        case nil:
            return ""
        }
    }
}
