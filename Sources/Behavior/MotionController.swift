import Foundation
import PepsiContracts

public enum MotionControllerError: Error, Equatable {
    case badHeader(String)
    case unknownMotion(String)
    case missingFrameCount(String)
}

/// What Anim needs to rebuild the "Interpolation" motion (`BuildBlend`, anim.md §6.2).
public struct MotionBlend: Sendable, Equatable {
    public let source: String
    public let sourceFrame: Float
    public let target: String
    public let targetFrame: Float
    /// `N` of §6.1; the blend's last frame is `length - 1`.
    public let length: Int
    /// Distinguishes consecutive blends that happen to share every other field.
    public let serial: UInt64
}

struct Motion: Sendable {
    struct TextureEvent: Sendable { let frame: Int; let texture: Int }
    struct Transition: Sendable { let ticks: Int; let target: String; let phaseSynced: Bool }

    var name: String
    var speedStart, speedEnd, turnStart, turnEnd, maxTurn, rate: Double
    var soundDelay: Double
    var sound: String?
    var textureEvents: [TextureEvent]
    var next: String
    var nextStart: Double
    var lastFrame: Int
    var transitions: [String: Transition]
}

/// The `figure.mot` state machine (`CMotionCtl`): SetMotion, RequestMotion and the
/// three-sub-step clock. All clock values are Double, accumulated by repeated addition.
public struct MotionController: Sendable {
    public static let interpolationName = "Interpolation"
    static let subSteps = 3

    private let motions: [String: Motion]
    let baseSpeed: Double
    private let textureCount: Int

    private var current: Motion
    public private(set) var blend: MotionBlend?
    private var blendSerial: UInt64 = 0

    public var x: Double
    public var y: Double
    public internal(set) var heading: Double = .pi / 2
    public private(set) var frame: Double = 0
    public private(set) var textureIndex = 0
    public var motionName: String { current.name }
    /// The latest `RequestMotion` name, kept even when the request was ignored.
    public private(set) var requestedName = ""

    private var speed = 0.0, turn = 0.0, dSpeed = 0.0, dTurn = 0.0
    private var steer = 0.0
    private var soundCountdown = 0.0
    private var textureCountdown = -1.0
    private var pendingTexture = 0

    /// - Parameter frameCounts: the `.TRA` header frame count (`nf`) per motion name.
    public init(
        graph: MotionGraph,
        frameCounts: [String: Int],
        baseSpeed: Double? = nil,
        scale: Double,
        textureCount: Int = 2
    ) throws {
        var parsed: [String: Motion] = [:]
        for (name, state) in graph.states {
            guard let count = frameCounts[name], count > 1 else {
                throw MotionControllerError.missingFrameCount(name)
            }
            parsed[name] = try Self.parse(state, lastFrame: count - 1)
        }
        for motion in parsed.values {
            for target in [motion.next] + motion.transitions.values.map(\.target) where parsed[target] == nil {
                throw MotionControllerError.unknownMotion(target)
            }
        }
        guard let idle = parsed["ac16"] else { throw MotionControllerError.unknownMotion("ac16") }

        motions = parsed
        self.baseSpeed = baseSpeed ?? graph.baseSpeed
        self.textureCount = textureCount
        current = idle
        x = 100 * scale
        y = 100 * scale
        set(idle, start: 0)
    }

    private static func parse(_ state: MotionState, lastFrame: Int) throws -> Motion {
        // Line breaks in the header carry no meaning (behavior.md §2.2), so flatten first.
        let tokens = state.rawHeaderValues.flatMap { $0.split(separator: " ").map(String.init) }
        let bad = MotionControllerError.badHeader(state.name)
        guard tokens.count >= 8, tokens.count % 2 == 0 else { throw bad }
        let numbers = tokens[0..<6].compactMap(Double.init)
        guard numbers.count == 6, numbers[5] > 0 else { throw bad }

        var sound: String?
        var soundDelay = 0.0
        if tokens[6] != "-" {
            guard let delay = Double(tokens[6]) else { throw bad }
            soundDelay = delay
            sound = state.name.lowercased()
        }

        let events = try stride(from: 7, to: tokens.count - 1, by: 2).map { i -> Motion.TextureEvent in
            guard let frame = Int(tokens[i]), let texture = Int(tokens[i + 1]) else { throw bad }
            return .init(frame: frame, texture: texture)
        }

        var transitions: [String: Motion.Transition] = [:]
        for t in state.transitions where t.rawMode != "-" {
            guard let ticks = Int(t.rawMode) else { throw bad }   // Int("+2") == 2
            transitions[t.to] = .init(
                ticks: ticks, target: t.bridgeClip ?? t.to, phaseSynced: t.rawMode.hasPrefix("+"))
        }

        return Motion(
            name: state.name,
            speedStart: numbers[0], speedEnd: numbers[1],
            turnStart: numbers[2], turnEnd: numbers[3],
            maxTurn: numbers[4], rate: numbers[5],
            soundDelay: soundDelay, sound: sound, textureEvents: events,
            next: tokens[tokens.count - 1], nextStart: 0,
            lastFrame: lastFrame, transitions: transitions)
    }

