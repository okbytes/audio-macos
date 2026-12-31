import SwiftUI

/// Native Liquid Glass NavigationSplitView sidebar showing Library destinations, folder playlists,
/// and a persistent bottom folder menu naming the active folder.
struct LibrarySidebar: View {
    @Environment(AppModel.self) private var app
    @Environment(Library.self) private var library
    @Environment(Player.self) private var player

    var body: some View {
        List(
            selection: Binding<Playlist.ID?>(
                get: { app.selectedDestination },
                set: { newValue in
                    if let newValue {
                        app.selectedDestination = newValue
                    }
                }
            )
        ) {
            Section("Library") {
                SidebarDestinationRow(
                    title: "All Tracks",
                    systemImage: "music.note.list",
                    isSelected: app.selectedDestination == .all,
                    isCurrentPlaylist: player.playlistID == .all,
                    isPlaying: player.playlistID == .all && player.isPlaying
                )
                .tag(Playlist.ID.all)

                if library.showsLooseDestination {
                    SidebarDestinationRow(
                        title: "Loose Files",
                        systemImage: "music.note",
                        isSelected: app.selectedDestination == .loose,
                        isCurrentPlaylist: player.playlistID == .loose,
                        isPlaying: player.playlistID == .loose && player.isPlaying
                    )
                    .tag(Playlist.ID.loose)
                }
            }

            if !library.folderPlaylists.isEmpty {
                Section("Playlists") {
                    ForEach(library.folderPlaylists) { playlist in
                        let name = library.name(of: playlist.id)
                        SidebarDestinationRow(
                            title: name,
                            systemImage: "folder",
                            isSelected: app.selectedDestination == playlist.id,
                            isCurrentPlaylist: player.playlistID == playlist.id,
                            isPlaying: player.playlistID == playlist.id && player.isPlaying
                        )
                        .tag(playlist.id)
                        .contextMenu {
                            Button("Play", systemImage: "play.fill") {
                                app.playPlaylist(playlist.id)
                            }
                            if !playlist.isDownloaded && !library.isDownloadingPlaylist(playlist.id) {
                                Button("Download All", systemImage: "icloud.and.arrow.down") {
                                    app.downloadPlaylist(playlist)
                                }
                            }
                            if let url = library.url(for: playlist.id) {
                                Button("Show in Finder", systemImage: "finder") {
                                    app.revealInFinder(url)
                                }
                            }
                            Divider()
                            Button("Move Folder to Trash…", systemImage: "trash", role: .destructive) {
                                app.requestTrash(playlist)
                            }
                        }
                        .disabled(library.isTrashing(playlist.id))
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .navigationSplitViewColumnWidth(min: 176, ideal: 212, max: 256)
        .safeAreaBar(edge: .bottom, spacing: 0) {
            folderFooter
        }
    }

    private var folderFooter: some View {
        VStack(spacing: 0) {
            Menu {
                folderMenuItems
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "folder")
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(.secondary)

                    Text(library.folderName ?? "Choose Folder")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .truncationMode(.middle)

                    Spacer(minLength: 4)

                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(.tertiary)
                }
                .padding(.horizontal, 14)
                .frame(maxWidth: .infinity, minHeight: 38, alignment: .leading)
                .contentShape(.rect)
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .frame(maxWidth: .infinity, minHeight: 38)
            .contentShape(.rect)
            .contextMenu {
                folderMenuItems
            }
            .help(library.folderPath ?? "Choose Folder")
            .accessibilityLabel("Active folder: \(library.folderName ?? "None")")
        }
    }

    @ViewBuilder private var folderMenuItems: some View {
        if let folderURL = library.folderURL {
            Button("Show in Finder") {
                app.revealInFinder(folderURL)
            }
            Button("Refresh Library") {
                Task { await library.refresh() }
            }
            Divider()
        }
        Button("Choose Folder…") {
            app.chooseFolderPanel()
        }
    }
}

/// Icons use the accent color except in the selected row, where they would vanish into the selection.
private struct SidebarDestinationRow: View {
    let title: String
    let systemImage: String
    let isSelected: Bool
    let isCurrentPlaylist: Bool
    let isPlaying: Bool

    private var iconStyle: Color {
        isSelected ? .primary : .accentColor
    }

    var body: some View {
        HStack(spacing: 8) {
            Label {
                Text(title)
                    .lineLimit(1)
            } icon: {
                // The sidebar's automatic icon tint washes out against the glass, so set it here.
                Image(systemName: systemImage)
                    .foregroundStyle(iconStyle)
            }

            Spacer(minLength: 4)

            if isCurrentPlaylist {
                NowPlayingIndicator(
                    isPlaying: isPlaying,
                    tint: iconStyle
                )
            }
        }
    }
}
