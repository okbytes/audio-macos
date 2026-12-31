import SwiftUI

/// One destination's scrolling header and tracks. Folder playlists with cover art also get a soft
/// color wash behind the header, which gives the glass toolbar and sidebar something to refract.
struct TrackListView: View {
    @Environment(AppModel.self) private var app
    @Environment(Library.self) private var library
    @Environment(Player.self) private var player
    @Environment(\.displayScale) private var displayScale

    let playlist: Playlist
    let detailWidth: CGFloat

    @State private var covers: [CGImage] = []
    @State private var scroll = HeaderScroll()

    /// All Tracks and Loose Files keep a text-only header even when some of their files have covers.
    private var showsCoverArtwork: Bool {
        if case .folder = playlist.id {
            return playlist.hasArtwork
        }
        return false
    }

    private var coverSignature: String {
        guard showsCoverArtwork else { return "" }
        return playlist.tracks.lazy
            .filter { $0.isDownloaded && $0.hasArtwork }
            .prefix(12)
            .map(\.artworkCacheKey)
            .joined(separator: "|")
    }

    var body: some View {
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
        let isCompact = detailWidth < 600
        let rowInsets = EdgeInsets(top: 0, leading: isCompact ? 6 : 14, bottom: 0, trailing: isCompact ? 6 : 14)

        ScrollViewReader { proxy in
            List(selection: $app.selectedTrackID) {
                PlaylistHeader(
                    title: library.name(of: playlist.id),
                    folderName: library.folderName,
                    playlist: playlist,
                    showsCoverArtwork: showsCoverArtwork,
                    covers: covers,
                    isCompact: isCompact,
                    downloadProgress: library.playlistDownloads[playlist.id],
                    onPlay: { app.playPlaylist(playlist.id) },
                    onDownloadAll: { app.downloadPlaylist(playlist) }
                )
                .onGeometryChange(for: CGFloat.self) {
                    $0.size.height
                } action: { height in
                    scroll.headerHeight = height
                }
                .listRowInsets(rowInsets)
                .listRowSeparator(.hidden)

                if displayedTracks.isEmpty && !app.searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    ContentUnavailableView.search(text: app.searchText)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 48)
                        .listRowSeparator(.hidden)
                } else {
                    ForEach(displayedTracks.enumerated(), id: \.element.id) { offset, track in
                        let isCurrent = player.current?.id == track.id
                        let isSelected = app.selectedTrackID == track.id
                        TrackRow(
                            track: track,
                            trackNumber: showsTrackNumbers ? numberLookup[track.id] : nil,
                            detail: track.detail(in: playlist.id),
                            showsArtwork: showsArtwork,
                            usesWideDuration: usesWideDuration,
                            isCurrent: isCurrent,
                            isPlaying: isCurrent && player.isPlaying,
                            isSelected: isSelected,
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
                        .listRowInsets(rowInsets)
                        .listRowSeparator(.hidden)
                        // The built-in alternating style paints opaque rows, which would cover the wash.
                        .listRowBackground(offset.isMultiple(of: 2) && !isSelected ? RowStripe() : nil)
                    }
                }
            }
            .listStyle(.inset)
            .scrollContentBackground(.hidden)
            .contentMargins(.bottom, 12, for: .scrollContent)
            .scrollEdgeEffectStyle(.soft, for: .all)
            .background(alignment: .top) {
                HeaderWash(covers: covers, scroll: scroll)
                    .ignoresSafeArea()
            }
            .background(Color(nsColor: .textBackgroundColor), ignoresSafeAreaEdges: .all)
            .onScrollGeometryChange(for: CGFloat.self) { geometry in
                geometry.contentOffset.y + geometry.contentInsets.top
            } action: { _, offset in
                scroll.offset = offset
                let isPastTitle = offset > scroll.headerHeight * 0.6
                if app.showCompactTitle != isPastTitle {
                    app.showCompactTitle = isPastTitle
                }
            }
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
        .task(id: coverSignature) {
            guard showsCoverArtwork else {
                covers = []
                return
            }
            let maxPixels = Int((PlaylistHeader.coverSide * displayScale).rounded(.up))
            let loaded = await Artwork.playlistCovers(for: playlist.tracks, maxPixels: maxPixels)
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.25)) {
                covers = loaded
            }
        }
    }
}

private struct RowStripe: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 8, style: .continuous)
            .fill(.primary.opacity(0.045))
            .padding(.horizontal, 10)
    }
}

/// Scroll position kept out of `TrackListView`'s state so scrolling only redraws the wash.
@Observable
private final class HeaderScroll {
    var offset: CGFloat = 0
    @ObservationIgnored var headerHeight: CGFloat = 200
}

/// The header's cover colors, blended and faded into the window. Scrolls away with the header.
private struct HeaderWash: View {
    @Environment(\.colorScheme) private var colorScheme

    let covers: [CGImage]
    let scroll: HeaderScroll

    private static let height: CGFloat = 420

    var body: some View {
        let colors = Artwork.washColors(from: covers)
        if colors.count == 8 {
            MeshGradient(
                width: 4,
                height: 2,
                points: [
                    [0, 0], [0.33, 0], [0.67, 0], [1, 0],
                    [0, 1], [0.33, 1], [0.67, 1], [1, 1],
                ],
                colors: colors
            )
            .saturation(1.2)
            .opacity(colorScheme == .dark ? 0.42 : 0.34)
            .mask {
                LinearGradient(colors: [.black, .black.opacity(0.55), .clear], startPoint: .top, endPoint: .bottom)
            }
            .frame(height: Self.height)
            .modifier(FollowsScroll(scroll: scroll, limit: Self.height))
            .transition(.opacity)
            .accessibilityHidden(true)
        }
    }

    /// Reads the offset in its own body so the gradient isn't rebuilt on every scroll tick.
    private struct FollowsScroll: ViewModifier {
        let scroll: HeaderScroll
        let limit: CGFloat

        func body(content: Content) -> some View {
            content.offset(y: -min(limit, max(0, scroll.offset)))
        }
    }
}
