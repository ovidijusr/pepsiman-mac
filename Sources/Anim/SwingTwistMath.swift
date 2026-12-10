import Foundation
import PepsiContracts

// The original runs x87 at 53-bit precision: every chain is evaluated in Double and
// rounded to Float only where the game stores a float (specs/anim.md §7).
// Keeping those rounding points is what makes the oracle comparison come out exact.

/// Row-major 3x3 acting on column vectors.
struct Mat33: Sendable, Equatable {
    var r0, r1, r2: SIMD3<Float>

    static let identity = Mat33(r0: [1, 0, 0], r1: [0, 1, 0], r2: [0, 0, 1])

    /// Row dot product, summed in the original's x, z, y order.
    static func dot(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> Double {
        Double(a.x) * Double(b.x) + Double(a.z) * Double(b.z) + Double(a.y) * Double(b.y)
    }

    static func * (a: Mat33, b: Mat33) -> Mat33 {
        func row(_ x: SIMD3<Float>) -> SIMD3<Float> {
            var out = SIMD3<Float>()
            for c in 0..<3 {
                out[c] = Float(
                    Double(x.x) * Double(b.r0[c]) + Double(x.y) * Double(b.r1[c])
                        + Double(x.z) * Double(b.r2[c]))
            }
            return out
        }
        return Mat33(r0: row(a.r0), r1: row(a.r1), r2: row(a.r2))
    }

    var transposed: Mat33 {
        Mat33(r0: [r0.x, r1.x, r2.x], r1: [r0.y, r1.y, r2.y], r2: [r0.z, r1.z, r2.z])
    }

    /// `M * diag(s)`.
    func scalingColumns(by s: SIMD3<Float>) -> Mat33 {
        Mat33(r0: r0 * s, r1: r1 * s, r2: r2 * s)
    }
}

/// Affine transform `p' = r * p + t`.
struct Mat34: Sendable, Equatable {
    var r: Mat33
    var t: SIMD3<Float>

    /// `parent * local`, including the original's uneven rounding of x, y and z (§4.1).
    static func compose(_ p: Mat34, _ l: Mat34) -> Mat34 {
        let x = Float(Mat33.dot(p.r.r0, l.t) + Double(p.t.x))
        let y = Float(Double(Float(Mat33.dot(p.r.r1, l.t))) + Double(p.t.y))
        let zDot = Float(
            Double(p.r.r2.z) * Double(l.t.z) + Double(l.t.y) * Double(p.r.r2.y)
                + Double(p.r.r2.x) * Double(l.t.x))
        let z = Float(Double(zDot) + Double(p.t.z))
        return Mat34(r: p.r * l.r, t: [x, y, z])
    }

    var partTransform: PartTransform {
        PartTransform(
            m00: r.r0.x, m01: r.r0.y, m02: r.r0.z, m03: t.x,
            m10: r.r1.x, m11: r.r1.y, m12: r.r1.z, m13: t.y,
            m20: r.r2.x, m21: r.r2.y, m22: r.r2.z, m23: t.z)
    }
}

enum SwingTwistMath {
    /// Root heading: right-handed rotation about +Y.
    static func rotY(_ angle: Float) -> Mat33 {
        let s = Float(sin(Double(angle)))
        let c = Float(cos(Double(angle)))
        return Mat33(r0: [c, 0, s], r1: [0, 1, 0], r2: [-s, 0, c])
    }

    /// The length stays at double precision until after the divide. (specs/anim.md §3.2 says
    /// it is rounded to Float first, but the oracle's matrices rule that out.)
    static func normalized(_ v: SIMD3<Float>) -> SIMD3<Float> {
        let length = Mat33.dot(v, v).squareRoot()
        return [
            Float(Double(v.x) / length),
            Float(Double(v.y) / length),
            Float(Double(v.z) / length),
        ]
    }

    /// `Swing((0,1,0) -> d) * RotY(twist)` for a unit vector `d`.
    static func fromDirTwist(_ d: SIMD3<Float>, _ twist: Float) -> Mat33 {
        let xx = Float(Double(d.x) * Double(d.x))
        let zz = Float(Double(d.z) * Double(d.z))
        let sf = Float(sin(Double(twist)))
        let cf = Float(cos(Double(twist)))
        let s = Double(sf), c = Double(cf)
        let x = Double(d.x), y = Double(d.y), z = Double(d.z)

        // d is parallel to the Y axis: the swing axis is undefined.
        if xx == 0 && zz == 0 {
            return Mat33(r0: [cf, 0, sf], r1: [0, d.y, 0], r2: [Float(-(s * y)), 0, Float(y * c)])
        }
        let k = (1 - y) / (Double(zz) + Double(xx))
        // The original keeps `k` in a register but stores these three as floats (oracle-derived).
        let xz = Double(Float(z * x * k))
        let a = Double(Float(Double(xx) * k + y))
        let b = Double(Float(k * Double(zz) + y))
        return Mat33(
            r0: [Float(b * c + s * xz), d.x, Float(s * b - xz * c)],
            r1: [Float(s * z - x * c), d.y, Float(-(z * c + s * x))],
            r2: [Float(-(s * a + xz * c)), d.z, Float(a * c - s * xz)])
    }

    /// Per-bone base matrix. Every shipped base angle is zero, which gives the identity.
    static func fromAngles(_ a: Float, _ b: Float, _ c: Float) -> Mat33 {
        let sa = sin(Double(a)), ca = cos(Double(a))
        let sb = sin(Double(b)), cb = cos(Double(b))
        let sc = sin(Double(c)), cc = cos(Double(c))
        let f2 = cc * cc + sc * sc * ca
        let f3 = (1 - ca) * sc * cc
        let f4 = sc * sa
        let r00 = Float(f3 * sb + f2 * cb)
        let r02 = Float(f3 * cb - f2 * sb)
        let r10 = Float(sa * cc * sb - f4 * cb)
        let r11 = Float(ca)
        let r12 = Float(sa * cc * cb + f4 * sb)
        let r01 = Float(f4)
        let row2: SIMD3<Float> = [
            Float(Double(r01) * Double(r12) - Double(r02) * Double(r11)),
            Float(Double(r02) * Double(r10) - Double(r12) * Double(r00)),
            Float(Double(r11) * Double(r00) - Double(r01) * Double(r10)),
        ]
        return Mat33(r0: [r00, r01, r02], r1: [r10, r11, r12], r2: row2)
    }
}
