import SwiftUI
import TocsinCore

/// The result of Stop process, under a banner or a history row (SPEC 7.5): a short line, the processes to choose
/// from when several match, and Force when SIGTERM was not enough.
struct StopResult: View {
    let state: ProcessStopper.State
    let color: Color
    let localizer: Localizer
    let choose: (ProcessSnapshot) -> Void
    let force: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                switch state {
                case .searching:
                    ProgressView().controlSize(.mini)
                    Text(localizer.tr("process.searching"))
                case .choosing:
                    Text(localizer.tr("process.choose"))
                case .stopping:
                    ProgressView().controlSize(.mini)
                    Text(localizer.tr("process.stopping"))
                case .stopped:
                    Image(systemName: "checkmark")
                    Text(localizer.tr("process.stopped"))
                case .alreadyFinished:
                    Text(localizer.tr("process.finished"))
                case .stillRunning:
                    Text(localizer.tr("process.still-running")).foregroundStyle(Color(nsColor: .systemRed))
                    Button(localizer.tr("process.force"), action: force)
                        .buttonStyle(PillButtonStyle(fill: color, text: .white))
                case .forcing:
                    ProgressView().controlSize(.mini)
                    Text(localizer.tr("process.forcing"))
                case .failed:
                    Text(localizer.tr("process.failed")).foregroundStyle(Color(nsColor: .systemRed))
                }
            }
            if case .choosing(let options) = state {
                ForEach(options) { process in
                    Button {
                        choose(process)
                    } label: {
                        Text(label(process)).underline()
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .font(.system(size: 11, weight: .medium))
        .foregroundStyle(.secondary)
        .lineLimit(1)
    }

    private func label(_ process: ProcessSnapshot) -> String {
        let started: String = process.started?.formatted(Date.FormatStyle(date: .omitted, time: .standard, locale: localizer.locale)) ?? "?"
        return localizer.tr("process.item", process.pid, started)
    }
}