    private mutating func setTexture(_ index: Int) {
        if index >= 0 && index < textureCount { textureIndex = index }
    }

    /// SetMotion (0040a230).
    private mutating func set(_ motion: Motion, start: Double) {
        current = motion
        if motion.name != Self.interpolationName { blend = nil }
        frame = start
        let steps = Double(motion.lastFrame) / motion.rate
        dSpeed = (motion.speedEnd - motion.speedStart) / steps
        dTurn = (motion.turnEnd - motion.turnStart) / steps
        speed = (start / motion.rate) * dSpeed + motion.speedStart
        turn = (start / motion.rate) * dTurn + motion.turnStart
        soundCountdown = motion.soundDelay
        textureCountdown = -1
        var passed = -1
        for event in motion.textureEvents {
            if start < Double(event.frame) {
                textureCountdown = Double(event.frame) - start
                pendingTexture = event.texture
                break
            }
            passed = event.texture
        }
        if passed >= 0 { setTexture(passed) }
    }

    /// RequestMotion (00409ef0). A blend has no transitions, so it cannot be interrupted.
    public mutating func request(_ name: String, steer newSteer: Double) {
        defer {
            requestedName = name
            steer = newSteer
        }
        guard let entry = current.transitions[name], let target = motions[entry.target] else { return }
        guard entry.ticks > 0 else {
            set(target, start: 0)
            return
        }
        let length = entry.ticks * Self.subSteps
        var targetFrame = 0.0
        var speedEnd = target.speedStart
        var turnEnd = target.turnStart
        if entry.phaseSynced {
            let last = Double(target.lastFrame)
            targetFrame = fmod(frame + Double(length), last)
            speedEnd = (target.speedEnd - target.speedStart) / last + target.speedStart
            turnEnd = (target.turnEnd - target.turnStart) / last + target.turnStart
        }
        blendSerial += 1
        blend = MotionBlend(
            source: current.name, sourceFrame: Float(frame),
            target: target.name, targetFrame: Float(targetFrame),
            length: length, serial: blendSerial)
        set(Motion(
            name: Self.interpolationName,
            speedStart: speed, speedEnd: speedEnd,
            turnStart: turn, turnEnd: turnEnd,
            maxTurn: 2 * .pi, rate: 1,
            soundDelay: 0, sound: nil, textureEvents: [],
            next: target.name, nextStart: targetFrame,
            lastFrame: length - 1, transitions: [:]), start: 0)
    }

    struct CycleEnd { let name: String; let loopsOntoItself: Bool }

    /// Step (00409b60). Returns sounds and cycle ends in the order they happened.
    mutating func step(scale: Double, deskWidth: Double, deskHeight: Double)
        -> (sounds: [String], cycleEnds: [CycleEnd])
    {
        var sounds: [String] = []
        var cycleEnds: [CycleEnd] = []
        for _ in 0..<Self.subSteps {
            let v = speed * baseSpeed * scale
            x += sin(heading) * v * 2.5
            y += cos(heading) * v * -1.5
            x = Swift.min(Swift.max(x, scale * 10), deskWidth - scale * 10)
            y = Swift.min(Swift.max(y, scale * 5), deskHeight - scale * 5)

            var turnBy = turn
            if steer != 0 {
                turnBy = steer + turn
                if abs(turnBy) > current.maxTurn { turnBy = (turnBy <= 0 ? -1 : 1) * current.maxTurn }
            }
            heading += turnBy
            speed += dSpeed
            turn += dTurn
            frame += current.rate

            if soundCountdown >= 0 {
                soundCountdown -= current.rate
                if soundCountdown < 0, let sound = current.sound { sounds.append(sound) }
            }
            if textureCountdown >= 0 {
                textureCountdown -= current.rate
                if textureCountdown < 0 {
                    setTexture(pendingTexture)
                    textureCountdown = -1
                    if let event = current.textureEvents.first(where: { frame < Double($0.frame) }) {
                        textureCountdown = Double(event.frame) - frame
                        pendingTexture = event.texture
                    }
                }
            }
            if Double(current.lastFrame) <= frame {
                cycleEnds.append(CycleEnd(name: current.name, loopsOntoItself: current.next == current.name))
                if let next = motions[current.next] { set(next, start: current.nextStart) }
            }
        }
        steer = 0
        return (sounds, cycleEnds)
    }
}
