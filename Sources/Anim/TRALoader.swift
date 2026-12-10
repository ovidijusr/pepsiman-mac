import Foundation

public enum TRAError: Error, Equatable {
    case malformed(file: String, reason: String)
}

struct Key: Sendable, Equatable {
    var frame: Int32
    var dt: Float
    var v: Float
    var dv: Float
}

/// One channel; never empty.
struct KeyCurve: Sendable, Equatable {
    var keys: [Key]

    /// Linear sampling. `ti` (truncated time) picks the segment, `t` gives the fraction;
    /// past the last key the value is held (§3.1).
    func sample(_ t: Float, _ ti: Int32) -> Float {
        var j = 1
        while j < keys.count && !(ti < keys[j].frame) { j += 1 }
        guard j < keys.count else { return keys[keys.count - 1].v }
        let k = keys[j - 1]
        return Float((Double(t) - Double(k.frame)) / Double(k.dt) * Double(k.dv) + Double(k.v))
    }
}

/// Negative times clamp to zero.
private func clampedTime(_ t: Float) -> (Float, Int32) {
    t < 0 ? (0, 0) : (t, Int32(t))
}

struct BakedPose: Sendable, Equatable {
    var frame: Int32
    var next: Int32
    var mat: Mat34
}

struct BoneTrack: Sendable, Equatable {
    /// No base matrices and no scaling: rotation and translation are used directly.
    var fast: Bool
    var b: Mat33
    var ba: Mat33
    var at: Mat33
    /// Tx, Ty, Tz, Sx, Sy, Sz, Dx, Dy, Dz, twist. The last four are stored negated.
    var curves: [KeyCurve]
    /// Poses that hold over a whole key segment.
    var baked: [BakedPose] = []

    /// The ten raw channel values, ignoring the baked cache.
    func sample(_ time: Float) -> [Float] {
        let (t, ti) = clampedTime(time)
        return curves.map { $0.sample(t, ti) }
    }

    func local(_ time: Float) -> Mat34 {
        let (t, ti) = clampedTime(time)
        for entry in baked where entry.frame <= ti && ti < entry.next { return entry.mat }

        let v = sample(t)
        let direction = SwingTwistMath.normalized([v[6], v[7], v[8]])
        let rotation = SwingTwistMath.fromDirTwist(direction, v[9])
        let translation: SIMD3<Float> = [v[0], v[1], v[2]]
        if fast { return Mat34(r: rotation, t: translation) }

        let scaled = (ba * rotation * at).scalingColumns(by: [v[3], v[4], v[5]])
        return Mat34(
            r: scaled,
            t: [
                Float(Mat33.dot(b.r0, translation)),
                Float(Mat33.dot(b.r1, translation)),
                Float(Mat33.dot(b.r2, translation)),
            ])
    }

    /// BakeStatic (§2.6): a segment in which no channel moves by more than 0.01 is frozen
    /// at its first frame. This changes the output, so it is part of the format.
    mutating func bakeStatic() {
        baked = []
        let frames = Set(curves.flatMap { $0.keys.map(\.frame) }).sorted()
        var entries: [BakedPose] = []
        for (index, frame) in frames.enumerated() {
            let flat = curves.allSatisfy { curve in
                guard let j = curve.keys.firstIndex(where: { frame < $0.frame }), j > 0 else { return true }
                return abs(Double(curve.keys[j - 1].v) - Double(curve.keys[j].v)) <= 0.01
            }
            guard flat else { continue }
            let next = index < frames.count - 1 ? frames[index + 1] : Int32.max
            entries.append(BakedPose(frame: frame, next: next, mat: local(Float(frame))))
        }
        baked = entries
    }
}

/// A loaded `.TRA` clip, or a two-key transition blend built from two clips.
public struct TRAAnimation: Sendable, Equatable {
    /// The clip's last frame number; the header's frame count minus one.
    public let lastFrame: Int
    let tracks: [BoneTrack]

    public var frameCount: Int { lastFrame + 1 }
    public var boneCount: Int { tracks.count }
}

/// Strict parser for the packed little-endian `.TRA` format (§2.1).
public enum TRALoader {
    public static let magic: UInt32 = 0x1234_567a

    public static func load(url: URL) throws -> TRAAnimation {
        try parse(Data(contentsOf: url), file: url.lastPathComponent)
    }

    public static func parse(_ data: Data, file: String = "tra") throws -> TRAAnimation {
        let bytes = [UInt8](data)
        var offset = 0
        func fail(_ reason: String) -> TRAError {
            .malformed(file: file, reason: "offset \(offset): \(reason)")
        }
        func unsigned(_ size: Int) throws -> UInt32 {
            guard offset + size <= bytes.count else { throw fail("unexpected end of file") }
            var value: UInt32 = 0
            for i in 0..<size { value |= UInt32(bytes[offset + i]) << (8 * i) }
            offset += size
            return value
        }
        func s16() throws -> Int32 { Int32(Int16(truncatingIfNeeded: try unsigned(2))) }
        func f32() throws -> Float {
            let value = Float(bitPattern: try unsigned(4))
            guard value.isFinite else { throw fail("non-finite value") }
            return value
        }

        guard try unsigned(4) == magic else { throw fail("bad magic") }
        let frameCount = try s16()
        let boneCount = try s16()
        guard frameCount > 0, boneCount > 0 else { throw fail("bad frame or bone count") }

        var tracks: [BoneTrack] = []
        for _ in 0..<boneCount {
            let base = try (0..<6).map { _ in try f32() }
            let a = SwingTwistMath.fromAngles(base[0], base[1], base[2])
            let b = SwingTwistMath.fromAngles(base[3], base[4], base[5])
            var fast = a == .identity && b == .identity

            var curves: [KeyCurve] = []
            for channel in 0..<10 {
                let count = try s16()
                // The original dereferences NULL on an empty channel.
                guard count > 0 else { throw fail("channel without keys") }
                var raw: [(frame: Int32, value: Float)] = []
                for _ in 0..<count {
                    let frame = try s16()
                    if let previous = raw.last {
                        guard frame > previous.frame else { throw fail("key frames must increase") }
                    } else {
                        guard frame == 0 else { throw fail("first key must be frame 0") }
                    }
                    raw.append((frame, try f32()))
                }
                if (3...5).contains(channel), raw.contains(where: { $0.value != 1 }) { fast = false }

                let negate = channel >= 6
                curves.append(KeyCurve(keys: raw.indices.map { i in
                    let value = negate ? -raw[i].value : raw[i].value
                    guard i + 1 < raw.count else {
                        return Key(frame: raw[i].frame, dt: 0, v: value, dv: 0)
                    }
                    let nextValue = negate ? -raw[i + 1].value : raw[i + 1].value
                    return Key(
                        frame: raw[i].frame, dt: Float(raw[i + 1].frame - raw[i].frame),
                        v: value, dv: nextValue - value)
                }))
            }

            var track = BoneTrack(fast: fast, b: b, ba: b * a, at: a.transposed, curves: curves)
            track.bakeStatic()
            tracks.append(track)
        }
        guard offset == bytes.count else { throw fail("trailing bytes") }
        return TRAAnimation(lastFrame: Int(frameCount) - 1, tracks: tracks)
    }
}
