import AppKit
import PepsiContracts

/// Owns the mascot window, input, timing and menu bar item.
///
/// Usage: create on the main thread, set `onTick`, call `start()`. Each tick delivers an
/// `InputSnapshot`; answer it by calling `present(_:anchor:)` when the sprite changed, and
/// keep `characterPosition` current so that a drag grabs the character where it is.
///
/// Every `ScreenPoint` crossing this boundary is in `DesktopSpace`: the primary display's
/// full frame, origin top-left, y down. AppKit's y-up space stays inside the shell.
@MainActor
public final class ShellController: NSObject, Presenter, MascotPanelInputDelegate {
    private enum PauseReason: Hashable { case occluded, screensAsleep, sessionInactive }

    private enum KeyEvent {
        /// A trick command (0x8008…0x8010): menu item or plain accelerator key.
        case command(Character)
        /// A WM_CHAR that is not an accelerator.
        case character(UInt8)
    }

    /// The plain accelerators S T B H K W M V C (`specs/behavior.md` §8.2). Exact modifier
    /// state, so Shift+S is an ordinary character.
    public static let trickKeys: Set<Character> = ["s", "t", "b", "h", "k", "w", "m", "v", "c"]
    /// The original's steady tick rate at zero work time: one tick per 60/1.75 ms (29.17 Hz).
    public static let originalTickRate = 1.75 / 0.060

    public var onTick: ((InputSnapshot) -> Void)?
    public var onModeChange: ((AppMode) -> Void)?
    /// Ctrl+Q, Cmd+Q or the Quit menu item. Defaults to `NSApp.terminate`.
    public var onQuit: (() -> Void)?

    public let soundPlayer = SoundPlayer()
    public private(set) var statusBar: StatusBarController?
    public private(set) var mode: AppMode = .active
    /// Top-left of the last presented sprite, desktop space.
    public private(set) var anchor = ScreenPoint(x: 0, y: 0)
    /// The character's position (Behavior's x/y), desktop space. Drags are relative to it.
    public var characterPosition = ScreenPoint(x: 0, y: 0)
    public private(set) var desktop = ShellController.currentDesktop()

    /// Simulation ticks per second.
    public var tickRate: Double = ShellController.originalTickRate { didSet { applyFrameRate() } }
    /// `tickRate`, halved in Low Power Mode or under serious thermal pressure.
    public var effectiveTickRate: Double {
        let info = ProcessInfo.processInfo
        let throttled = info.isLowPowerModeEnabled
            || info.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue
        return max(1, throttled ? tickRate / 2 : tickRate)
    }

    /// Current size step 1...5; set this after applying a size change so the menu stays in sync.
    public var sizeStep = 5 {
        didSet {
            statusBar?.sizeStep = sizeStep
            menuPalette?.sizeStep = sizeStep
        }
    }
    public var actions: [StatusAction] = [] { didSet { statusBar?.actions = actions } }
    /// Directory containing original `T1U.bmp`…`T12D.bmp` floating menu button artwork.
    public var menuButtonsDirectory: URL?
    public var showMenuPaletteOnStart: Bool = true
    public var onMenuPaletteVisibilityChange: ((Bool) -> Void)?
    /// Artwork for the menu bar item; nil keeps the drawn fallback.
    public var statusIcons: (active: NSImage?, inactive: NSImage?) = (nil, nil) {
        didSet { applyStatusIcons() }
    }
    public var pointsPerPixel: CGFloat = 1
    /// The last presented buffer's size in pixels.
    private var spriteSize = CGSize(width: 64, height: 64)

    private let panel: MascotPanel
    private var menuPalette: MenuPalettePanel?
    private let canvas: IOSurfaceCanvasView
    private var displayLink: CADisplayLink?
    private var monitors: [Any] = []
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    private var pauseReasons: Set<PauseReason> = []
    private var isRunning = false

    private var tick: UInt64 = 0
    private var lastTimestamp: CFTimeInterval?
    private var accumulated: CFTimeInterval = 0
    private var pendingKeys: [KeyEvent] = []
    private var pendingSizeDelta = 0
    /// WM_LBUTTONDOWN's `grab = cursor − (trunc(x), trunc(y))`.
    private var grab: (x: Int, y: Int)?
    private var dragPosition: ScreenPoint?
    private var sawDrag = false

