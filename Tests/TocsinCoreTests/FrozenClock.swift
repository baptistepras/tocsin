@testable import TocsinCore

/// A clock that never moves, so the script inspection time budget never runs out however slow a debug build is.
struct FrozenClock: InspectionClock {
    func nanoseconds() -> UInt64 {
        0
    }
}
