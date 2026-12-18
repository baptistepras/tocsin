import SwiftUI
import TocsinCore

/// The hooks' state with the buttons it needs (Install, Repair, Remove the hooks), on the welcome screen, the
/// General page and, in short, at the top of the main window.
struct HookStatusView: View {
    let model: AppModel
    /// The one-line form for the top of the main window: no message once all is well, no result text.
    var compact: Bool = false

    var body: some View {
        let localizer: Localizer = model.localizer
        let hooks: HookSetup = model.hooks
        if compact {
            if hooks.needsAttention {
                HStack(spacing: 10) {
                    message(localizer, hooks)
                    Spacer(minLength: 8)
                    buttons(localizer, hooks)
                }
            }
        } else {
            VStack(alignment: .leading, spacing: 8) {
                message(localizer, hooks)
                HStack(spacing: 8) { buttons(localizer, hooks) }
                result(localizer, hooks)
            }
        }
    }

    @ViewBuilder
    private func message(_ localizer: Localizer, _ hooks: HookSetup) -> some View {
        if hooks.binaryBlocks {
            if case .failing(let output) = hooks.binary {
                Label(localizer.tr("hooks.binary-failing", output), systemImage: "xmark.octagon.fill")
                    .foregroundStyle(Color(nsColor: .systemRed))
                    .textSelection(.enabled)
            } else {
                Label(localizer.tr("hooks.binary-missing"), systemImage: "xmark.octagon.fill").foregroundStyle(Color(nsColor: .systemRed))
            }
        } else {
            switch hooks.state {
            case .installed where isTesting(hooks):
                Label(localizer.tr("hooks.testing"), systemImage: "hourglass").foregroundStyle(.secondary)
            case .installed:
                Label(localizer.tr("hooks.installed"), systemImage: "checkmark.circle.fill").foregroundStyle(Color(nsColor: .systemGreen))
            case .outdated:
                Label(localizer.tr("hooks.outdated"), systemImage: "exclamationmark.triangle.fill").foregroundStyle(Color(nsColor: .systemOrange))
            case .missing:
                Label(localizer.tr("hooks.missing"), systemImage: "exclamationmark.triangle.fill").foregroundStyle(Color(nsColor: .systemOrange))
            case .unreadable(let reason):
                Label(localizer.tr("hooks.unreadable", reason), systemImage: "xmark.octagon.fill").foregroundStyle(Color(nsColor: .systemRed))
            case .unknown:
                EmptyView()
            }
        }
    }

    @ViewBuilder
    private func buttons(_ localizer: Localizer, _ hooks: HookSetup) -> some View {
        if needsRepair(hooks) {
            if hooks.canInstall {
                Button(hooks.state == .missing ? localizer.tr("hooks.install") : localizer.tr("hooks.repair")) {
                    Task { await hooks.install() }
                }
                .disabled(hooks.isWorking)
            } else if !compact {
                Text(localizer.tr("hooks.no-binary")).foregroundStyle(.secondary)
            }
        }
        if hooks.binaryBlocks {
            Button(localizer.tr("hooks.remove")) { Task { await hooks.removeHooks() } }
                .disabled(hooks.isWorking)
        }
        if hooks.isWorking { ProgressView().controlSize(.small) }
    }

    @ViewBuilder
    private func result(_ localizer: Localizer, _ hooks: HookSetup) -> some View {
        switch hooks.outcome {
        case .done(_, let backup?):
            Text(localizer.tr("hooks.done.backup", (backup as NSString).abbreviatingWithTildeInPath))
                .font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
        case .done:
            Text(localizer.tr("hooks.done")).font(.callout).foregroundStyle(.secondary)
        case .removed:
            Text(localizer.tr("hooks.removed")).font(.callout).foregroundStyle(.secondary)
        case .failed(let reason):
            Text(localizer.tr("hooks.failed", reason)).font(.callout).foregroundStyle(Color(nsColor: .systemRed)).textSelection(.enabled)
        case nil:
            EmptyView()
        }
    }

    /// Missing, outdated, or a binary that blocks. A file that cannot be read must be fixed first.
    private func needsRepair(_ hooks: HookSetup) -> Bool {
        switch hooks.state {
        case .missing, .outdated: true
        case .installed: hooks.binaryBlocks
        case .unreadable, .unknown: false
        }
    }

    /// The entries are there and the binary's self-test has not answered yet.
    private func isTesting(_ hooks: HookSetup) -> Bool {
        (hooks.state == .installed || hooks.state == .outdated) && hooks.binary == .unknown
    }
}