    public override init() {
        let size = NSSize(width: 64, height: 64)
        panel = MascotPanel(contentSize: size)
        canvas = IOSurfaceCanvasView(frame: NSRect(origin: .zero, size: size))
        super.init()
        panel.contentView = canvas
        panel.inputDelegate = self
    }

    /// The primary display, which owns the global coordinate origin.
    public static func currentDesktop() -> DesktopSpace {
        DesktopSpace(frame: NSScreen.screens.first?.frame ?? CGRect(x: 0, y: 0, width: 1024, height: 768))
    }

    /// Milliseconds on a monotonic clock that keeps counting through sleep, like the
    /// wall-clock stamp the Rest behaviour reads.
    public static func monotonicMilliseconds() -> UInt64 {
        clock_gettime_nsec_np(CLOCK_MONOTONIC) / 1_000_000
    }

    // MARK: Lifecycle

    public func start() {
        guard !isRunning else { return }
        isRunning = true
        installStatusBar()
        installMenuPalette()
        installObservers()
        // The view's display link only fires while its window is on screen (and the display is
        // awake), so start where the character stands, clear of the menu bar.
        desktop = Self.currentDesktop()
        anchor = ScreenPoint(
            x: characterPosition.x - spriteSize.width / 2, y: characterPosition.y - spriteSize.height)
        moveSprite()
        panel.ignoresMouseEvents = true
        applyMode()
        updateDisplayLink()
    }

    public func stop() {
        isRunning = false
        updateDisplayLink()
        removeMonitors()
        for (center, token) in observers { center.removeObserver(token) }
        observers.removeAll()
        statusBar?.remove()
        statusBar = nil
        soundPlayer.stop()
        menuPalette?.orderOut(nil)
        menuPalette = nil
        panel.orderOut(nil)
    }

    /// Activates the app and brings the mascot forward.
    public func activate() {
        setMode(.active)
        NSApp.activate()
        panel.makeKeyAndOrderFront(nil)
    }

    // MARK: Presenter (main thread only)

    /// `anchor` is the sprite's top-left in desktop space (`CroppedSprite.screenOrigin`).
    public nonisolated func present(_ buffer: FrameBuffer8, anchor: ScreenPoint) {
        MainActor.assumeIsolated {
            self.anchor = anchor
            canvas.present(buffer, pointsPerPixel: pointsPerPixel)
            spriteSize = CGSize(width: buffer.width, height: buffer.height)
            moveSprite()
        }
    }

    /// Moves the last presented sprite without redrawing it.
    public func move(anchor: ScreenPoint) {
        self.anchor = anchor
        moveSprite()
    }

    private func moveSprite() {
        let size = CGSize(width: spriteSize.width * pointsPerPixel, height: spriteSize.height * pointsPerPixel)
        panel.place(contentFrame: desktop.spriteFrame(origin: anchor, size: size))
        // The mascot can animate under a motionless cursor.
        refreshClickThrough()
    }

    public nonisolated func setMode(_ mode: AppMode) {
        MainActor.assumeIsolated {
            guard self.mode != mode else { return }
            self.mode = mode
            applyMode()
            onModeChange?(mode)
        }
    }

    private func applyMode() {
        panel.apply(mode: mode)
        statusBar?.mode = mode
        switch mode {
        case .active:
            installMonitors()
            refreshClickThrough()
        case .inactive:
            removeMonitors()
            pendingKeys.removeAll()
            endDrag()
        }
        if isRunning { panel.orderFrontRegardless() }
    }

    // MARK: Mouse monitors (Active mode only)

