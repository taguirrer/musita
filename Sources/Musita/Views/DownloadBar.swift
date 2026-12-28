import DictationCore
import SwiftUI

/// A model on its way: what it is for, a bar, how many megabytes of how many, and ✕ to stop.
struct DownloadBar: View {
    let title: String
    /// Nil until the first bytes arrive (or between two files of a group).
    let job: ModelDownloads.Job?
    var cancel: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: "arrow.down.circle").foregroundStyle(Color.accentColor)
                Text(title).lineLimit(1)
                Spacer(minLength: 6)
                if let cancel {
                    Button(action: cancel) { Image(systemName: "xmark") }
                        .buttonStyle(.plain)
                        .foregroundStyle(Color.quiet)
                        .help(tr("Cancelar la descarga", "Cancel the download"))
                }
            }
            .font(.ui(.small))
            if let job {
                ProgressView(value: job.fraction).progressViewStyle(.linear).controlSize(.small)
                Text(job.line).font(.ui(.small).monospacedDigit()).foregroundStyle(Color.quiet)
            } else {
                ProgressView().progressViewStyle(.linear).controlSize(.small)
                Text(tr("Empezando…", "Starting…")).font(.ui(.small)).foregroundStyle(Color.quiet)
            }
        }
        .animation(.linear(duration: 0.2), value: job?.received)
    }
}
