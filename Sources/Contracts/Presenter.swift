import Foundation

/// Presentation boundary between core simulation/rendering and the AppKit `NSPanel`/`IOSurface` shell.
public protocol Presenter: AnyObject {
    func present(_ buffer: FrameBuffer8, anchor: ScreenPoint)
    func setMode(_ mode: AppMode)
}