    private func installMonitors() {
        guard isRunning, monitors.isEmpty else { return }
        let mask: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged]
        if let global = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshClickThrough() }
        }) {
            monitors.append(global)
        }
        if let local = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { [weak self] event in
            MainActor.assumeIsolated { self?.refreshClickThrough() }
            return event
        }) {
            monitors.append(local)
        }
    }

    private func removeMonitors() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors.removeAll()
    }

    private func refreshClickThrough() {
        guard mode == .active, !panel.isDragging else { return }
        canvas.updateClickThrough(panel: panel, cursor: NSEvent.mouseLocation)
    }

    // MARK: Timing

    private func updateDisplayLink() {
        let shouldRun = isRunning && pauseReasons.isEmpty
        if shouldRun, displayLink == nil {
            let link = canvas.displayLink(target: self, selector: #selector(step(_:)))
            displayLink = link
            lastTimestamp = nil
            accumulated = 0
            applyFrameRate()
            link.add(to: .main, forMode: .common)
        } else if !shouldRun {
            displayLink?.invalidate()
            displayLink = nil
        }
    }

    private func applyFrameRate() {
        let rate = Float(effectiveTickRate)
        displayLink?.preferredFrameRateRange = CAFrameRateRange(
            minimum: rate, maximum: max(rate, 60), preferred: rate
        )
    }

    /// The display may only offer divisors of its refresh rate, so ticks are paced by elapsed time.
    @objc private func step(_ link: CADisplayLink) {
        let period = 1 / effectiveTickRate
        accumulated += lastTimestamp.map { link.timestamp - $0 } ?? period
        lastTimestamp = link.timestamp
        guard accumulated >= period - 0.002 else { return }
        // Never burst to catch up after a stall.
        accumulated = min(accumulated - period, period)
        tick += 1
        onTick?(makeSnapshot())
    }

    private func makeSnapshot() -> InputSnapshot {
        desktop = Self.currentDesktop()
        var command: Character?
        var character: UInt8?
        if !pendingKeys.isEmpty {
            switch pendingKeys.removeFirst() {
            case .command(let key): command = key
            case .character(let byte): character = byte
            }
        }
        let snapshot = InputSnapshot(
            tick: tick,
            nowMs: Self.monotonicMilliseconds(),
            mode: mode,
            cursor: mode == .active ? desktop.desktopPoint(fromAppKit: NSEvent.mouseLocation) : nil,
            // `sawDrag` keeps a press and release between two ticks from being lost.
            isDragging: panel.isDragging || sawDrag,
            dragPosition: dragPosition,
            lastKeyByte: character,
            trickCommand: command,
            requestedSizeDelta: pendingSizeDelta,
            screenBounds: desktop.bounds
        )
        sawDrag = false
        if !panel.isDragging { dragPosition = nil }
        pendingSizeDelta = 0
        return snapshot
    }

    // MARK: Observers

    private func installObservers() {
        let workspace = NSWorkspace.shared.notificationCenter
        let center = NotificationCenter.default

        observe(workspace, NSWorkspace.didActivateApplicationNotification) { shell, note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            guard let app else { return }
            shell.setMode(app.processIdentifier == ProcessInfo.processInfo.processIdentifier ? .active : .inactive)
        }
        observe(center, NSWindow.didChangeOcclusionStateNotification, object: panel) { shell, _ in
            shell.updateOcclusion()
        }
        observe(center, NSApplication.didChangeScreenParametersNotification) { shell, _ in
            shell.desktop = Self.currentDesktop()
            shell.move(anchor: shell.anchor)
            shell.updateOcclusion()
        }
        observe(workspace, NSWorkspace.screensDidSleepNotification) { shell, _ in
            shell.setPaused(.screensAsleep, true)
        }
        observe(workspace, NSWorkspace.screensDidWakeNotification) { shell, _ in
            shell.setPaused(.screensAsleep, false)
        }
        observe(workspace, NSWorkspace.sessionDidResignActiveNotification) { shell, _ in
            shell.setPaused(.sessionInactive, true)
        }
        observe(workspace, NSWorkspace.sessionDidBecomeActiveNotification) { shell, _ in
            shell.setPaused(.sessionInactive, false)
        }
        observe(center, Notification.Name.NSProcessInfoPowerStateDidChange) { shell, _ in
            shell.applyFrameRate()
        }
        observe(center, ProcessInfo.thermalStateDidChangeNotification) { shell, _ in
            shell.applyFrameRate()
        }
    }

    private func observe(
        _ center: NotificationCenter,
        _ name: Notification.Name,
        object: Any? = nil,
        handler: @escaping @MainActor (ShellController, Notification) -> Void
    ) {
        // Power and thermal notifications can be posted off the main thread, hence `queue: .main`.
        let token = center.addObserver(forName: name, object: object, queue: .main) { [weak self] note in
            MainActor.assumeIsolated {
                if let self { handler(self, note) }
            }
        }
        observers.append((center, token))
    }

    /// Pause while covered, but never while the window is off every screen: nothing could
    /// uncover it then, and only a tick can move it back.
    private func updateOcclusion() {
        let onScreen = NSScreen.screens.contains { $0.frame.intersects(panel.frame) }
        setPaused(.occluded, onScreen && !panel.occlusionState.contains(.visible))
    }

    private func setPaused(_ reason: PauseReason, _ paused: Bool) {
        if paused { pauseReasons.insert(reason) } else { pauseReasons.remove(reason) }
        updateDisplayLink()
    }

    // MARK: Menu bar

    private func installStatusBar() {
        let bar = StatusBarController()
        bar.mode = mode
        bar.sizeStep = sizeStep
        bar.actions = actions
        bar.onActivate = { [weak self] in self?.activate() }
        bar.onSelectMode = { [weak self] mode in
            if mode == .active {
                self?.activate()
            } else {
                self?.setMode(.inactive)
                NSApp.deactivate()
            }
        }
        bar.onSelectAction = { [weak self] key in self?.enqueue(.command(key)) }
        bar.onSelectSize = { [weak self] step in
            guard let self else { return }
            pendingSizeDelta = step - sizeStep
        }
        bar.onToggleMenuPalette = { [weak self] in self?.toggleMenuPalette() }
        bar.onQuit = { [weak self] in self?.requestQuit() }
        bar.isMenuPaletteVisible = showMenuPaletteOnStart
        statusBar = bar
        applyStatusIcons()
    }

    private func installMenuPalette() {
        let palette = MenuPalettePanel(menuDirectory: menuButtonsDirectory)
        palette.sizeStep = sizeStep
        palette.onTrick = { [weak self] ch in
            self?.activate()
            self?.enqueue(.command(ch))
        }
        palette.onSelectSize = { [weak self] step in
            guard let self else { return }
            pendingSizeDelta = step - sizeStep
        }
        palette.onQuit = { [weak self] in self?.requestQuit() }
        palette.onVisibilityChange = { [weak self] visible in
            self?.statusBar?.isMenuPaletteVisible = visible
            self?.onMenuPaletteVisibilityChange?(visible)
        }
        menuPalette = palette
        if showMenuPaletteOnStart {
            palette.orderFront(nil)
            statusBar?.isMenuPaletteVisible = true
        }
    }

    public func toggleMenuPalette() {
        guard let palette = menuPalette else { return }
        if palette.isVisible {
            palette.orderOut(nil)
            statusBar?.isMenuPaletteVisible = false
            onMenuPaletteVisibilityChange?(false)
        } else {
            palette.orderFront(nil)
            statusBar?.isMenuPaletteVisible = true
            onMenuPaletteVisibilityChange?(true)
        }
    }

    private func applyStatusIcons() {
        if let active = statusIcons.active { statusBar?.activeIcon = active }
        if let inactive = statusIcons.inactive { statusBar?.inactiveIcon = inactive }
    }

    private func enqueue(_ key: KeyEvent) {
        if pendingKeys.count < 8 { pendingKeys.append(key) }
    }

    private func requestQuit() {
        if let onQuit { onQuit() } else { NSApp.terminate(nil) }
    }

    // MARK: MascotPanelInputDelegate

    public func mascotPanel(_ panel: MascotPanel, didPressKey key: Character) {
        if Self.trickKeys.contains(key) {
            enqueue(.command(key))
        } else if let byte = key.asciiValue, (0x20..<0x80).contains(byte) {
            enqueue(.character(byte))
        }
    }

    public func mascotPanel(_ panel: MascotPanel, didRequestSizeDelta delta: Int) {
        pendingSizeDelta += delta
    }

    public func mascotPanelDidRequestQuit(_ panel: MascotPanel) {
        requestQuit()
    }

    public func mascotPanelDidBeginDrag(_ panel: MascotPanel) {
        sawDrag = true
        let cursor = desktop.desktopPoint(fromAppKit: NSEvent.mouseLocation)
        grab = (Int(cursor.x) - Int(characterPosition.x), Int(cursor.y) - Int(characterPosition.y))
    }

    public func mascotPanelDidDrag(_ panel: MascotPanel) {
        guard let grab else { return }
        let cursor = desktop.desktopPoint(fromAppKit: NSEvent.mouseLocation)
        dragPosition = ScreenPoint(x: Double(Int(cursor.x) - grab.x), y: Double(Int(cursor.y) - grab.y))
    }

    public func mascotPanelDidEndDrag(_ panel: MascotPanel) {
        endDrag()
        refreshClickThrough()
    }

    private func endDrag() {
        // `dragPosition` survives until the next snapshot so the last move is not lost.
        grab = nil
    }
}
