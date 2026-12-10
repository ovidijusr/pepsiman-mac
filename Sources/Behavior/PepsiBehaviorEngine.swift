import PepsiContracts

/// What differs from the previously presented tick.
public struct FrameChanges: OptionSet, Sendable, Equatable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    public static let pose = FrameChanges(rawValue: 1 << 0)     // motion, frame or yaw
    public static let anchor = FrameChanges(rawValue: 1 << 1)   // whole-pixel position
    public static let texture = FrameChanges(rawValue: 1 << 2)
    public static let size = FrameChanges(rawValue: 1 << 3)
}

/// The whole behaviour layer: target point, sensors, selector, four behaviours and the
/// motion controller. One `step` is one original tick (`specs/behavior.md` §1); the caller
/// paces ticks at 60/1.75 ms and no delta time enters the simulation.
///
/// Coordinates (`cursor`, `dragPosition`, `.moveAnchor`) are relative to the desktop's
/// top-left corner, y down. Only the size of `screenBounds` is used.
public struct PepsiBehaviorEngine: Behavior {
    /// ScreenScale for size steps 1...5.
    public static let scales: [Double] = [1.4, 1.8, 2.0, 2.2, 2.5]

    public private(set) var motion: MotionController
    public private(set) var random: MSVCRandom
    public private(set) var sizeStep: Int
    public var scale: Double { Self.scales[sizeStep - 1] }
    public private(set) var activeBehavior: BehaviorKind?
    public var target: ScreenPoint { ScreenPoint(x: Double(targetPoint.x), y: Double(targetPoint.y)) }
    /// Empty when the last tick left the picture and its position untouched.
    public private(set) var lastChanges: FrameChanges = []

    /// Motions whose pose does not depend on the frame, so a frame advance alone needs no
    /// redraw. `ac9` (the can) is static; `ac16` is not, because it breathes.
    public var staticMotions: Set<String> = ["ac9"]

    private var targetPoint = TargetPoint()
    private var wanderCountdown = 200
    private var targetSensor = TargetSensor()
    private var approach = ApproachBehavior()
    private var rest = RestBehavior()
    private var tricks = TricksBehavior()
    private var lastKey: UInt8 = 0
    private var lastDragPosition: ScreenPoint?
    private var presented: Presented?

    private struct Presented {
        var state: String
        var frame: Double
        var blendSerial: UInt64
        var yaw: Float
        var x, y: Int
        var texture: Int
        var sizeStep: Int
    }

    public init(
        graph: MotionGraph,
        frameCounts: [String: Int],
        baseSpeed: Double? = nil,
        sizeStep: Int = 5,
        textureCount: Int = 2,
        seed: UInt32
    ) throws {
        let step = Swift.min(Swift.max(sizeStep, 1), Self.scales.count)
        self.sizeStep = step
        motion = try MotionController(
            graph: graph, frameCounts: frameCounts, baseSpeed: baseSpeed,
            scale: Self.scales[step - 1], textureCount: textureCount)
        random = MSVCRandom(seed: seed)
    }

    /// `end.wav`. The shell must let it finish before the process exits.
    public func shutdownEffects() -> [Effect] { [.playSound(name: "end")] }

    public mutating func step(_ input: InputSnapshot) -> [Effect] {
        var effects: [Effect] = []
        if presented == nil { effects.append(.playSound(name: "start")) }

        // Messages that the original handles between two ticks.
        resize(by: input.requestedSizeDelta)
        handleKeys(input, effects: &effects)
        drag(input)

        updateTarget(input)
        let key = lastKey
        lastKey = 0
        targetSensor.update(target: targetPoint, motion: &motion, scale: scale)
        select(key: key, now: UInt32(truncatingIfNeeded: input.nowMs))

        let result = motion.step(
            scale: scale,
            deskWidth: input.screenBounds.width,
            deskHeight: input.screenBounds.height)
        for end in result.cycleEnds {
            tricks.motionEnded(end.name)
            if end.loopsOntoItself { approach.clampDesire() }
        }
        effects += result.sounds.map { .playSound(name: $0) }

        present(into: &effects)
        return effects
    }

    private mutating func resize(by delta: Int) {
        let limit = Self.scales.count
        let clamped = Swift.min(Swift.max(delta, -limit), limit)
        sizeStep = Swift.min(Swift.max(sizeStep + clamped, 1), Self.scales.count)
    }

