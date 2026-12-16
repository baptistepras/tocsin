@testable import TocsinTestSupport
@testable import TocsinCore
import Testing

private let t0: Date = Date(timeIntervalSince1970: 1_797_350_400)

private func at(_ seconds: TimeInterval) -> Date {
    t0.addingTimeInterval(seconds)
}

@Suite("Banners: queue and timers")
struct BannerQueueTests {
    @Test("Waiting red calls go first; the rest keep their order; only the first N are visible")
    func order() {
        var queue: BannerQueue = BannerQueue(maxVisible: 2, greyDuration: 5)
        queue.add(id: "y1", level: .yellow, duration: 5, deadline: nil, now: at(0))
        queue.add(id: "o1", level: .orange, duration: 5, deadline: nil, now: at(0))
        queue.add(id: "r1", level: .red, duration: nil, deadline: at(120), now: at(1))
        queue.add(id: "y1", level: .yellow, duration: 5, deadline: nil, now: at(1))
        #expect(queue.banners.map(\.id) == ["r1", "y1", "o1"])
        #expect(queue.visible.map(\.id) == ["r1", "y1"])
        #expect(queue.hiddenCount == 1)
        queue.setMaxVisible(5, now: at(1))
        #expect(queue.hiddenCount == 0)
    }

    @Test("A banner's time only runs while it is visible and not hovered")
    func timers() {
        var queue: BannerQueue = BannerQueue(maxVisible: 1, greyDuration: 5)
        queue.add(id: "a", level: .yellow, duration: 5, deadline: nil, now: at(0))
        queue.add(id: "b", level: .yellow, duration: 5, deadline: nil, now: at(0))
        #expect(queue.nextDeadline() == at(5))
        // Hovering pauses a for 10 s
        queue.setHovered("a", true, now: at(2))
        #expect(queue.nextDeadline() == nil)
        #expect(queue.advance(now: at(12)).isEmpty)
        queue.setHovered("a", false, now: at(12))
        #expect(queue.nextDeadline() == at(15))
        #expect(queue.advance(now: at(15)) == [.expired("a")])
        // b only starts now, so it is not skipped
        #expect(queue.visible.map(\.id) == ["b"])
        #expect(queue.banner("b")?.remaining == 5)
        #expect(queue.advance(now: at(19)).isEmpty)
        #expect(queue.advance(now: at(20)) == [.expired("b")])
        #expect(queue.banners.isEmpty && queue.nextDeadline() == nil)
    }

    @Test("A banner pushed out by a red call keeps the time it had left")
    func pushedOut() {
        var queue: BannerQueue = BannerQueue(maxVisible: 1, greyDuration: 5)
        queue.add(id: "y", level: .yellow, duration: 5, deadline: nil, now: at(0))
        queue.add(id: "r", level: .red, duration: nil, deadline: at(60), now: at(3))
        #expect(queue.visible.map(\.id) == ["r"])
        #expect(queue.banner("y")?.remaining == 2)
        queue.remove("r", now: at(30))
        #expect(queue.nextDeadline() == at(32))
    }

    @Test("A red call's deadline runs whatever the screen shows; then it turns grey and stays its own time")
    func redTimeout() {
        var queue: BannerQueue = BannerQueue(maxVisible: 1, greyDuration: 5)
        queue.add(id: "r1", level: .red, duration: nil, deadline: at(10), now: at(0))
        queue.add(id: "r2", level: .red, duration: nil, deadline: at(10), now: at(0))
        queue.setHovered("r1", true, now: at(1))
        #expect(queue.nextDeadline() == at(10))
        #expect(queue.advance(now: at(10)) == [.timedOut("r1"), .timedOut("r2")])
        #expect(queue.banner("r2")?.state == .grey(.timedOut))
        // r1 is hovered, so only r2 would run, but r2 is hidden behind it
        #expect(queue.visible.map(\.id) == ["r1"])
        #expect(queue.nextDeadline() == nil)
        queue.setHovered("r1", false, now: at(11))
        #expect(queue.advance(now: at(16)) == [.expired("r1")])
        #expect(queue.advance(now: at(21)) == [.expired("r2")])
    }

    @Test("A hook gone before the deadline was stopped; at it, it timed out; a closed banner is simply removed")
    func hookGone() {
        var queue: BannerQueue = BannerQueue(maxVisible: 3, greyDuration: nil)
        queue.add(id: "a", level: .red, duration: nil, deadline: at(100), now: at(0))
        queue.add(id: "b", level: .red, duration: nil, deadline: at(100), now: at(0))
        queue.hookGone("a", now: at(20))
        queue.hookGone("b", now: at(99.5))
        #expect(queue.banner("a")?.state == .grey(.hookGone))
        #expect(queue.banner("b")?.state == .grey(.timedOut))
        // With no grey duration, they stay until closed
        #expect(queue.nextDeadline() == nil)
        queue.remove("a", now: at(200))
        queue.hookGone("b", now: at(200))
        #expect(queue.banners.map(\.id) == ["b"])
        // A banner that stays until closed never expires
        queue.add(id: "y", level: .yellow, duration: nil, deadline: nil, now: at(200))
        #expect(queue.advance(now: at(10_000)).isEmpty)
    }
}

