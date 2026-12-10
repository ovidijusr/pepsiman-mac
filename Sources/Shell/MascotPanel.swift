import AppKit
import PepsiContracts

/// Input events raised by the mascot window. The shell reads positions from `NSEvent.mouseLocation`.
@MainActor
public protocol MascotPanelInputDelegate: AnyObject {
    /// A typed character with no Command, Control or Option (Shift allowed), case preserved.
    func mascotPanel(_ panel: MascotPanel, didPressKey key: Character)
    /// `+maxSizeDelta` for Ctrl+L (largest), `-maxSizeDelta` for Ctrl+S (smallest).
    func mascotPanel(_ panel: MascotPanel, didRequestSizeDelta delta: Int)
    /// Ctrl+Q (the original's accelerator) or Cmd+Q.
    func mascotPanelDidRequestQuit(_ panel: MascotPanel)
    func mascotPanelDidBeginDrag(_ panel: MascotPanel)
    func mascotPanelDidDrag(_ panel: MascotPanel)
    func mascotPanelDidEndDrag(_ panel: MascotPanel)
}

/// Borderless transparent panel sized to the current frame plus `margin` on every side.
public final class MascotPanel: NSPanel {
    public static let margin: CGFloat = 4
    /// Large enough to reach either end of the five size steps from anywhere.
    public static let maxSizeDelta = 5

    public weak var inputDelegate: MascotPanelInputDelegate?
    public private(set) var isDragging = false

    public init(contentSize: NSSize) {
        super.init(
            contentRect: NSRect(origin: .zero, size: contentSize),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        acceptsMouseMovedEvents = true
    }

    public override var canBecomeKey: Bool { true }
    public override var canBecomeMain: Bool { false }

    /// The mascot may walk partly off screen; never let AppKit push it back.
    public override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }

    public func apply(mode: AppMode) {
        switch mode {
        case .active:
            level = .floating
            collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        case .inactive:
            isDragging = false
            level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 1)
            collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
            ignoresMouseEvents = true
        }
    }

    /// Moves (and, only if the size changed, resizes) the window so that the frame buffer
    /// covers `contentFrame` (AppKit global coordinates); the margin lies outside it.
    public func place(contentFrame: NSRect) {
        let target = contentFrame.insetBy(dx: -Self.margin, dy: -Self.margin).integral
        if frame.size != target.size {
            setFrame(target, display: false)
        } else if frame.origin != target.origin {
            setFrameOrigin(target.origin)
        }
    }

    // MARK: Keyboard (delivered only while key, so no Input Monitoring permission is needed)

    public override func keyDown(with event: NSEvent) {
        let modifiers = event.modifierFlags.intersection([.command, .control, .option])
        let key = event.charactersIgnoringModifiers?.lowercased().first
        switch (modifiers, key) {
        case (.control, "l"):
            inputDelegate?.mascotPanel(self, didRequestSizeDelta: Self.maxSizeDelta)
        case (.control, "s"):
            inputDelegate?.mascotPanel(self, didRequestSizeDelta: -Self.maxSizeDelta)
        case (.control, "q"), (.command, "q"):
            inputDelegate?.mascotPanelDidRequestQuit(self)
        case ([], _):
            // Accelerators repeat on Windows, but a held key spamming pusyu.wav is no fun.
            if !event.isARepeat, let character = event.characters?.first {
                inputDelegate?.mascotPanel(self, didPressKey: character)
            }
        default:
            super.keyDown(with: event)
        }
    }

    // MARK: Drag

    public override func mouseDown(with event: NSEvent) {
        NSApp.activate()
        makeKey()
        isDragging = true
        inputDelegate?.mascotPanelDidBeginDrag(self)
    }

    public override func mouseDragged(with event: NSEvent) {
        guard isDragging else { return }
        inputDelegate?.mascotPanelDidDrag(self)
    }

    public override func mouseUp(with event: NSEvent) {
        guard isDragging else { return }
        isDragging = false
        inputDelegate?.mascotPanelDidEndDrag(self)
    }
}
