import CoreGraphics
import SwiftUI

/// Renders a playlist header's artwork: a seamless 2x2 mosaic when four distinct covers exist,
/// or a single representative cover when one to three exist. Reserves geometry immediately when
/// artwork is known to exist so the title never shifts during loading, and keys loaded covers to
/// the active candidate signature so switching playlists never flashes stale artwork.
struct PlaylistArtwork: View {
    let tracks: [Track]
    var side: CGFloat = 128
    var cornerRadius: CGFloat = 13

    @Environment(\.displayScale) private var displayScale
    @State private var loaded: (signature: String, images: [CGImage])?

    private var candidateSignature: String {
        tracks.lazy
            .filter { $0.isDownloaded && $0.hasArtwork }
            .prefix(12)
            .map(\.artworkCacheKey)
            .joined(separator: "|")
    }

    private var activeCovers: [CGImage] {
        guard let loaded, loaded.signature == candidateSignature else { return [] }
        return loaded.images
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let covers = activeCovers
        ZStack {
            shape.fill(.quaternary)
            if covers.count == 4 {
                VStack(spacing: 0) {
                    HStack(spacing: 0) {
                        tile(covers[0])
                        tile(covers[1])
                    }
                    HStack(spacing: 0) {
                        tile(covers[2])
                        tile(covers[3])
                    }
                }
                .transition(.opacity)
            } else if let cover = covers.first {
                Image(decorative: cover, scale: displayScale, orientation: .up)
                    .resizable()
                    .scaledToFill()
                    .frame(width: side, height: side)
                    .transition(.opacity)
            }
        }
        .frame(width: side, height: side)
        .clipShape(shape)
        .overlay {
            shape.strokeBorder(.primary.opacity(0.09), lineWidth: 0.5)
        }
        .shadow(color: .black.opacity(0.12), radius: 10, y: 4)
        .animation(.easeOut(duration: 0.2), value: covers.count)
        .accessibilityHidden(true)
        .task(id: "\(candidateSignature)@\(Int(side * displayScale))") {
            let signature = candidateSignature
            let maxPixels = min(256, max(128, Int((side * displayScale).rounded(.up))))
            let images = await Artwork.playlistCovers(for: tracks, maxPixels: maxPixels)
            guard !Task.isCancelled else { return }
            loaded = (signature, images)
        }
    }

    private func tile(_ image: CGImage) -> some View {
        Image(decorative: image, scale: displayScale, orientation: .up)
            .resizable()
            .scaledToFill()
            .frame(width: side / 2, height: side / 2)
            .clipped()
    }
}
