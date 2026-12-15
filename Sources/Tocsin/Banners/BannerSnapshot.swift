#if DEBUG
import AppKit
import SwiftUI
import TocsinCore

/// `Tocsin --snapshot-banners <file.png> [--dark]`, in a debug build: draws sample banners into an image without
/// opening anything on screen, to work on their look.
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
        let center: BannerCenter = BannerCenter(model: model)
        let samples: [(JournalEntry, Date?, Bool, Bool, Bool)] = [
            (sample("git push origin main", level: .red, rule: ("git.push", "git push"), description: "Push the fix"), Date().addingTimeInterval(114), false, false, true),
            (sample("cd ~/Documents/project && python3 scripts/train.py --epochs 40", level: .yellow, rule: ("script", "train.py:42 rm -rf")), nil, false, false, false),
            (sample("npm install left-pad", level: .orange, rule: ("pkg.install", "npm install")), nil, false, false, false),
            (sample("git reset --hard HEAD~3", level: .red, rule: ("git.reset-hard", "git reset --hard")), Date(), true, false, false),
            (sample("rm -rf build dist", level: .red, rule: ("rm.recursive", "rm -rf"), description: "Clean the build folders"), Date().addingTimeInterval(80), false, true, false),
        ]
        let width: Double = Double(model.settings.banners.width)
        var views: [AnyView] = []
        for (entry, deadline, grey, expanded, hovered) in samples {
            center.preview(entry, deadline: deadline, grey: grey, expanded: expanded, hovered: hovered)
            let height: Double = Double(model.settings.banners.height) + (expanded ? BannerCenter.detailsHeight : 0)
            views.append(AnyView(BannerView(id: entry.id, center: center).frame(width: width, height: height)))
        }
        views.append(AnyView(PendingView(center: center).frame(width: width, height: BannerCenter.counterHeight)))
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

    private static func sample(_ command: String, level: Level, rule: (String, String), description: String? = nil) -> JournalEntry {
        var entry: JournalEntry = JournalEntry(event: .pre, call: .bash(command: command, runInBackground: false), level: level,
                                               project: Project(root: "/Users/user/Tocsin"),
                                               context: EventContext(sessionID: "s", toolUseID: UUID().uuidString, cwd: "/Users/user/Tocsin"))
        entry.description = description
        entry.rules = [try! JSONDecoder().decode(LoggedRule.self, from: Data(
            #"{"rule_id":"\#(rule.0)","level":"\#(level == .orange ? "red" : level.rawValue)","culprit":"\#(rule.1)"}"#.utf8))]
        return entry
    }
}
#endif
