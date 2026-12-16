import SwiftUI
import TocsinCore

/// "Test a command": the level, rules and culprits the hook would give a command in a folder, with the rules of the
/// page (saved or not) and optionally a script's content. Nothing runs; the result follows each change of the rules.
struct CommandTestView: View {
    let model: AppModel
    var sampleCommand: String?
    @State private var command: String = ""
    @State private var cwd: String = ""
    @State private var showsScript: Bool = false
    @State private var scriptPath: String = ""
    @State private var scriptContent: String = ""
    @State private var result: Classification?
    @State private var cannotTest: Bool = false

    var body: some View {
        let localizer: Localizer = model.localizer
        VStack(alignment: .leading, spacing: 9) {
            SectionTitle(title: localizer.tr("rules.test"), hint: localizer.tr("rules.test.hint"))
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 7) {
                GridRow {
                    Text(localizer.tr("rules.test.command")).gridColumnAlignment(.trailing)
                    TextField(text: $command, prompt: Text(verbatim: "git push --force")) { EmptyView() }
                        .font(.system(.body, design: .monospaced))
                        .onSubmit(run)
                }
                GridRow {
                    Text(localizer.tr("rules.test.cwd"))
                    TextField(text: $cwd) { EmptyView() }
                        .font(.system(.body, design: .monospaced))
                        .onSubmit(run)
                }
            }
            DisclosureGroup(localizer.tr("rules.test.script"), isExpanded: $showsScript) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(localizer.tr("rules.test.script.hint")).font(.callout).foregroundStyle(.secondary)
                    HStack {
                        Text(localizer.tr("rules.test.script.path"))
                        TextField(text: $scriptPath, prompt: Text(verbatim: guessedScript ?? "script.py")) { EmptyView() }
                            .font(.system(.body, design: .monospaced))
                            .frame(maxWidth: 320)
                    }
                    TextEditor(text: $scriptContent)
                        .font(.system(size: 11, design: .monospaced))
                        .frame(height: 110)
                        .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Color.secondary.opacity(0.3)))
                }
                .padding(.top, 6)
            }
            HStack {
                Button(localizer.tr("rules.test.run"), action: run)
                    .disabled(command.trimmingCharacters(in: .whitespaces).isEmpty)
                if cannotTest {
                    Text(localizer.tr("rules.test.invalid")).foregroundStyle(.red)
                }
            }
            if let result {
                TestResult(model: model, result: result)
            }
        }
        .onAppear {
            if cwd.isEmpty { cwd = model.events.recent(1).first?.entry.cwd ?? NSHomeDirectory() }
            if let sampleCommand, command.isEmpty {
                command = sampleCommand
                run()
            }
        }
        .onChange(of: model.rules.draft) {
            if result != nil { run() }
        }
    }

    /// The file the command would run, offered as the one the pasted content stands for.
    private var guessedScript: String? {
        CommandTest.scriptPath(of: command, cwd: folder)
    }

    /// The folder as typed, with `~` expanded; the home folder when empty.
    private var folder: String {
        let typed: String = cwd.trimmingCharacters(in: .whitespaces)
        if typed.isEmpty { return NSHomeDirectory() }
        return (typed as NSString).expandingTildeInPath
    }

    private func run() {
        let text: String = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        guard let book = model.rules.book else {
            cannotTest = true
            result = nil
            return
        }
        cannotTest = false
        var script: (path: String, content: String)?
        if showsScript, !scriptContent.isEmpty {
            let path: String = scriptPath.trimmingCharacters(in: .whitespaces)
            if let file = path.isEmpty ? guessedScript : path { script = (path: file, content: scriptContent) }
        }
        result = CommandTest.run(text, cwd: folder, rules: book, allowlist: model.allowlist.load().value, script: script)
    }
}

/// A test's level and each matching rule with its culprit and note.
private struct TestResult: View {
    let model: AppModel
    let result: Classification

    var body: some View {
        let localizer: Localizer = model.localizer
        let colors: LevelColors = model.settings.banners.colors
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 7) {
                Circle().fill(Color(level: result.level, colors: colors)).frame(width: 11, height: 11)
                Text(localizer.levelName(result.level)).font(.headline)
                if !result.allowedBy.isEmpty {
                    Text(localizer.tr("rules.test.allowed")).foregroundStyle(.secondary)
                }
            }
            if result.matches.isEmpty {
                Text(localizer.tr("rules.test.no-rule")).foregroundStyle(.secondary)
            }
            ForEach(Array(result.matches.enumerated()), id: \.offset) { _, match in
                VStack(alignment: .leading, spacing: 1) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Circle().fill(Color(level: match.level, colors: colors)).frame(width: 7, height: 7)
                        Text(verbatim: match.culprit).font(.system(size: 12, weight: .semibold, design: .monospaced))
                        Text(verbatim: match.ruleID).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary)
                        if match.isLocked { Image(systemName: "lock.fill").font(.system(size: 9)).foregroundStyle(.secondary) }
                    }
                    if let description = model.rules.description(of: match.ruleID) {
                        Text(localizer.ruleDescription(id: match.ruleID, description)).font(.callout).padding(.leading, 13)
                    }
                    if let note = match.note {
                        Text(verbatim: note).font(.callout).foregroundStyle(.secondary).padding(.leading, 13)
                    }
                }
                .textSelection(.enabled)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color(level: result.level, colors: colors).opacity(0.08)))
    }
}