@Suite("Banners: layout and text")
struct BannerLayoutTests {
    private let screen: BannerRect = BannerRect(x: 0, y: 0, width: 1000, height: 800)

    @Test("Top corners stack downward, bottom corners upward, with the pending line after the last banner")
    func corners() {
        let top = BannerLayout.frames(heights: [100, 50], width: 300, counterHeight: 24, position: .topRight,
                                      customOrigin: nil, in: screen)
        #expect(top.banners == [BannerRect(x: 688, y: 688, width: 300, height: 100), BannerRect(x: 688, y: 630, width: 300, height: 50)])
        #expect(top.counter == BannerRect(x: 688, y: 598, width: 300, height: 24))
        let bottom = BannerLayout.frames(heights: [100, 50], width: 300, counterHeight: nil, position: .bottomCenter,
                                         customOrigin: nil, in: screen)
        #expect(bottom.banners == [BannerRect(x: 350, y: 12, width: 300, height: 100), BannerRect(x: 350, y: 120, width: 300, height: 50)])
        #expect(bottom.counter == nil)
        let left = BannerLayout.frames(heights: [100], width: 300, counterHeight: nil, position: .topLeft, customOrigin: nil,
                                       in: BannerRect(x: 1000, y: 25, width: 800, height: 600))
        #expect(left.banners == [BannerRect(x: 1012, y: 513, width: 300, height: 100)])
    }

    @Test("A custom origin is the first banner's top-left corner, as a fraction from the top-left")
    func custom() {
        let upper = BannerLayout.frames(heights: [100, 100], width: 300, counterHeight: nil, position: .custom,
                                        customOrigin: Settings.Point(x: 0.1, y: 0.25), in: screen)
        #expect(upper.banners == [BannerRect(x: 100, y: 500, width: 300, height: 100), BannerRect(x: 100, y: 392, width: 300, height: 100)])
        let lower = BannerLayout.frames(heights: [100, 100], width: 300, counterHeight: nil, position: .custom,
                                        customOrigin: Settings.Point(x: 0.9, y: 0.75), in: screen)
        // Kept on screen, growing upward from the first banner
        #expect(lower.banners == [BannerRect(x: 700, y: 100, width: 300, height: 100), BannerRect(x: 700, y: 208, width: 300, height: 100)])
    }

    @Test("A banner placed by hand gives back a custom origin that puts it at the same place")
    func placed() {
        let area: BannerRect = BannerRect(x: 1440, y: 25, width: 1000, height: 800)
        for frame in [BannerRect(x: 1540, y: 525, width: 300, height: 100), BannerRect(x: 2000, y: 60, width: 300, height: 100)] {
            let origin: Settings.Point = BannerLayout.customOrigin(of: frame, in: area)
            let placed = BannerLayout.frames(heights: [100], width: 300, counterHeight: nil, position: .custom, customOrigin: origin, in: area)
            #expect(placed.banners == [frame])
        }
        // Dropped partly off screen: the origin stays within the screen
        #expect(BannerLayout.customOrigin(of: BannerRect(x: 0, y: 900, width: 300, height: 100), in: area) == Settings.Point(x: 0, y: 0))
    }

    @Test("The culprit stays in sight and is found in the one-line text")
    func excerpt() {
        let short = BannerText.excerpt("cd app &&\ngit push origin main", culprit: "git push")
        #expect(short.text == "cd app && ⏎ git push origin main")
        #expect(short.culprit.map { String(short.text[$0]) } == "git push")
        let long: String = String(repeating: "x", count: 60) + " && rm -rf build"
        let cut = BannerText.excerpt(long, culprit: "rm -rf", lead: 5)
        #expect(cut.text == "…x && rm -rf build")
        #expect(cut.culprit.map { String(cut.text[$0]) } == "rm -rf")
        #expect(BannerText.excerpt("python3 train.py", culprit: "train.py:42 rm").culprit == nil)
        #expect(BannerText.excerpt("ls", culprit: nil).text == "ls")
    }

    @Test("The subject and culprit of a call")
    func subject() {
        var entry: JournalEntry = JournalEntry(event: .pre, call: .fileEdit(tool: "Write", path: "/etc/hosts"), level: .orange,
                                               project: nil, context: EventContext())
        #expect(BannerText.subject(of: entry) == "Write /etc/hosts")
        #expect(BannerText.culprit(of: entry) == nil)
        entry.rules = [try! JSONDecoder().decode(LoggedRule.self, from: Data(#"{"rule_id":"y","level":"yellow","culprit":"a"}"#.utf8)),
                       try! JSONDecoder().decode(LoggedRule.self, from: Data(#"{"rule_id":"r","level":"red","culprit":"/etc/hosts"}"#.utf8))]
        #expect(BannerText.culprit(of: entry) == "/etc/hosts")
        entry.level = .yellow
        #expect(BannerText.culprit(of: entry) == "a")
    }
}
