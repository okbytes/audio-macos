import SwiftUI

/// Scrolls at the top of each destination. Folder playlists with embedded covers display a
/// 128 pt (96 pt compact) single cover or 2x2 mosaic; artwork-free folders, All Tracks, and
/// Loose Files use a crisp text-only header with zero placeholder tile.
struct PlaylistHeader: View {
    let title: String
    let folderName: String?
    let playlist: Playlist
    let detailWidth: CGFloat
    let downloadProgress: (completed: Int, total: Int)?
    let onPlay: () -> Void
    let onDownloadAll: () -> Void
    let onTitleVisibilityChanged: (Bool) -> Void

    private var showsCoverArtwork: Bool {
        if case .folder = playlist.id {
            return playlist.hasArtwork
        }
        return false
    }

    private var isCompact: Bool {
        detailWidth < 600
    }

    private var horizontalMargin: CGFloat {
        isCompact ? 16 : 28
    }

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
        VStack(alignment: .leading, spacing: 0) {
            if showsCoverArtwork {
                artworkHeader
            } else {
                compactTextHeader
            }
        }
        .padding(.horizontal, horizontalMargin)
    }

    private var artworkHeader: some View {
        let coverSide: CGFloat = isCompact ? 96 : 128
        let gap: CGFloat = isCompact ? 14 : 20

        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: gap) {
                PlaylistArtwork(tracks: playlist.tracks, side: coverSide, cornerRadius: 13)

                VStack(alignment: .leading, spacing: 0) {
                    titleText
                    summaryLabel
                        .padding(.top, 6)
                    if !playlist.tracks.isEmpty {
                        actionButtons
                            .padding(.top, 16)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.top, 12)
            .padding(.bottom, 22)

            Divider()
        }
    }

    private var compactTextHeader: some View {
        VStack(alignment: .leading, spacing: 0) {
            titleText
                .padding(.top, 12)

            summaryLabel
                .padding(.top, 5)

            if !playlist.tracks.isEmpty {
                actionButtons
                    .padding(.top, 16)
            }

            Divider()
                .padding(.top, 20)
        }
    }

    private var titleText: some View {
        Text(title)
            .font(.system(size: 28, weight: .bold))
            .lineLimit(2)
            .onScrollVisibilityChange(threshold: 0.1) { visible in
                onTitleVisibilityChanged(visible)
            }
    }

    private var summaryLabel: some View {
        Text(summaryText)
            .font(.system(size: 13))
            .foregroundStyle(.secondary)
            .lineLimit(1)
    }

    private var actionButtons: some View {
        HStack(spacing: 8) {
            Button(action: onPlay) {
                Label("Play", systemImage: "play.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .frame(minWidth: 64, minHeight: 22, maxHeight: 22)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)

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
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.primary)
                        .frame(height: 22)
                }
                .buttonStyle(.bordered)
                .tint(.primary)
                .controlSize(.large)
            }
        }
    }
}
