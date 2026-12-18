#if DEBUG
import AppKit
import SwiftUI
import TocsinCore

/// `Tocsin --snapshot-banners <file.png> [--dark] [--en|--fr]`, in a debug build: draws sample banners and the desktop icon
/// with unseen alerts into an image without opening anything on screen, to work on their look.
@MainActor
enum BannerSnapshot {
    static func run(arguments: [String]) -> Bool {
        guard let index = arguments.firstIndex(of: "--snapshot-banners"), index + 1 < arguments.count else { return false }
        let output: String = arguments[index + 1]
        NSApplication.shared.appearance = NSAppearance(named: arguments.contains("--dark") ? .darkAqua : .aqua)
        let root: String = NSTemporaryDirectory() + "tocsin-snapshot-" + UUID().uuidString
        defer { try? FileManager.default.removeItem(atPath: root) }
        let model: AppModel = AppModel(layout: StorageLayout(root: root))
        if arguments.contains("--fr") { model.update { $0.language = .french } }
        if arguments.contains("--en") { model.update { $0.language = .english } }
        let center: BannerCenter = BannerCenter(model: model, isPreview: true)
        var push: JournalEntry = sample("git push origin main", level: .red, rule: ("git.push", "git push"), description: "Push the fix")
        push.transcriptPath = "/x.jsonl"
        var orange: JournalEntry = sample("npm install left-pad", level: .orange, rule: ("pkg.install", "npm install"))
        orange.allowedBy = ["e1"]
        let protection: JournalEntry = sample("touch ~/.claude/settings.json", level: .red,
                                              rule: ("smart.tool-protection", "~/.claude/settings.json"), locked: true)
        let samples: [(JournalEntry, Date?, Bool, Bool, Bool, AllowScope?, String?)] = [
            (push, Date().addingTimeInterval(114), false, false, true, nil, nil),
            (sample("rm -rf build dist", level: .red, rule: ("rm.recursive", "rm -rf")), Date().addingTimeInterval(90), false, false, false, .exactCommand, nil),
            (sample("cd ~/Documents/project && python3 scripts/train.py --epochs 40", level: .yellow, rule: ("script", "train.py:42 rm -rf")), nil, false, false, false, nil, nil),
            (orange, nil, false, false, false, nil, nil),
            (sample("git reset --hard HEAD~3", level: .red, rule: ("git.reset-hard", "git reset --hard")), Date(), true, false, false, nil, nil),
            (push, Date().addingTimeInterval(80), false, true, false, nil, "I fixed the failing test. I will push the fix to main so the CI picks it up."),
        ]
        let width: Double = Double(model.settings.banners.width)
        var views: [AnyView] = []
        for (index, sample) in samples.enumerated() {
            let (_, deadline, grey, expanded, hovered, scope, message) = sample
            var entry: JournalEntry = sample.0
            if index == samples.count - 1 { entry.id = "details" }
            let height: Double = center.preview(entry, deadline: deadline, grey: grey, expanded: expanded, hovered: hovered,
                                                choosing: scope, message: message)
            views.append(AnyView(BannerView(id: entry.id, center: center).frame(width: width, height: height)))
        }
        var combined: JournalEntry = sample("crontab -e && diskutil eraseDisk APFS Empty disk4 && pkill Tocsin", level: .red,
                                            rule: ("locked.stop-tocsin", "pkill Tocsin"), locked: true)
        for (id, culprit) in [("locked.crontab-edit", "crontab -e"), ("locked.disk-erase", "diskutil eraseDisk")] {
            combined.rules = (combined.rules ?? []) + (sample(culprit, level: .red, rule: (id, culprit), locked: true).rules ?? [])
        }
        for entry in [protection, combined] {
            let warned: Double = center.preview(entry, deadline: Date().addingTimeInterval(100), confirming: true)
            views.append(AnyView(BannerView(id: entry.id, center: center).frame(width: width, height: warned)))
        }
        views.append(AnyView(PendingView(center: center).frame(width: width, height: BannerCenter.counterHeight)))
        for (entry, _, _, _, _, _, _) in samples where entry.level != .red || entry.id != "details" {
            model.events.receive(entry)
            model.events.markUnseen(entry.id)
        }
        views.append(AnyView(DesktopIconContent(model: model).background(Color.blue.opacity(0.35))))
        let stack = VStack(spacing: BannerLayout.spacing) { ForEach(views.indices, id: \.self) { views[$0] } }
            .padding(24)
            .background(Color(nsColor: .underPageBackgroundColor))
        let host: NSHostingView = NSHostingView(rootView: stack)
        host.frame = NSRect(origin: .zero, size: host.fittingSize)
        let window: NSWindow = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return true }
        host.cacheDisplay(in: host.bounds, to: bitmap)
        try? bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: output))
        return true
    }

    private static func sample(_ command: String, level: Level, rule: (String, String), description: String? = nil,
                               locked: Bool = false) -> JournalEntry {
        var entry: JournalEntry = JournalEntry(event: .pre, call: .bash(command: command, runInBackground: false), level: level,
                                               project: Project(root: "/Users/user/Tocsin"),
                                               context: EventContext(sessionID: "s", toolUseID: UUID().uuidString, cwd: "/Users/user/Tocsin"))
        entry.description = description
        entry.rules = [try! JSONDecoder().decode(LoggedRule.self, from: Data(
            #"{"rule_id":"\#(rule.0)","level":"\#(level == .orange ? "red" : level.rawValue)","culprit":"\#(rule.1)","locked":\#(locked)}"#.utf8))]
        return entry
    }
}
#endif
