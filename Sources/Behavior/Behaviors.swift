public enum BehaviorKind: String, Sendable, Equatable, CaseIterable {
    // Declaration order is the selector's evaluation order; ties keep the earlier one.
    case approach, rest, stand, tricks
}

struct ApproachBehavior: Sendable {
    private(set) var desire = 0.0

    mutating func evaluate(_ target: TargetSensor) -> Double {
        if desire == -1 { return 0 }
        if target.movement == 0 {
            if desire > 0 { desire -= 0.005 }
        } else if target.movement <= 90 || target.distance <= 750 {
            desire = 0.9
        } else {
            desire = 1.0
        }
        if target.distance < 50 { desire = 0 }
        return desire
    }

    func execute(_ target: TargetSensor, motion: inout MotionController) {
        let angle = target.angle
        if abs(angle) > 0.5235987755982988 {
            motion.request(angle > 0 ? "ac15" : "ac14", steer: 0)
            return
        }
        let steer = Swift.min(Swift.max(angle / 60, -0.017453292519943295), 0.017453292519943295)
        if motion.motionName == "ac10" {
            if target.distance > 200 {
                motion.request("ac10", steer: 2 * steer)
            } else {
                motion.request("ac16", steer: 0)
            }
        } else if desire == 1.0 && abs(angle) < 0.3490658503988659 {
            motion.request("ac10", steer: 2 * steer)
        } else {
            motion.request("ac11", steer: steer)
        }
    }

    mutating func clampDesire() { if desire < 0 { desire = 0 } }
    mutating func disable() { desire = -1 }
}

struct RestBehavior: Sendable {
    private var stamp: UInt32 = 0
    private var restMotion = ""

    private static func isIdle(_ previous: BehaviorKind?) -> Bool {
        previous == .stand || previous == .tricks
    }

    /// ElapsedMs (004102c0), with its u32 wrap quirk.
    private func elapsed(_ now: UInt32) -> UInt32 {
        now &- stamp &- (now < stamp ? 1 : 0)
    }

    mutating func evaluate(previous: BehaviorKind?, now: UInt32, random: inout MSVCRandom) -> Double {
        if Self.isIdle(previous) {
            let threshold = (random.unit() - 0.5) * 2000 + 20000
            return Double(elapsed(now)) > threshold ? 0.002 : 0
        }
        if previous == .rest { return 0.002 }
        stamp = now
        return 0
    }

    mutating func execute(
        previous: BehaviorKind?, now: UInt32, random: inout MSVCRandom, motion: inout MotionController
    ) {
        if Self.isIdle(previous) {
            restMotion = random.unit() <= 0.5 ? "ac18" : "ac17"
            motion.request(restMotion, steer: 0)
        } else if motion.motionName != restMotion {
            motion.request(restMotion, steer: 0)
            stamp = now
            _ = random.next()   // written to a global that is never read, but it advances the RNG
        }
    }
}

struct TricksBehavior: Sendable {
    static let motions: [UInt8: String] = [
        UInt8(ascii: "s"): "ac8", UInt8(ascii: "t"): "ac2", UInt8(ascii: "b"): "ac3",
        UInt8(ascii: "h"): "ac5", UInt8(ascii: "k"): "ac1", UInt8(ascii: "w"): "ac7",
        UInt8(ascii: "m"): "ac4", UInt8(ascii: "v"): "ac6", UInt8(ascii: "c"): "ac9",
    ]

    private var desire = 0.0
    private var key: UInt8 = 0

    mutating func evaluate(key pressed: UInt8) -> Double {
        if pressed != 0 {
            key = pressed
            desire = 0.3
        } else {
            desire = Swift.max(desire - 0.0025, 0)
        }
        return desire
    }

    func execute(motion: inout MotionController) {
        motion.request(Self.motions[key] ?? "", steer: 0)
    }

    mutating func motionEnded(_ name: String) {
        if Self.motions.values.contains(name) { desire = 0 }
    }
}
