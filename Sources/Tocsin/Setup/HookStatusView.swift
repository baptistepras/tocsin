import SwiftUI
import TocsinCore

/// The hooks' state, with an Install or Repair button when they need one, on the welcome screen and the General page.
struct HookStatusView: View {
    let model: AppModel

    var body: some View {
        let localizer: Localizer = model.localizer
        let hooks: HookSetup = model.hooks
        VStack(alignment: .leading, spacing: 8) {
            switch hooks.state {
            case .installed where !hooks.binaryPresent:
                Label(localizer.tr("hooks.binary-missing"), systemImage: "xmark.octagon.fill").foregroundStyle(Color(nsColor: .systemRed))
            case .installed:
                Label(localizer.tr("hooks.installed"), systemImage: "checkmark.circle.fill").foregroundStyle(Color(nsColor: .systemGreen))
            case .outdated:
                Label(localizer.tr("hooks.outdated"), systemImage: "exclamationmark.triangle.fill").foregroundStyle(Color(nsColor: .systemOrange))
            case .missing:
                Label(localizer.tr("hooks.missing"), systemImage: "circle.dashed").foregroundStyle(.secondary)
            case .unreadable(let reason):
                Label(localizer.tr("hooks.unreadable", reason), systemImage: "xmark.octagon.fill").foregroundStyle(Color(nsColor: .systemRed))
            case .unknown:
                EmptyView()
            }
            if needsAction(hooks) {
                if hooks.canInstall {
                    HStack(spacing: 8) {
                        Button(hooks.state == .missing ? localizer.tr("hooks.install") : localizer.tr("hooks.repair")) {
                            Task { await hooks.install() }
                        }
                        .disabled(hooks.isInstalling)
                        if hooks.isInstalling { ProgressView().controlSize(.small) }
                    }
                } else {
                    Text(localizer.tr("hooks.no-binary")).foregroundStyle(.secondary)
                }
            }
            switch hooks.outcome {
            case .done(_, let backup?):
                Text(localizer.tr("hooks.done.backup", (backup as NSString).abbreviatingWithTildeInPath))
                    .font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
            case .done:
                Text(localizer.tr("hooks.done")).font(.callout).foregroundStyle(.secondary)
            case .failed(let reason):
                Text(localizer.tr("hooks.failed", reason)).font(.callout).foregroundStyle(Color(nsColor: .systemRed)).textSelection(.enabled)
            case nil:
                EmptyView()
            }
        }
    }

    /// Missing, outdated, or installed with no binary behind it. A file that cannot be read must be fixed first.
    private func needsAction(_ hooks: HookSetup) -> Bool {
        switch hooks.state {
        case .missing, .outdated: true
        case .installed: !hooks.binaryPresent
        case .unreadable, .unknown: false
        }
    }
}
