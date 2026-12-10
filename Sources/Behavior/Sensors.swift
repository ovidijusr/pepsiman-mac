import Foundation

struct TargetPoint: Equatable, Sendable {
    var x = 0
    var y = 0
}

/// The "mouse" sensor (004079a0). It follows the target point, not the raw mouse.
struct TargetSensor: Sendable {
    private var p0 = TargetPoint(), p1 = TargetPoint(), p2 = TargetPoint()
    private var accX = 0, accY = 0
    /// Manhattan movement of the target over the last two ticks.
    private(set) var movement = 0
    /// Distance in units of `baseSpeed * scale`.
    private(set) var distance = 0.0
    /// Positive when the target is clockwise from the heading.
    private(set) var angle = 0.0

    mutating func update(target: TargetPoint, motion: inout MotionController, scale: Double) {
        accX -= abs(p1.x - p2.x)
        accY -= abs(p1.y - p2.y)
        p2 = p1
        p1 = p0
        p0 = target
        accX += abs(p0.x - p1.x)
        accY += abs(p0.y - p1.y)
        movement = accX + accY

        // RelToPoint (0040a0f0), including its once-per-tick wrap of the heading.
        let dx = Double(p0.x) - motion.x
        let dy = (Double(p0.y) - motion.y) * 1.6666666666666665
        if motion.heading > 2 * .pi {
            motion.heading -= 2 * .pi
        } else if motion.heading < 0 {
            motion.heading += 2 * .pi
        }
        let d = (dx * dx + dy * dy).squareRoot()
        if d <= 0 {
            angle = 0
        } else {
            var relative = (.pi - atan2(dx / d, dy / d)) - motion.heading
            if relative > 0 {
                if relative >= .pi { relative -= 2 * .pi }
            } else if relative <= -.pi {
                relative += 2 * .pi
            }
            angle = relative
        }
        distance = d / (motion.baseSpeed * scale)
    }
}
