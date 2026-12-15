import Foundation

/// The banners waiting, shown or turned grey (SPEC 7.3 and 7.4). Time is passed in by the caller, so the rules can
/// be tested. Red calls waiting for an answer come first, then everything else in order of arrival; the first
/// `maxVisible` are visible. A banner's time only runs while it is visible and not hovered, so none is ever skipped.
/// A waiting red call is the exception: its deadline is the hook's, whatever the screen shows.
public struct BannerQueue: Sendable {
    public struct Banner: Sendable, Equatable, Identifiable {
        public let id: String
        public let level: Level
        public fileprivate(set) var state: State
        /// Time left on screen; nil to stay until closed. Unused while a red call waits.
        public fileprivate(set) var remaining: TimeInterval?
        fileprivate var runningSince: Date?
        fileprivate let order: Int

        public var isWaiting: Bool {
            if case .waiting = state { return true }
            return false
        }
    }

    public enum State: Sendable, Equatable {
        /// A red call blocked until `deadline`, when the hook gives up and Claude Code asks in the terminal.
        case waiting(deadline: Date)
        case informing
        /// A red call no longer waiting for the app.
        case grey(GreyReason)
    }

    public enum GreyReason: Sendable, Equatable {
        /// The blocking timeout passed: the terminal asks.
        case timedOut
        /// The hook went away first, as when Claude Code is interrupted.
        case hookGone
    }

    public enum Event: Sendable, Equatable {
        /// Gone by itself, without being closed: unseen, for the badge.
        case expired(String)
        /// A red call's time ran out and its banner turned grey.
        case timedOut(String)
    }

    public private(set) var maxVisible: Int
    /// How long a grey banner stays once visible; nil until closed.
    public var greyDuration: TimeInterval?
    /// In display order.
    public private(set) var banners: [Banner] = []
    private var hovered: Set<String> = []
    private var nextOrder: Int = 0

    public init(maxVisible: Int, greyDuration: TimeInterval?) {
        self.maxVisible = max(maxVisible, 1)
        self.greyDuration = greyDuration
    }

    public var visible: ArraySlice<Banner> { banners.prefix(maxVisible) }
    /// The banners waiting for a place: the "+3 pending" line.
    public var hiddenCount: Int { max(banners.count - maxVisible, 0) }

    public func banner(_ id: String) -> Banner? {
        banners.first { $0.id == id }
    }

    /// A new banner. `deadline` makes it a red call waiting for an answer; otherwise it shows for `duration`
    /// (nil: until closed).
    public mutating func add(id: String, level: Level, duration: TimeInterval?, deadline: Date?, now: Date) {
        guard banner(id) == nil else { return }
        settle(now)
        let state: State = deadline.map { .waiting(deadline: $0) } ?? .informing
        banners.append(Banner(id: id, level: level, state: state, remaining: deadline == nil ? duration : nil,
                              runningSince: nil, order: nextOrder))
        nextOrder += 1
        arrange(now)
    }

    /// A banner closed or answered: seen.
    public mutating func remove(_ id: String, now: Date) {
        settle(now)
        banners.removeAll { $0.id == id }
        hovered.remove(id)
        arrange(now)
    }

    /// The hook of a waiting red call went away. At the deadline, that is the timeout; before, it was stopped.
    public mutating func hookGone(_ id: String, now: Date) {
        settle(now)
        guard let index = banners.firstIndex(where: { $0.id == id }), case .waiting(let deadline) = banners[index].state else { return }
        banners[index].state = .grey(now >= deadline.addingTimeInterval(-1) ? .timedOut : .hookGone)
        banners[index].remaining = greyDuration
        arrange(now)
    }

    public mutating func setHovered(_ id: String, _ isHovered: Bool, now: Date) {
        settle(now)
        if isHovered { hovered.insert(id) } else { hovered.remove(id) }
        arrange(now)
    }

    public mutating func setMaxVisible(_ count: Int, now: Date) {
        settle(now)
        maxVisible = max(count, 1)
        arrange(now)
    }

    /// Applies the time passed: waiting red calls past their deadline turn grey, banners whose time is up go.
    public mutating func advance(now: Date) -> [Event] {
        settle(now)
        var events: [Event] = []
        for index in banners.indices {
            if case .waiting(let deadline) = banners[index].state, deadline <= now {
                banners[index].state = .grey(.timedOut)
                banners[index].remaining = greyDuration
                events.append(.timedOut(banners[index].id))
            }
        }
        let gone: [String] = banners.filter { !$0.isWaiting && ($0.remaining.map { $0 <= 0.001 } ?? false) }.map(\.id)
        banners.removeAll { gone.contains($0.id) }
        hovered.subtract(gone)
        events += gone.map(Event.expired)
        arrange(now)
        return events
    }

    /// When `advance` next has something to do, or nil when nothing will happen by itself.
    public func nextDeadline() -> Date? {
        banners.compactMap { banner -> Date? in
            if case .waiting(let deadline) = banner.state { return deadline }
            guard let since = banner.runningSince, let remaining = banner.remaining else { return nil }
            return since.addingTimeInterval(remaining)
        }.min()
    }

    /// Takes the time passed off the running banners.
    private mutating func settle(_ now: Date) {
        for index in banners.indices {
            guard let since = banners[index].runningSince, let remaining = banners[index].remaining else { continue }
            banners[index].remaining = max(0, remaining - max(0, now.timeIntervalSince(since)))
            banners[index].runningSince = now
        }
    }

    /// Sorts, then starts or stops each banner's time by whether it is visible and not hovered.
    private mutating func arrange(_ now: Date) {
        banners.sort { ($0.isWaiting ? 0 : 1, $0.order) < ($1.isWaiting ? 0 : 1, $1.order) }
        for index in banners.indices {
            let runs: Bool = index < maxVisible && !hovered.contains(banners[index].id) && !banners[index].isWaiting
                && banners[index].remaining != nil
            banners[index].runningSince = runs ? (banners[index].runningSince ?? now) : nil
        }
    }
}
