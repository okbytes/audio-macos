import SwiftUI

/// Floating Liquid Glass bottom player bar modeled on macOS Tahoe Apple Music.
/// Intentionally does not read `player.progress.elapsed`; only `PlaybackScrubber` observes 4 Hz ticks.
struct PlayerBar: View {
    @Environment(Player.self) private var player
    let availableWidth: CGFloat
    let onShowCurrentTrack: () -> Void

    @State private var isVolumePopoverPresented = false

    private enum LayoutTier {
        case full
        case medium
        case compact
    }

    /// Thresholds account for the bar's 20 pt outer margins so full layout gets >= 640 pt and
    /// medium layout gets >= 510 pt of actual bar width.
    private var tier: LayoutTier {
        if availableWidth >= 680 { return .full }
        if availableWidth >= 550 { return .medium }
        return .compact
    }

    private var isEffectivelyMuted: Bool {
        player.isMuted || player.volume <= 0.001
    }

    var body: some View {
        if let track = player.current {
            let isCompact = tier == .compact
            // A full capsule on one line; concentric rounded corners once it stacks to two.
            let height: CGFloat = isCompact ? 84 : 60
            let cornerRadius: CGFloat = isCompact ? 26 : height / 2
            let outerHorizontal: CGFloat = isCompact ? 12 : 20
            let outerBottom: CGFloat = isCompact ? 12 : 16

            Group {
                switch tier {
                case .full:
                    fullLayout(track: track)
                case .medium:
                    mediumLayout(track: track)
                case .compact:
                    compactLayout(track: track)
                }
            }
            .frame(maxWidth: 760)
            .frame(height: height)
            .glassEffect(.regular, in: .rect(cornerRadius: cornerRadius, style: .continuous))
            .padding(.horizontal, outerHorizontal)
            .padding(.bottom, outerBottom)
        }
    }

    // MARK: Responsive layouts

    private func fullLayout(track: Track) -> some View {
        HStack(spacing: 16) {
            transportCluster
                .frame(width: 144, alignment: .leading)

            centerBlock(track: track)
                .frame(maxWidth: .infinity)

            inlineVolumeControl
                .frame(width: 144, alignment: .trailing)
        }
        .padding(.leading, 18)
        .padding(.trailing, 22)
    }

    private func mediumLayout(track: Track) -> some View {
        HStack(spacing: 16) {
            transportCluster
                .frame(width: 144, alignment: .leading)

            centerBlock(track: track)
                .frame(maxWidth: .infinity)

            volumePopoverButton(hitSize: 28)
                .frame(width: 32, alignment: .trailing)
        }
        .padding(.leading, 18)
        .padding(.trailing, 22)
    }

    private func compactLayout(track: Track) -> some View {
        VStack(spacing: 6) {
            HStack(spacing: 10) {
                trackInfoButton(track: track)
                    .frame(maxWidth: .infinity, alignment: .leading)

                transportCluster
            }
            .frame(height: 34)

            HStack(spacing: 8) {
                PlaybackScrubber(trackID: track.id, progress: player.progress, onSeek: player.seek(to:))
                volumePopoverButton(hitSize: 24)
            }
            .frame(height: 24)
        }
        .padding(.horizontal, 14)
        .padding(.top, 10)
        .padding(.bottom, 10)
    }

    // MARK: Left zone — Transport

    private var transportCluster: some View {
        HStack(spacing: 4) {
            TransportIconButton(
                systemImage: "backward.fill",
                symbolSize: 17,
                hitSize: 32,
                helpText: "Previous (⌘←)",
                accessibilityLabel: "Previous",
                action: player.previous
            )

            TransportIconButton(
                systemImage: player.isPlaying ? "pause.fill" : "play.fill",
                symbolSize: 22,
                hitSize: 40,
                helpText: player.isPlaying ? "Pause (Space)" : "Play (Space)",
                accessibilityLabel: player.isPlaying ? "Pause" : "Play",
                useSymbolReplace: true,
                action: player.togglePlayPause
            )
            .animation(.snappy, value: player.isPlaying)

            TransportIconButton(
                systemImage: "forward.fill",
                symbolSize: 17,
                hitSize: 32,
                helpText: "Next (⌘→)",
                accessibilityLabel: "Next",
                isDisabled: !player.hasNext,
                action: player.next
            )

            repeatButton
        }
    }

    private var repeatButton: some View {
        let mode = player.repeatMode
        let systemImage = mode == .one ? "repeat.1" : "repeat"
        return TransportIconButton(
            systemImage: systemImage,
            symbolSize: 15.5,
            symbolWeight: mode == .off ? .regular : .semibold,
            hitSize: 28,
            tone: mode == .off ? .secondary : .accent,
            helpText: "Repeat: \(mode.title)",
            accessibilityLabel: "Repeat",
            accessibilityValue: mode.accessibilityValue,
            action: player.cycleRepeatMode
        )
    }

    // MARK: Center zone — Artwork, Metadata & Scrubber

    private func centerBlock(track: Track) -> some View {
        HStack(spacing: 10) {
            if track.hasArtwork && track.isDownloaded {
                Button(action: onShowCurrentTrack) {
                    ArtworkThumbnail(track: track, side: 42, cornerRadius: 8, debounceMilliseconds: 0)
                }
                .buttonStyle(.plain)
                .accessibilityHidden(true)
            }

            VStack(spacing: 2) {
                trackTitleButton(track: track)
                PlaybackScrubber(trackID: track.id, progress: player.progress, onSeek: player.seek(to:))
            }
        }
    }

