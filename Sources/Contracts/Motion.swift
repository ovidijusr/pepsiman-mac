import Foundation

/// Parsed `figure.mot` motion graph. Transition `rawMode` semantics are resolved in `specs/behavior.md`.
public struct MotionGraph: Sendable, Equatable {
    public let baseSpeed: Double
    public let yOffset: Int
    public let states: [String: MotionState]

    public init(baseSpeed: Double, yOffset: Int, states: [String: MotionState]) {
        self.baseSpeed = baseSpeed
        self.yOffset = yOffset
        self.states = states
    }
}

public struct MotionState: Sendable, Equatable {
    public let name: String
    public let comment: String?
    public let rawHeaderValues: [String]
    public let transitions: [MotionTransition]

    public init(name: String, comment: String?, rawHeaderValues: [String], transitions: [MotionTransition]) {
        self.name = name
        self.comment = comment
        self.rawHeaderValues = rawHeaderValues
        self.transitions = transitions
    }
}

public struct MotionTransition: Sendable, Equatable {
    public let from: String
    public let to: String
    public let rawMode: String
    public let bridgeClip: String?
    public let params: [Int]

    public init(from: String, to: String, rawMode: String, bridgeClip: String?, params: [Int]) {
        self.from = from
        self.to = to
        self.rawMode = rawMode
        self.bridgeClip = bridgeClip
        self.params = params
    }
}

public enum AppMode: Sendable, Equatable {
    case active
    case inactive
}

public struct ScreenPoint: Sendable, Equatable {
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }
}

public struct ScreenRect: Sendable, Equatable {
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
}

public struct InputSnapshot: Sendable, Equatable {
    public var tick: UInt64
    public var nowMs: UInt64
    public var mode: AppMode
    public var cursor: ScreenPoint?
    public var isDragging: Bool
    public var dragPosition: ScreenPoint?
    public var dragDelta: ScreenPoint
    public var pressedHotkey: Character?
    public var lastKeyByte: UInt8?
    public var trickCommand: Character?
    public var requestedSizeDelta: Int
    public var screenBounds: ScreenRect

    public init(
        tick: UInt64,
        nowMs: UInt64 = 0,
        mode: AppMode,
        cursor: ScreenPoint?,
        isDragging: Bool = false,
        dragPosition: ScreenPoint? = nil,
        dragDelta: ScreenPoint = ScreenPoint(x: 0, y: 0),
        pressedHotkey: Character? = nil,
        lastKeyByte: UInt8? = nil,
        trickCommand: Character? = nil,
        requestedSizeDelta: Int = 0,
        screenBounds: ScreenRect
    ) {
        self.tick = tick
        self.nowMs = nowMs
        self.mode = mode
        self.cursor = cursor
        self.isDragging = isDragging
        self.dragPosition = dragPosition
        self.dragDelta = dragDelta
        self.pressedHotkey = pressedHotkey
        self.lastKeyByte = lastKeyByte
        self.trickCommand = trickCommand
        self.requestedSizeDelta = requestedSizeDelta
        self.screenBounds = screenBounds
    }
}

public enum Effect: Sendable, Equatable {
    case setState(name: String, frame: Double)
    case playSound(name: String)
    case moveAnchor(ScreenPoint)
    case setSizeStep(Int)
    case setTexture(TextureID)
    case setYaw(Float)
}

public protocol Behavior {
    mutating func step(_ input: InputSnapshot) -> [Effect]
}
