import AVFoundation
import AppKit
import CoreGraphics
import ImageIO
import SwiftUI

/// Caps concurrent cover-art decodes so fast scrolling through hundreds of large embedded covers
/// does not spike memory footprint.
private actor DecodeGate {
    private let limit: Int
    private var active = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init(limit: Int) {
        self.limit = limit
    }

    func acquire() async {
        if active < limit {
            active += 1
            return
        }
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }

    func release() {
        if let next = waiters.first {
            waiters.removeFirst()
            next.resume()
        } else {
            active = max(0, active - 1)
        }
    }
}

/// Thread-safe bounded wrapper around NSCache for Sendable access off the main actor.
private nonisolated final class ThumbnailCache: @unchecked Sendable {
    private let storage: NSCache<NSString, CGImage>

    init(totalCostLimit: Int, countLimit: Int) {
        let cache = NSCache<NSString, CGImage>()
        cache.totalCostLimit = totalCostLimit
        cache.countLimit = countLimit
        self.storage = cache
    }

    func object(forKey key: String) -> CGImage? {
        storage.object(forKey: key as NSString)
    }

    func setObject(_ image: CGImage, forKey key: String, cost: Int) {
        storage.setObject(image, forKey: key as NSString, cost: cost)
    }
}

/// Cover art embedded in an audio file's tags, decoded off the main actor with bounded memory and
/// bounded decode concurrency.
nonisolated enum Artwork {
    private static let decodeGate = DecodeGate(limit: 3)
    private static let cache = ThumbnailCache(totalCostLimit: 16 * 1024 * 1024, countLimit: 400)

    /// Fast cache lookup for immediate display without spawning an async task.
    static func cachedThumbnail(for track: Track, maxPixels: Int) -> CGImage? {
        guard track.isDownloaded, track.hasArtwork else { return nil }
        return cache.object(forKey: cacheKey(for: track, maxPixels: maxPixels))
    }

    /// Reads and downsamples embedded artwork to at most `maxPixels` on its longest edge.
    /// Never opens undownloaded cloud files.
    @concurrent static func thumbnail(for track: Track, maxPixels: Int) async -> CGImage? {
        guard track.isDownloaded, track.hasArtwork, maxPixels > 0 else { return nil }
        let key = cacheKey(for: track, maxPixels: maxPixels)
        if let cached = cache.object(forKey: key) {
            return cached
        }
        guard !Task.isCancelled else { return nil }
        await decodeGate.acquire()
        defer { Task { await decodeGate.release() } }
        guard !Task.isCancelled else { return nil }
        if let cached = cache.object(forKey: key) {
            return cached
        }
        guard let image = await decodeImage(for: track.url, maxPixels: maxPixels) else { return nil }
        let cost = max(1, image.bytesPerRow * image.height)
        cache.setObject(image, forKey: key, cost: cost)
        return image
    }

    /// Collects up to four visually distinct embedded covers from locally available tracks for a
    /// playlist header mosaic. Returns 4 distinct covers for a 2x2 mosaic, 1 cover when 1-3 exist,
    /// or empty when no local artwork decodes.
    @concurrent static func playlistCovers(for tracks: [Track], maxPixels: Int) async -> [CGImage] {
        let candidates = tracks.lazy.filter { $0.isDownloaded && $0.hasArtwork }.prefix(12)
        var distinct: [(image: CGImage, signature: [UInt8])] = []
        var firstImage: CGImage?

        for track in candidates {
            guard !Task.isCancelled else { return [] }
            guard let image = await thumbnail(for: track, maxPixels: maxPixels) else { continue }
            if firstImage == nil {
                firstImage = image
            }
            let signature = sampleSignature(of: image)
            let isDuplicate = distinct.contains { areVisuallySimilar($0.signature, signature) }
            if !isDuplicate {
                distinct.append((image, signature))
                if distinct.count == 4 {
                    return distinct.map(\.image)
                }
            }
        }
        return firstImage.map { [$0] } ?? []
    }

    /// Averages covers down to a 4x2 grid of colors, laid out side by side, for a soft header wash.
    static func washColors(from covers: [CGImage]) -> [Color] {
        guard !covers.isEmpty else { return [] }
        let (columns, rows) = (4, 2)
        var pixels = [UInt8](repeating: 0, count: columns * rows * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer in
            guard
                let context = CGContext(
                    data: buffer.baseAddress,
                    width: columns,
                    height: rows,
                    bitsPerComponent: 8,
                    bytesPerRow: columns * 4,
                    space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                )
            else { return false }
            context.interpolationQuality = .high
            let width = CGFloat(columns) / CGFloat(covers.count)
            for (index, cover) in covers.enumerated() {
                context.draw(cover, in: CGRect(x: CGFloat(index) * width, y: 0, width: width, height: CGFloat(rows)))
            }
            return true
        }
        guard drawn else { return [] }
        return stride(from: 0, to: pixels.count, by: 4).map { offset in
            Color(
                red: Double(pixels[offset]) / 255,
                green: Double(pixels[offset + 1]) / 255,
                blue: Double(pixels[offset + 2]) / 255
            )
        }
    }

    /// Decodes a single Now Playing image for system integration without filling the thumbnail cache.
    @concurrent static func nowPlayingImage(for track: Track, maxPixels: Int = 512) async -> NSImage? {
        guard track.isDownloaded, track.hasArtwork, maxPixels > 0 else { return nil }
        await decodeGate.acquire()
        defer { Task { await decodeGate.release() } }
        guard !Task.isCancelled, let cgImage = await decodeImage(for: track.url, maxPixels: maxPixels) else {
            return nil
        }
        return NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
    }

    static func cacheKey(for track: Track, maxPixels: Int) -> String {
        "\(track.artworkCacheKey)@\(maxPixels)"
    }

    /// Reads the file's cover art via ImageIO thumbnailing so huge covers never decode full-size.
    @concurrent static func decodeImage(for url: URL, maxPixels: Int) async -> CGImage? {
        let asset = AVURLAsset(url: url)
        guard
            let metadata = try? await asset.load(.metadata),
            let item = metadata.first(where: { $0.commonKey == .commonKeyArtwork }),
            let data = try? await item.load(.dataValue),
            let source = CGImageSourceCreateWithData(data as CFData, nil)
        else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    /// Downsamples cover art to a 12x12 RGB buffer for perceptual duplicate detection across tracks
    /// of the same album, tolerating minor JPEG re-encoding differences.
    private static func sampleSignature(of image: CGImage) -> [UInt8] {
        let side = 12
        let bytesPerRow = side * 4
        var pixels = [UInt8](repeating: 0, count: side * bytesPerRow)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
        pixels.withUnsafeMutableBytes { buffer in
            guard
                let context = CGContext(
                    data: buffer.baseAddress,
                    width: side,
                    height: side,
                    bitsPerComponent: 8,
                    bytesPerRow: bytesPerRow,
                    space: colorSpace,
                    bitmapInfo: bitmapInfo
                )
            else { return }
            context.interpolationQuality = .low
            context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        }
        return pixels
    }

    private static func areVisuallySimilar(_ lhs: [UInt8], _ rhs: [UInt8]) -> Bool {
        guard lhs.count == rhs.count, !lhs.isEmpty else { return false }
        var totalDiff = 0
        for i in stride(from: 0, to: lhs.count, by: 4) {
            totalDiff += abs(Int(lhs[i]) - Int(rhs[i]))
            totalDiff += abs(Int(lhs[i + 1]) - Int(rhs[i + 1]))
            totalDiff += abs(Int(lhs[i + 2]) - Int(rhs[i + 2]))
        }
        let channels = (lhs.count / 4) * 3
        return (totalDiff / max(1, channels)) < 8
    }
}
