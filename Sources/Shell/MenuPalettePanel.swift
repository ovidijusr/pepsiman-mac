import AppKit
import PepsiContracts

/// The original 1998 floating 6×2 bitmap-button palette (`MenuDialog`, resource 262, `specs/behavior.md` §10.4).
@MainActor
public final class MenuPalettePanel: NSPanel, NSWindowDelegate {
    public var onTrick: ((Character) -> Void)?
    public var onSelectSize: ((Int) -> Void)?
    public var onQuit: (() -> Void)?
    public var onVisibilityChange: ((Bool) -> Void)?

    public var sizeStep: Int = 5 {
        didSet { updateSizeButtonFaces() }
    }

    private struct ButtonSpec {
        let index: Int          // 1...12
        let tooltip: String
        let action: ButtonAction
    }

    private enum ButtonAction {
        case trick(Character)
        case size(Int)
        case quit
    }

    private static let specs: [ButtonSpec] = [
        ButtonSpec(index: 1,  tooltip: "Shuwaa! (S)",            action: .trick("s")),
        ButtonSpec(index: 2,  tooltip: "Backflip (T)",           action: .trick("t")),
        ButtonSpec(index: 3,  tooltip: "Snowboard (B)",          action: .trick("b")),
        ButtonSpec(index: 4,  tooltip: "Training 1 (H)",         action: .trick("h")),
        ButtonSpec(index: 5,  tooltip: "Training 2 (K)",         action: .trick("k")),
        ButtonSpec(index: 6,  tooltip: "Training 3 (W)",         action: .trick("w")),
        ButtonSpec(index: 7,  tooltip: "Vending machine 1 (M)",  action: .trick("m")),
        ButtonSpec(index: 8,  tooltip: "Vending machine 2 (V)",  action: .trick("v")),
        ButtonSpec(index: 9,  tooltip: "Turn into a can (C)",    action: .trick("c")),
        ButtonSpec(index: 10, tooltip: "Largest size (Ctrl+L)",  action: .size(5)),
        ButtonSpec(index: 11, tooltip: "Smallest size (Ctrl+S)", action: .size(1)),
        ButtonSpec(index: 12, tooltip: "Quit (Ctrl+Q)",          action: .quit),
    ]

    private let buttonSize: CGFloat = 36
    private var buttons: [NSButton] = []
    private var imagesUp: [Int: NSImage] = [:]
    private var imagesDown: [Int: NSImage] = [:]

    public init(menuDirectory: URL?) {
        let cols = 6
        let rows = 2
        let size = NSSize(width: CGFloat(cols) * 36, height: CGFloat(rows) * 36)
        super.init(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .utilityWindow],
            backing: .buffered,
            defer: false
        )
        title = "Pepsiman New Blue Model"
        level = .floating
        isFloatingPanel = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        delegate = self

        loadBitmaps(from: menuDirectory)
        buildGrid(cols: cols, rows: rows)
        positionNearTopLeft()
        updateSizeButtonFaces()
    }

    public override var canBecomeKey: Bool { true }

    public override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection([.control, .command, .option, .shift])
        let lower = event.charactersIgnoringModifiers?.lowercased() ?? ""

        if (flags == .control || flags == .command), lower == "q" {
            onQuit?()
            return
        }
        if flags == .control {
            if lower == "l" { onSelectSize?(5); return }
            if lower == "s" || lower == "m" { onSelectSize?(1); return }
        }
        if flags.isEmpty, let ch = lower.first, ShellController.trickKeys.contains(ch) {
            onTrick?(ch)
            return
        }
        super.keyDown(with: event)
    }

    public func windowWillClose(_ notification: Notification) {
        onVisibilityChange?(false)
    }

    private func loadBitmaps(from dir: URL?) {
        guard let dir else { return }
        for i in 1...12 {
            if let up = loadPixelArtImage(dir.appendingPathComponent("T\(i)U.bmp")) {
                imagesUp[i] = up
            }
            if let down = loadPixelArtImage(dir.appendingPathComponent("T\(i)D.bmp")) {
                imagesDown[i] = down
            }
        }
    }

    private func loadPixelArtImage(_ url: URL) -> NSImage? {
        guard let img = NSImage(contentsOf: url) else { return nil }
        img.size = NSSize(width: buttonSize, height: buttonSize)
        return img
    }

    private func buildGrid(cols: Int, rows: Int) {
        let container = NSView(frame: NSRect(
            x: 0, y: 0,
            width: CGFloat(cols) * buttonSize,
            height: CGFloat(rows) * buttonSize
        ))

        for (idx, spec) in Self.specs.enumerated() {
            let col = idx % cols
            let row = idx / cols // 0 = top row, 1 = bottom row
            let y = CGFloat(rows - 1 - row) * buttonSize
            let frame = NSRect(x: CGFloat(col) * buttonSize, y: y, width: buttonSize, height: buttonSize)

            let btn = NSButton(frame: frame)
            btn.tag = idx
            btn.target = self
            btn.action = #selector(buttonPressed(_:))
            btn.toolTip = spec.tooltip
            btn.setButtonType(.momentaryChange)
            btn.isBordered = false
            btn.imageScaling = .scaleProportionallyUpOrDown
            btn.image = imagesUp[spec.index]
            btn.alternateImage = imagesDown[spec.index] ?? imagesUp[spec.index]
            if btn.image == nil {
                btn.isBordered = true
                btn.bezelStyle = .smallSquare
                btn.title = "T\(spec.index)"
            }
            btn.wantsLayer = true
            btn.layer?.magnificationFilter = .nearest
            container.addSubview(btn)
            buttons.append(btn)
        }

        contentView = container
    }

    private func positionNearTopLeft() {
        let screen = NSScreen.screens.first?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        let origin = NSPoint(x: screen.minX + 24, y: screen.maxY - frame.height - 24)
        setFrameOrigin(origin)
    }

    /// `specs/behavior.md` §10.4: T10 shows pressed face at scale 2.5 (step 5);
    /// T11 shows pressed face at scale 1.4 (step 1); both unpressed at intermediate steps.
    private func updateSizeButtonFaces() {
        guard buttons.count == 12 else { return }
        let t10 = buttons[9]
        let t11 = buttons[10]
        if let u10 = imagesUp[10], let d10 = imagesDown[10] {
            t10.image = (sizeStep == 5) ? d10 : u10
            t10.alternateImage = (sizeStep == 5) ? u10 : d10
        }
        if let u11 = imagesUp[11], let d11 = imagesDown[11] {
            t11.image = (sizeStep == 1) ? d11 : u11
            t11.alternateImage = (sizeStep == 1) ? u11 : d11
        }
    }

    @objc private func buttonPressed(_ sender: NSButton) {
        let idx = sender.tag
        guard idx >= 0, idx < Self.specs.count else { return }
        switch Self.specs[idx].action {
        case .trick(let ch):
            onTrick?(ch)
        case .size(let step):
            onSelectSize?(step)
        case .quit:
            onQuit?()
        }
    }
}
