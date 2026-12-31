import SwiftUI

/// Leaf scrubber view — the ONLY view in the hierarchy that observes `PlaybackProgress.elapsed`,
/// ensuring 4 Hz playback ticks never invalidate PlayerBar or track lists.
struct PlaybackScrubber: View {
    let trackID: Track.ID
    let progress: PlaybackProgress
    let onSeek: (TimeInterval) -> Void

    @AppStorage("showsRemainingTime") private var showsRemainingTime = true
    @FocusState private var isFocused: Bool
    @State private var isHovered = false
    @State private var dragState: (trackID: Track.ID, fraction: Double)?

    var body: some View {
        let duration = progress.duration
        let isSeekable = duration.isFinite && duration > 0
        let liveFraction = isSeekable ? min(1, max(0, progress.elapsed / duration)) : 0
        let activeDragFraction = dragState?.trackID == trackID ? dragState?.fraction : nil
        let fraction = activeDragFraction ?? liveFraction
        let displayedElapsed = isSeekable ? fraction * duration : progress.elapsed
        let expanded = isSeekable && (isHovered || isFocused || activeDragFraction != nil)
        let widths = timestampWidths(for: duration)

        HStack(spacing: 7) {
            Text(TimeFormat.elapsed(displayedElapsed))
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(.primary.opacity(0.72))
                .frame(minWidth: widths.leading, alignment: .trailing)
                .fixedSize()

            GeometryReader { geo in
                let width = max(1, geo.size.width)
                let railHeight: CGFloat = expanded ? 5 : 3
                let thumbDiameter: CGFloat = 10
                let fillWidth = max(0, min(width, width * fraction))
                let thumbOffset = max(0, min(width - thumbDiameter, fillWidth - thumbDiameter / 2))

                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.primary.opacity(isSeekable ? 0.22 : 0.10))
                        .frame(height: railHeight)

                    if isSeekable {
                        Capsule()
                            .fill(Color.primary.opacity(expanded ? 0.92 : 0.76))
                            .frame(width: fillWidth, height: railHeight)

                        Circle()
                            .fill(Color.primary)
                            .frame(width: thumbDiameter, height: thumbDiameter)
                            .shadow(color: .black.opacity(0.22), radius: 2, y: 1)
                            .offset(x: thumbOffset)
                            .opacity(expanded ? 1 : 0)
                            .scaleEffect(expanded ? 1 : 0.6)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(.rect)
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            guard isSeekable else { return }
                            let nextFraction = min(1, max(0, value.location.x / width))
                            if let drag = dragState {
                                guard drag.trackID == trackID else { return }
                                dragState = (trackID, nextFraction)
                            } else {
                                dragState = (trackID, nextFraction)
                            }
                        }
                        .onEnded { value in
                            defer { dragState = nil }
                            guard isSeekable, let drag = dragState, drag.trackID == trackID else { return }
                            let finalFraction = min(1, max(0, value.location.x / width))
                            onSeek(finalFraction * duration)
                        }
                )
            }
            .frame(height: 18)
            .focusable(isSeekable)
            .focused($isFocused)
            .onKeyPress(.leftArrow) {
                guard isSeekable else { return .ignored }
                onSeek(max(0, progress.elapsed - 5))
                return .handled
            }
            .onKeyPress(.rightArrow) {
                guard isSeekable else { return .ignored }
                onSeek(min(duration, progress.elapsed + 5))
                return .handled
            }
            .onHover { hovering in
                withAnimation(.easeOut(duration: 0.12)) {
                    isHovered = hovering
                }
            }
            .animation(.easeOut(duration: 0.12), value: activeDragFraction != nil)
            .animation(.easeOut(duration: 0.12), value: isFocused)
            .accessibilityRepresentation {
                Slider(
                    value: Binding(
                        get: { displayedElapsed },
                        set: { newTime in
                            guard isSeekable else { return }
                            onSeek(newTime)
                        }
                    ),
                    in: 0...max(1, duration)
                ) {
                    Text("Playback Position")
                }
                .disabled(!isSeekable)
            }

            Button {
                showsRemainingTime.toggle()
            } label: {
                Text(trailingTimeText(elapsed: displayedElapsed, duration: duration, isSeekable: isSeekable))
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(.primary.opacity(0.72))
                    .frame(minWidth: widths.trailing, alignment: .leading)
                    .fixedSize()
            }
            .buttonStyle(.plain)
            .help(showsRemainingTime ? "Show Total Duration" : "Show Remaining Time")
            .accessibilityLabel(showsRemainingTime ? "Time Remaining" : "Total Duration")
        }
        .frame(height: 18)
        .onChange(of: trackID) { _, _ in
            dragState = nil
        }
    }

    private func timestampWidths(for duration: TimeInterval) -> (leading: CGFloat, trailing: CGFloat) {
        let total = duration.isFinite ? max(0, Int(duration.rounded())) : 0
        if total >= 3600 {
            return (46, 54)
        }
        if total >= 600 {
            return (34, 42)
        }
        return (28, 36)
    }

    private func trailingTimeText(elapsed: TimeInterval, duration: TimeInterval, isSeekable: Bool) -> String {
        guard isSeekable else { return "—" }
        if showsRemainingTime {
            return TimeFormat.remaining(elapsed: elapsed, duration: duration)
        }
        return TimeFormat.duration(duration)
    }
}
