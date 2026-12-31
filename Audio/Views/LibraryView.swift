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
                        .foregroundStyle(.primary)
                }
            } description: {
                Text("Drop a folder here or choose one in Finder. Audio plays your files where they are.")
                    .frame(maxWidth: 360)
            } actions: {
                Button("Choose Folder…") {
                    app.chooseFolderPanel()
                }
                .buttonStyle(.glassProminent)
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
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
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
                // The list header already shows the name, so the toolbar repeats it only once that scrolls
                // away. Use the system title: a custom item loses the toolbar's frosted scroll edge. Leave it
                // empty rather than removing it: with a hidden title, clicking Filter fades out the whole list.
                .navigationTitle(app.showCompactTitle ? library.name(of: app.selectedDestination) : "")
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
                    .buttonStyle(.glass)
                    .controlSize(.large)

                    Button("Choose Folder…") {
                        app.chooseFolderPanel()
                    }
                    .buttonStyle(.glassProminent)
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
                    .buttonStyle(.glass)
                    .controlSize(.large)

                    Button("Choose Folder…") {
                        app.chooseFolderPanel()
                    }
                    .buttonStyle(.glassProminent)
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
                    .buttonStyle(.glass)
                    .controlSize(.large)
                }
            }
        } else if let playlist = app.currentPlaylist {
            TrackListView(playlist: playlist, detailWidth: detailWidth)
                .id(playlist.id)
        }
    }

    // MARK: Bottom Liquid Glass Overlay

    /// One glass container so the notice and player bar share a sampling region and blend as they meet.
    private var bottomOverlay: some View {
        GlassEffectContainer(spacing: 8) {
            VStack(spacing: 8) {
                if let notice = player.notice {
                    NoticeView(message: notice)
                        .padding(.bottom, player.current == nil ? 16 : 0)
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
        }
        .animation(.snappy, value: player.notice)
        .animation(.snappy, value: player.current == nil)
        // Measure the safe-area bar container directly: detailContent extends underneath the
        // Liquid Glass sidebar, whereas safeAreaBar reports the true usable detail width.
        .onGeometryChange(for: CGFloat.self) {
            $0.size.width
        } action: { width in
            if width > 0 {
                detailWidth = width
            }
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
