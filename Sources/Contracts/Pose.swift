import Foundation

/// Row-major 3x4 affine transform for a single `BACPart`.
/// Decouples animation evaluation (`PoseSource`) from rasterization (`Rasterizer`),
/// allowing both to be tested independently against oracle-dumped matrices.
public struct PartTransform: Sendable, Equatable {
    public var m00, m01, m02, m03: Float
    public var m10, m11, m12, m13: Float
    public var m20, m21, m22, m23: Float

    public static let identity = PartTransform(
        m00: 1, m01: 0, m02: 0, m03: 0,
        m10: 0, m11: 1, m12: 0, m13: 0,
        m20: 0, m21: 0, m22: 1, m23: 0
    )

    public init(
        m00: Float, m01: Float, m02: Float, m03: Float,
        m10: Float, m11: Float, m12: Float, m13: Float,
        m20: Float, m21: Float, m22: Float, m23: Float
    ) {
        self.m00 = m00; self.m01 = m01; self.m02 = m02; self.m03 = m03
        self.m10 = m10; self.m11 = m11; self.m12 = m12; self.m13 = m13
        self.m20 = m20; self.m21 = m21; self.m22 = m22; self.m23 = m23
    }
}

/// Evaluates world/model-space transforms for all 47 parts at a given animation state and tick.
/// Internal `.TRA` keyframe format, Euler order, and interpolation live behind this protocol.
public protocol PoseSource: Sendable {
    func frameCount(forState state: String) -> Int?
    func pose(state: String, tick: Int) -> [PartTransform]
}