    /// OnChar sets the key slot; a trick command also plays `pusyu` and disables Approach.
    private mutating func handleKeys(_ input: InputSnapshot, effects: inout [Effect]) {
        let hotkey = input.pressedHotkey?.asciiValue
        let command = [input.trickCommand?.asciiValue, hotkey]
            .compactMap { $0 }
            .first { TricksBehavior.motions[$0] != nil }
        if let byte = input.lastKeyByte ?? hotkey, (0x20..<0x80).contains(byte) {
            lastKey = byte
            if byte == UInt8(ascii: "j") && command == nil { _ = random.next() }
        }
        if let command {
            effects.append(.playSound(name: "pusyu"))
            lastKey = command
            approach.disable()
        }
    }

    /// A drag writes the position only when the mouse moves; walking continues in between.
    private mutating func drag(_ input: InputSnapshot) {
        guard input.isDragging else {
            lastDragPosition = nil
            return
        }
        if let position = input.dragPosition {
            if position != lastDragPosition {
                motion.x = position.x
                motion.y = position.y
                lastDragPosition = position
            }
        } else {
            motion.x += input.dragDelta.x
            motion.y += input.dragDelta.y
        }
    }

    /// UpdateTargetPoint (00410360).
    private mutating func updateTarget(_ input: InputSnapshot) {
        let width = input.screenBounds.width
        let height = input.screenBounds.height
        if input.mode == .active {
            if let cursor = input.cursor {
                targetPoint = TargetPoint(x: Int(cursor.x), y: Int(cursor.y))
            }
            wanderCountdown = 200
        } else {
            let old = wanderCountdown
            wanderCountdown -= 1
            if old == 0 {
                targetPoint.x = Int(Double(random.next()) * width / 32767)
                targetPoint.y = Int(Double(random.next()) * height / 32767)
                wanderCountdown = Int(Double(random.next()) * (500.0 / 32767) + 1)
            }
        }
        let marginX = scale * 10
        let marginY = scale * 5
        if Double(targetPoint.x) < marginX { targetPoint.x = Int(marginX) }
        if Double(targetPoint.y) < marginY { targetPoint.y = Int(marginY) }
        if Double(targetPoint.x) > width - marginX { targetPoint.x = Int(width - marginX) }
        if Double(targetPoint.y) > height - marginY { targetPoint.y = Int(height - marginY) }
    }

    /// Select (0040b400). Every behaviour is evaluated each tick for its side effects.
    private mutating func select(key: UInt8, now: UInt32) {
        let previous = activeBehavior
        var best: BehaviorKind?
        var bestScore = 0.0
        for kind in BehaviorKind.allCases {
            let score: Double
            switch kind {
            case .approach: score = approach.evaluate(targetSensor)
            case .rest: score = rest.evaluate(previous: previous, now: now, random: &random)
            case .stand: score = 0.001
            case .tricks: score = tricks.evaluate(key: key)
            }
            if score > bestScore {
                best = kind
                bestScore = score
            }
        }
        guard let best else { return }
        switch best {
        case .approach: approach.execute(targetSensor, motion: &motion)
        case .rest: rest.execute(previous: previous, now: now, random: &random, motion: &motion)
        case .stand: motion.request("ac16", steer: 0)
        case .tricks: tricks.execute(motion: &motion)
        }
        activeBehavior = best
    }

    private mutating func present(into effects: inout [Effect]) {
        let next = Presented(
            state: motion.motionName,
            frame: staticMotions.contains(motion.motionName) ? 0 : motion.frame,
            blendSerial: motion.blend?.serial ?? 0,
            yaw: Float(motion.heading),
            x: Int(motion.x), y: Int(motion.y),
            texture: motion.textureIndex,
            sizeStep: sizeStep)
        let old = presented
        var changes: FrameChanges = []

        if old?.sizeStep != next.sizeStep {
            changes.insert(.size)
            effects.append(.setSizeStep(next.sizeStep))
        }
        if old?.texture != next.texture {
            changes.insert(.texture)
            effects.append(.setTexture(TextureID(rawValue: next.texture) ?? .primary))
        }
        if old?.state != next.state || old?.frame != next.frame || old?.blendSerial != next.blendSerial {
            changes.insert(.pose)
            effects.append(.setState(name: next.state, frame: motion.frame))
        }
        if old?.yaw != next.yaw {
            changes.insert(.pose)
            effects.append(.setYaw(next.yaw))
        }
        if old?.x != next.x || old?.y != next.y {
            changes.insert(.anchor)
            effects.append(.moveAnchor(ScreenPoint(x: motion.x, y: motion.y)))
        }
        presented = next
        lastChanges = changes
    }
}
