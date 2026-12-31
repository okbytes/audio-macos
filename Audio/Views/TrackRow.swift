import SwiftUI

/// One dense, Apple Music-inspired track row. Artwork appears when any track in the full
/// destination has cover art; otherwise understated tabular track numbers occupy the leading slot
/// (suppressed cleanly when every title already begins with its matching sequential number).
struct TrackRow: View {
    let track: Track
    let trackNumber: Int?
    let detail: String?
    let showsArtwork: Bool
    let usesWideDuration: Bool
    let isCurrent: Bool
    let isPlaying: Bool
    let isDownloading: Bool
    let onPlayOrToggle: () -> Void
    let onDownload: () -> Void

    @Environment(\.backgroundProminence) private var backgroundProminence
    @State private var isHovered = false

    private var isEmphasized: Bool {
        backgroundProminence == .increased
    }

    private var leadingWidth: CGFloat {
        showsArtwork ? 34 : (trackNumber == nil ? 26 : 30)
    }

    private var verticalPadding: CGFloat {
        if showsArtwork { return 4 }
        return detail == nil ? 5 : 4
    }

    var body: some View {
        HStack(spacing: 10) {
            leadingSlot
                .frame(width: leadingWidth, height: showsArtwork ? 34 : 26)

            VStack(alignment: .leading, spacing: 2) {
                Text(track.title)
                    .font(.system(size: 13, weight: isCurrent ? .semibold : .regular))
                    .foregroundStyle(isEmphasized ? .primary : (isCurrent ? Color.accentColor : .primary))
                    .lineLimit(1)

                if let detail {
                    Text(detail)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .alignmentGuide(.listRowSeparatorLeading) { dimensions in
                dimensions[.leading]
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            statusSlot
                .frame(width: 22, alignment: .center)

            Text(durationText)
                .font(.system(size: 12).monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(minWidth: usesWideDuration ? 64 : 54, alignment: .trailing)
        }
        .padding(.vertical, verticalPadding)
        .contentShape(.rect)
        .onHover { hovering in
            isHovered = hovering
        }
    }

    @ViewBuilder private var leadingSlot: some View {
        if showsArtwork {
            ZStack {
                ArtworkThumbnail(track: track, side: 34, cornerRadius: 6)

                if isHovered {
                    Button(action: onPlayOrToggle) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(.black.opacity(0.52))
                            Image(systemName: isCurrent && isPlaying ? "pause.fill" : "play.fill")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(.white)
                        }
                        .frame(width: 34, height: 34)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(isCurrent && isPlaying ? "Pause \(track.title)" : "Play \(track.title)")
                }
            }
        } else {
            ZStack {
                if isHovered {
                    Button(action: onPlayOrToggle) {
                        Image(systemName: isCurrent && isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(isEmphasized ? Color.primary : Color.accentColor)
                            .frame(width: leadingWidth, height: 26)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(isCurrent && isPlaying ? "Pause \(track.title)" : "Play \(track.title)")
                } else if let trackNumber {
                    Text("\(trackNumber)")
                        .font(.system(size: 12).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(width: leadingWidth, alignment: .center)
                }
            }
        }
    }

    @ViewBuilder private var statusSlot: some View {
        if isDownloading {
            ProgressView()
                .controlSize(.small)
                .accessibilityLabel("Downloading")
        } else if isCurrent {
            NowPlayingIndicator(isPlaying: isPlaying, tint: isEmphasized ? .primary : Color.accentColor)
        } else if !track.isDownloaded {
            Button(action: onDownload) {
                Image(systemName: "icloud.and.arrow.down")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(isEmphasized ? Color.primary : Color.accentColor)
                    .frame(width: 22, height: 22)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .help("Download")
            .accessibilityLabel("Download \(track.title)")
        }
    }

    private var durationText: String {
        guard track.isDownloaded, let duration = track.duration else { return "—" }
        return TimeFormat.duration(duration)
    }

    /// Returns true when every title in an artwork-free playlist already begins with its matching
    /// sequential number (e.g. "01 Synth Sketch", "2 Sprint"), avoiding duplicated "1  01 ..." text.
    static func hasSequentialNumberPrefixes(_ tracks: [Track]) -> Bool {
        guard tracks.count >= 2 else { return false }
        for (offset, track) in tracks.enumerated() {
            let expected = offset + 1
            let digits = track.title.prefix(while: \.isNumber)
            guard !digits.isEmpty, Int(digits) == expected else { return false }
            let rest = track.title.dropFirst(digits.count)
            guard let next = rest.first, next == " " || next == "." || next == "-" || next == "_" else {
                return false
            }
        }
        return true
    }
}
