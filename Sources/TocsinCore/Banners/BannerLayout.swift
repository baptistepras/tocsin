import Foundation

/// A rectangle in screen points, y upward. Kept here rather than `CGRect`, so the core needs no CoreGraphics.
public struct BannerRect: Sendable, Equatable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public var minX: Double { x }
    public var maxX: Double { x + width }
    public var midX: Double { x + width / 2 }
    public var minY: Double { y }
    public var maxY: Double { y + height }
}

/// Where banners go on a screen (SPEC 7.3 and 10.2), in AppKit's coordinates: origin at the bottom left, y upward.
public enum BannerLayout {
    public static let margin: Double = 12
    public static let spacing: Double = 8

    /// The frames of the visible banners, first one nearest the chosen corner, and of the "+N pending" line after
    /// them. Stacks grow downward from the top of the screen and upward from the bottom. A custom origin is the
    /// first banner's top-left corner, as a fraction of `area` from its top-left; the stack grows downward in the
    /// upper half and upward in the lower half.
    public static func frames(heights: [Double], width: Double, counterHeight: Double?, position: BannerSettings.Position,
                              customOrigin: Settings.Point?, in area: BannerRect) -> (banners: [BannerRect], counter: BannerRect?) {
        let width: Double = min(width, area.width - 2 * margin)
        let x: Double
        var downward: Bool
        var edge: Double
        switch position {
        case .topLeft, .bottomLeft: x = area.minX + margin
        case .topCenter, .bottomCenter: x = area.midX - width / 2
        case .topRight, .bottomRight: x = area.maxX - margin - width
        case .custom:
            let fraction: Double = min(max(customOrigin?.x ?? 1, 0), 1)
            x = min(max(area.minX + fraction * area.width, area.minX), area.maxX - width)
        }
        switch position {
        case .topLeft, .topCenter, .topRight:
            downward = true
            edge = area.maxY - margin
        case .bottomLeft, .bottomCenter, .bottomRight:
            downward = false
            edge = area.minY + margin
        case .custom:
            let fraction: Double = min(max(customOrigin?.y ?? 0, 0), 1)
            downward = fraction <= 0.5
            let top: Double = area.maxY - fraction * area.height
            edge = downward ? top : top - (heights.first ?? 0)
        }
        var frames: [BannerRect] = []
        for height in heights {
            if downward {
                frames.append(BannerRect(x: x, y: edge - height, width: width, height: height))
                edge -= height + spacing
            } else {
                frames.append(BannerRect(x: x, y: edge, width: width, height: height))
                edge += height + spacing
            }
        }
        let counter: BannerRect? = counterHeight.map { height in
            BannerRect(x: x, y: downward ? edge - height : edge, width: width, height: height)
        }
        return (frames, counter)
    }

    /// The custom origin that puts the first banner's top-left corner where `frame` has it, as `frames` reads it back.
    public static func customOrigin(of frame: BannerRect, in area: BannerRect) -> Settings.Point {
        let x: Double = area.width > 0 ? (frame.minX - area.minX) / area.width : 0
        let y: Double = area.height > 0 ? (area.maxY - frame.maxY) / area.height : 0
        return Settings.Point(x: min(max(x, 0), 1), y: min(max(y, 0), 1))
    }
}
