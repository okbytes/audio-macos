import SwiftUI

/// Scrolls at the top of each destination. Folder playlists with embedded covers show a large cover
/// or 2x2 mosaic; everything else gets a text-only header rather than a placeholder tile.
struct PlaylistHeader: View {
    static let coverSide: CGFloat = 176
    private static let compactCoverSide: CGFloat = 120

    let title: String
    let folderName: String?
    let playlist: Playlist
    let showsCoverArtwork: Bool
    let covers: [CGImage]
    let isCompact: Bool
    let downloadProgress: (completed: Int, total: Int)?
    let onPlay: () -> Void
    let onDownloadAll: () -> Void

    private var summaryText: String {
        var parts: [String] = []
        if let folderName, !folderName.isEmpty {
            parts.append(folderName)
        }
        parts.append(TimeFormat.trackCount(playlist.tracks.count))
        if let totalDuration = playlist.totalDuration {
            parts.append(TimeFormat.summaryDuration(totalDuration))
        }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        HStack(alignment: .bottom, spacing: isCompact ? 16 : 24) {
            if showsCoverArtwork {
                PlaylistArtwork(covers: covers, side: isCompact ? Self.compactCoverSide : Self.coverSide)
            }

            VStack(alignment: .leading, spacing: 0) {
                Text(title)
                    .font(.system(size: showsCoverArtwork && !isCompact ? 34 : 28, weight: .bold))
                    .lineLimit(2)

                Text(summaryText)
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .padding(.top, 4)

                if !playlist.tracks.isEmpty {
                    actionButtons
                        .padding(.top, 16)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.top, 8)
        .padding(.bottom, showsCoverArtwork ? 24 : 16)
    }

    private var actionButtons: some View {
        GlassEffectContainer(spacing: 8) {
            HStack(spacing: 8) {
                Button(action: onPlay) {
                    Label("Play", systemImage: "play.fill")
                        .fontWeight(.semibold)
                        .frame(minWidth: 72)
                }
                .buttonStyle(.glassProminent)

                if let downloadProgress {
                    HStack(spacing: 6) {
                        ProgressView()
                            .controlSize(.small)
                        Text("Downloading \(downloadProgress.completed) of \(downloadProgress.total)")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                    .padding(.leading, 4)
                } else if !playlist.isDownloaded {
                    Button(action: onDownloadAll) {
                        Label("Download All", systemImage: "icloud.and.arrow.down")
                    }
                    .buttonStyle(.glass)
                }
            }
            .buttonBorderShape(.capsule)
            .controlSize(.large)
        }
    }
}
