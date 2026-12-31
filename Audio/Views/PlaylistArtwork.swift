import CoreGraphics
import SwiftUI

/// A playlist header's artwork: a seamless 2x2 mosaic of four distinct covers, or a single cover.
/// Holds its space while covers load so the title never shifts.
struct PlaylistArtwork: View {
    let covers: [CGImage]
    let side: CGFloat

    @Environment(\.displayScale) private var displayScale

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        ZStack {
            shape.fill(.quaternary)
            if covers.count == 4 {
                VStack(spacing: 0) {
                    HStack(spacing: 0) {
                        tile(covers[0], side: side / 2)
                        tile(covers[1], side: side / 2)
                    }
                    HStack(spacing: 0) {
                        tile(covers[2], side: side / 2)
                        tile(covers[3], side: side / 2)
                    }
                }
            } else if let cover = covers.first {
                tile(cover, side: side)
            }
        }
        .frame(width: side, height: side)
        .clipShape(shape)
        .overlay {
            shape.strokeBorder(.primary.opacity(0.09), lineWidth: 0.5)
        }
        .shadow(color: .black.opacity(0.24), radius: 10, y: 5)
        .accessibilityHidden(true)
    }

    private func tile(_ image: CGImage, side: CGFloat) -> some View {
        Image(decorative: image, scale: displayScale, orientation: .up)
            .resizable()
            .scaledToFill()
            .frame(width: side, height: side)
            .clipped()
    }
}
