import AppKit
import PepsiContracts

/// One entry of the Actions submenu; choosing it is equivalent to pressing `hotkey`.
public struct StatusAction: Sendable, Equatable {
    public let title: String
    public let hotkey: Character

    public init(title: String, hotkey: Character) {
        self.title = title
        self.hotkey = hotkey
    }
}

/// Menu bar item: left-click activates the mascot, right-click (or Ctrl-click) opens the menu.
@MainActor
public final class StatusBarController: NSObject {
    /// The tray menu's five sizes, largest first (`specs/behavior.md` §10.3).
    public static let sizeSteps = 1...5
    public static let sizeTitles = [
        5: "Largest (Ctrl+L)", 4: "Large", 3: "Medium", 2: "Small", 1: "Smallest (Ctrl+S)",
    ]

    public var onActivate: (() -> Void)?
    public var onSelectMode: ((AppMode) -> Void)?
    public var onSelectAction: ((Character) -> Void)?
    public var onSelectSize: ((Int) -> Void)?
    public var onToggleMenuPalette: (() -> Void)?
    public var onQuit: (() -> Void)?

    public var actions: [StatusAction] = []
    public var sizeStep = 5
    public var isMenuPaletteVisible = true
    public var mode: AppMode = .active { didSet { updateIcon() } }
    /// Replaceable with original artwork; `inactiveIcon` should be a template image.
    public var activeIcon: NSImage { didSet { updateIcon() } }
    public var inactiveIcon: NSImage { didSet { updateIcon() } }

    private let item: NSStatusItem

    public override init() {
        activeIcon = Self.makeIcon(template: false)
        inactiveIcon = Self.makeIcon(template: true)
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        super.init()
        item.button?.target = self
        item.button?.action = #selector(clicked)
        item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        item.button?.setAccessibilityLabel("Pepsiman")
        updateIcon()
    }

    public func remove() {
        NSStatusBar.system.removeStatusItem(item)
    }

    private func updateIcon() {
        item.button?.image = mode == .active ? activeIcon : inactiveIcon
    }

    @objc private func clicked() {
        let event = NSApp.currentEvent
        if event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true {
            // Attach the menu only for this click so left-click keeps its own action.
            item.menu = makeMenu()
            item.button?.performClick(nil)
            item.menu = nil
        } else {
            onActivate?()
        }
    }

    private func makeMenu() -> NSMenu {
        let menu = NSMenu()
        let active = makeItem("Active", #selector(chooseActive))
        active.state = mode == .active ? .on : .off
        menu.addItem(active)
        let inactive = makeItem("Inactive", #selector(chooseInactive))
        inactive.state = mode == .inactive ? .on : .off
        menu.addItem(inactive)
        menu.addItem(.separator())

        let actionMenu = NSMenu()
        for action in actions {
            let entry = makeItem(action.title, #selector(chooseAction(_:)))
            entry.representedObject = String(action.hotkey)
            actionMenu.addItem(entry)
        }
        let actionsItem = NSMenuItem(title: "Actions", action: nil, keyEquivalent: "")
        actionsItem.submenu = actionMenu
        actionsItem.isEnabled = !actions.isEmpty
        menu.autoenablesItems = false
        menu.addItem(actionsItem)

        let sizeMenu = NSMenu()
        for step in Self.sizeSteps.reversed() {
            let entry = makeItem(Self.sizeTitles[step] ?? "Size \(step)", #selector(chooseSize(_:)))
            entry.tag = step
            entry.state = step == sizeStep ? .on : .off
            sizeMenu.addItem(entry)
        }
        let sizeItem = NSMenuItem(title: "Size", action: nil, keyEquivalent: "")
        sizeItem.submenu = sizeMenu
        menu.addItem(sizeItem)

        menu.addItem(.separator())
        let paletteItem = makeItem("Show Menu Buttons", #selector(chooseTogglePalette))
        paletteItem.state = isMenuPaletteVisible ? .on : .off
        menu.addItem(paletteItem)

        menu.addItem(.separator())
        menu.addItem(makeItem("Quit (Ctrl+Q)", #selector(chooseQuit)))
        return menu
    }

    private func makeItem(_ title: String, _ action: Selector) -> NSMenuItem {
        let entry = NSMenuItem(title: title, action: action, keyEquivalent: "")
        entry.target = self
        return entry
    }

    @objc private func chooseActive() { onSelectMode?(.active) }
    @objc private func chooseInactive() { onSelectMode?(.inactive) }
    @objc private func chooseSize(_ sender: NSMenuItem) { onSelectSize?(sender.tag) }
    @objc private func chooseTogglePalette() { onToggleMenuPalette?() }
    @objc private func chooseQuit() { onQuit?() }
    @objc private func chooseAction(_ sender: NSMenuItem) {
        if let key = (sender.representedObject as? String)?.first { onSelectAction?(key) }
    }

    /// Loads a Windows `.ico` for the menu bar at 18 pt. A template image takes the menu bar's
    /// colour; the active icon keeps its own colours. Returns nil if the file cannot be read.
    public static func loadIcon(_ url: URL?, template: Bool) -> NSImage? {
        guard let url, let image = NSImage(contentsOf: url), image.isValid else { return nil }
        image.size = NSSize(width: 18, height: 18)
        image.isTemplate = template
        return image
    }

    /// A small drawn globe, so the shell needs no bundled artwork.
    private static func makeIcon(template: Bool) -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { rect in
            let circle = NSBezierPath(ovalIn: rect.insetBy(dx: 2, dy: 2))
            let wave = NSBezierPath()
            wave.move(to: NSPoint(x: 0, y: 7))
            wave.curve(to: NSPoint(x: 18, y: 12),
                       controlPoint1: NSPoint(x: 7, y: 13), controlPoint2: NSPoint(x: 11, y: 6))
            if template {
                NSColor.black.set()
                circle.lineWidth = 1.5
                circle.stroke()
                circle.addClip()
                wave.lineWidth = 1.5
                wave.stroke()
            } else {
                circle.addClip()
                NSColor.systemBlue.setFill()
                rect.fill()
                let top = wave.copy() as! NSBezierPath
                top.line(to: NSPoint(x: 18, y: 18))
                top.line(to: NSPoint(x: 0, y: 18))
                top.close()
                NSColor.systemRed.setFill()
                top.fill()
                NSColor.white.setStroke()
                wave.lineWidth = 2
                wave.stroke()
            }
            return true
        }
        image.isTemplate = template
        return image
    }
}
