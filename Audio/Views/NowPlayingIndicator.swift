import AppKit
import SwiftUI

/// Bouncing bars marking the current track or playlist. They hold still when playback is paused, the
/// window is inactive, or Reduce Motion is on.
struct NowPlayingIndicator: View {
    let isPlaying: Bool
    let tint: Color

    @Environment(\.appearsActive) private var appearsActive
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Bars(isAnimating: isPlaying && appearsActive && !reduceMotion, tint: tint)
            .frame(width: BarsView.size.width, height: BarsView.size.height)
            .accessibilityElement()
            .accessibilityLabel(isPlaying ? "Playing" : "Paused")
    }
}

/// Runs in Core Animation because the render server plays it without waking the app. SwiftUI's repeating
/// symbol effects redraw in-process at the display's full rate, which held the app near 20% CPU for as
/// long as anything played.
private struct Bars: NSViewRepresentable {
    let isAnimating: Bool
    let tint: Color

    func makeNSView(context: Context) -> BarsView {
        BarsView()
    }

    func updateNSView(_ view: BarsView, context: Context) {
        view.update(color: tint.resolve(in: context.environment).cgColor, isAnimating: isAnimating)
    }
}

private final class BarsView: NSView {
    static let size = CGSize(width: 14, height: 12)

    private static let animationKey = "bounce"
    /// Each bar's resting height, lowest height, and seconds per bounce, as fractions of full height.
    /// The uneven timings keep the bars from moving in step.
    private static let bars: [(rest: CGFloat, low: CGFloat, duration: CFTimeInterval)] = [
        (0.45, 0.25, 0.42), (0.9, 0.35, 0.53), (0.6, 0.2, 0.37), (0.35, 0.3, 0.47),
    ]

    private let barLayers = bars.map { _ in CALayer() }
    private var isAnimating = false

    init() {
        super.init(frame: CGRect(origin: .zero, size: Self.size))
        wantsLayer = true
        let width: CGFloat = 2
        let gap = (Self.size.width - width * CGFloat(barLayers.count)) / CGFloat(barLayers.count - 1)
        for (index, bar) in barLayers.enumerated() {
            bar.bounds = CGRect(x: 0, y: 0, width: width, height: Self.size.height * Self.bars[index].rest)
            bar.position = CGPoint(x: width / 2 + CGFloat(index) * (width + gap), y: Self.size.height / 2)
            bar.cornerRadius = width / 2
            layer?.addSublayer(bar)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Lets clicks reach the row underneath.
    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    /// AppKit drops a layer's animations when its view leaves the window, as rows do while scrolling.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        applyAnimations()
    }

    func update(color: CGColor, isAnimating: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for bar in barLayers {
            bar.backgroundColor = color
        }
        CATransaction.commit()
        if self.isAnimating != isAnimating {
            self.isAnimating = isAnimating
            applyAnimations()
        }
    }

    private func applyAnimations() {
        for (bar, shape) in zip(barLayers, Self.bars) {
            bar.removeAnimation(forKey: Self.animationKey)
            guard isAnimating, window != nil else { continue }
            let bounce = CABasicAnimation(keyPath: "bounds.size.height")
            bounce.fromValue = Self.size.height * shape.low
            bounce.toValue = Self.size.height
            bounce.duration = shape.duration
            bounce.autoreverses = true
            bounce.repeatCount = .infinity
            bounce.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            bounce.isRemovedOnCompletion = false
            bounce.preferredFrameRateRange = CAFrameRateRange(minimum: 15, maximum: 30, preferred: 30)
            bar.add(bounce, forKey: Self.animationKey)
        }
    }
}
