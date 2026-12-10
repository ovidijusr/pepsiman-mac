import CoreGraphics
import PepsiContracts

/// The simulation's desktop: the primary display's full frame (menu bar and Dock included, as
/// the original used the whole desktop rect, taskbar included), with the origin at its top-left
/// and y down. One desktop unit is one point and one sprite pixel.
///
/// AppKit's global space has its origin at the primary display's bottom-left with y up, so the
/// two differ only by a flip about the primary display's height.
public struct DesktopSpace: Sendable, Equatable {
    /// The primary display's frame in AppKit global coordinates.
    public var frame: CGRect

    public init(frame: CGRect) {
        self.frame = frame
    }

    /// The `InputSnapshot.screenBounds` for this desktop. Only its size is used.
    public var bounds: ScreenRect {
        ScreenRect(x: 0, y: 0, width: Double(frame.width), height: Double(frame.height))
    }

    public func desktopPoint(fromAppKit point: CGPoint) -> ScreenPoint {
        ScreenPoint(x: Double(point.x - frame.minX), y: Double(frame.maxY - point.y))
    }

    public func appKitPoint(fromDesktop point: ScreenPoint) -> CGPoint {
        CGPoint(x: frame.minX + CGFloat(point.x), y: frame.maxY - CGFloat(point.y))
    }

    /// The AppKit rect of a sprite whose top-left is `origin` (desktop space), nudged only as far
    /// as needed to keep `keepVisible` points of it on the desktop on each axis.
    ///
    /// Behavior already keeps the feet on the desktop. This guards against the window ever
    /// leaving every screen, where it would stop being visible, so occlusion gating would pause
    /// the ticks that could bring it back.
    public func spriteFrame(origin: ScreenPoint, size: CGSize, keepVisible: CGFloat = 8) -> CGRect {
        let topLeft = appKitPoint(fromDesktop: origin)
        var rect = CGRect(x: topLeft.x, y: topLeft.y - size.height, width: size.width, height: size.height)
        let keepX = min(keepVisible, size.width), keepY = min(keepVisible, size.height)
        rect.origin.x = min(max(rect.minX, frame.minX - size.width + keepX), frame.maxX - keepX)
        rect.origin.y = min(max(rect.minY, frame.minY - size.height + keepY), frame.maxY - keepY)
        return rect
    }
}
