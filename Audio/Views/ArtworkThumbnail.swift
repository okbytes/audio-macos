import CoreGraphics
import SwiftUI

/// Displays downsampled embedded artwork for a track with a quiet note fallback when artwork is
/// absent. Uses a short scroll debounce before decoding uncached thumbnails so fast scrolling
/// cancels unnecessary work.
struct ArtworkThumbnail: View {
    let track: Track
    var side: CGFloat = 34
    var cornerRadius: CGFloat = 6
    var debounceMilliseconds: Int = 45

    @Environment(\.displayScale) private var displayScale
    @State private var loaded: (key: String, image: CGImage)?

    private var maxPixels: Int {
        max(1, Int((side * displayScale).rounded(.up)))
    }

    private var taskKey: String {
        Artwork.cacheKey(for: track, maxPixels: maxPixels)
    }

    private var image: CGImage? {
        guard track.isDownloaded, track.hasArtwork else { return nil }
        if let loaded, loaded.key == taskKey {
            return loaded.image
        }
        return Artwork.cachedThumbnail(for: track, maxPixels: maxPixels)
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        ZStack {
            shape.fill(.quaternary)
            if let image {
                Image(decorative: image, scale: displayScale, orientation: .up)
                    .resizable()
                    .scaledToFill()
            } else if !track.hasArtwork || !track.isDownloaded {
                Image(systemName: "music.note")
                    .font(.system(size: max(12, side * 0.4), weight: .medium))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: side, height: side)
        .clipShape(shape)
        .overlay {
            if image != nil {
                shape.strokeBorder(.primary.opacity(0.08), lineWidth: 0.5)
            }
        }
        .accessibilityHidden(true)
        .task(id: taskKey) {
            guard track.isDownloaded, track.hasArtwork else { return }
            let key = taskKey
            if let cached = Artwork.cachedThumbnail(for: track, maxPixels: maxPixels) {
                loaded = (key, cached)
                return
            }
            if debounceMilliseconds > 0 {
                try? await Task.sleep(for: .milliseconds(debounceMilliseconds))
                guard !Task.isCancelled else { return }
            }
            guard let decoded = await Artwork.thumbnail(for: track, maxPixels: maxPixels), !Task.isCancelled else {
                return
            }
            loaded = (key, decoded)
        }
    }
}

/// Animated waveform marking the currently loaded track or playlist. Pauses automatically when
/// playback is paused, the window is inactive, or Reduce Motion is enabled.
struct NowPlayingIndicator: View {
    let isPlaying: Bool
    var tint: Color? = nil

    @Environment(\.appearsActive) private var appearsActive
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let animate = isPlaying && appearsActive && !reduceMotion
        Image(systemName: "waveform")
            .font(.system(size: 12, weight: .semibold))
            .symbolEffect(.variableColor.iterative, options: .repeating, isActive: animate)
            .foregroundStyle(tint ?? Color.accentColor)
            .accessibilityLabel(isPlaying ? "Playing" : "Paused")
    }
}