    /// Title and artist on one line, with the artist giving way first when space runs out.
    private func trackTitleButton(track: Track) -> some View {
        let detail = track.detail()
        return Button(action: onShowCurrentTrack) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(track.title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.primary)
                    .layoutPriority(1)
                if let detail {
                    Text(detail)
                        .font(.system(size: 12))
                        .foregroundStyle(.primary.opacity(0.65))
                }
            }
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(.rect)
        }
        .modifier(CurrentTrackButton(track: track, detail: detail))
    }

    private func trackInfoButton(track: Track) -> some View {
        let detail = track.detail()
        return Button(action: onShowCurrentTrack) {
            HStack(spacing: 9) {
                if track.hasArtwork && track.isDownloaded {
                    ArtworkThumbnail(track: track, side: 34, cornerRadius: 8, debounceMilliseconds: 0)
                }

                VStack(alignment: .leading, spacing: 1) {
                    Text(track.title)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    if let detail {
                        Text(detail)
                            .font(.system(size: 12))
                            .foregroundStyle(.primary.opacity(0.65))
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .contentShape(.rect)
        }
        .modifier(CurrentTrackButton(track: track, detail: detail))
    }

    // MARK: Right zone — App Volume (neutral monochrome tint matching the scrubber)

    private var inlineVolumeControl: some View {
        HStack(spacing: 6) {
            muteButton(size: 28)

            Slider(value: volumeBinding, in: 0...1)
                .controlSize(.small)
                .tint(.primary)
                .frame(width: 96)
                .accessibilityLabel("Volume")
        }
    }

    private func volumePopoverButton(hitSize: CGFloat) -> some View {
        Button {
            isVolumePopoverPresented.toggle()
        } label: {
            Image(systemName: volumeSymbolName)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(.primary.opacity(0.65))
                .frame(width: hitSize, height: hitSize)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .help("Volume")
        .accessibilityLabel("Volume")
        .popover(isPresented: $isVolumePopoverPresented, arrowEdge: .top) {
            HStack(spacing: 8) {
                muteButton(size: 24)
                Slider(value: volumeBinding, in: 0...1)
                    .controlSize(.small)
                    .tint(.primary)
                    .frame(width: 112)
                    .accessibilityLabel("Volume")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
        }
    }

    private func muteButton(size: CGFloat) -> some View {
        Button(action: player.toggleMute) {
            Image(systemName: volumeSymbolName)
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(.primary.opacity(0.65))
                .frame(width: size, height: size)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .help(isEffectivelyMuted ? "Unmute (⇧⌘M)" : "Mute (⇧⌘M)")
        .accessibilityLabel(isEffectivelyMuted ? "Unmute" : "Mute")
    }

    private var volumeBinding: Binding<Double> {
        Binding(
            get: { player.isMuted ? 0 : Double(player.volume) },
            set: { player.setVolume(Float($0)) }
        )
    }

    private var volumeSymbolName: String {
        if isEffectivelyMuted {
            return "speaker.slash.fill"
        }
        if player.volume < 0.33 {
            return "speaker.wave.1.fill"
        }
        if player.volume < 0.67 {
            return "speaker.wave.2.fill"
        }
        return "speaker.wave.3.fill"
    }
}

/// Shared help and VoiceOver description for the buttons that reveal the current track.
private struct CurrentTrackButton: ViewModifier {
    let track: Track
    let detail: String?

    func body(content: Content) -> some View {
        content
            .buttonStyle(.plain)
            .help("Show Current Track (⌘L)")
            .accessibilityElement(children: .combine)
            .accessibilityLabel(detail.map { "Now Playing, \(track.title), \($0)" } ?? "Now Playing, \(track.title)")
            .accessibilityHint("Shows this track in your library")
    }
}

/// Borderless transport control with subtle hover feedback and no permanent circular chrome.
/// Uses adaptive `HierarchicalShapeStyle` (.primary/.secondary/.tertiary) rather than concrete
/// `Color.primary` so symbols stay consistent with text and scrubber under adaptive Liquid Glass.
private struct TransportIconButton: View {
    enum Tone {
        case primary
        case secondary
        case accent
    }

    let systemImage: String
    let symbolSize: CGFloat
    var symbolWeight: Font.Weight = .medium
    let hitSize: CGFloat
    var tone: Tone = .primary
    let helpText: String
    let accessibilityLabel: String
    var accessibilityValue: String? = nil
    var isDisabled: Bool = false
    var useSymbolReplace: Bool = false
    let action: () -> Void

    @State private var isHovered = false

    private var foregroundStyle: AnyShapeStyle {
        if isDisabled {
            return AnyShapeStyle(.tertiary)
        }
        switch tone {
        case .primary: return AnyShapeStyle(.primary)
        case .secondary: return AnyShapeStyle(.primary.opacity(0.65))
        case .accent: return AnyShapeStyle(Color.accentColor)
        }
    }

    var body: some View {
        Button(action: action) {
            Group {
                if useSymbolReplace {
                    Image(systemName: systemImage)
                        .contentTransition(.symbolEffect(.replace))
                } else {
                    Image(systemName: systemImage)
                }
            }
            .font(.system(size: symbolSize, weight: symbolWeight))
            .foregroundStyle(foregroundStyle)
            .frame(width: hitSize, height: hitSize)
            .background {
                if isHovered && !isDisabled {
                    Circle().fill(.primary.opacity(0.08))
                }
            }
            .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .help(helpText)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityValue(accessibilityValue ?? "")
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.12)) {
                isHovered = hovering
            }
        }
    }
}
