import SwiftUI

/// A short transient message floating above the player bar for playback or download failures.
struct NoticeView: View {
    let message: String

    var body: some View {
        Text(message)
            .font(.footnote.weight(.medium))
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .glassEffect(.regular, in: .rect(cornerRadius: 18, style: .continuous))
            .frame(maxWidth: 440)
            .padding(.horizontal, 24)
    }
}
