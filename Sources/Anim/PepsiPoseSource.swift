import Foundation
import PepsiContracts

public enum PoseSourceError: Error, Equatable {
    case badHierarchy
    case badClip(name: String, reason: String)
}

/// Evaluates the 47-part skeleton from the `.TRA` clips.
///
/// All results are indexed like `BACModel.parts`. Queries about an unknown state
/// return an empty array.
public struct PepsiPoseSource: PoseSource {
    private struct Clip: Sendable {
        let animation: TRAAnimation
        /// Frames advanced per sub-step.
        let rate: Double
        let next: String
    }

    /// The original advances the motion clock three times per rendered tick.
    static let subStepsPerTick = 3

    public let parents: [Int]
    private let clips: [String: Clip]

    public init(model: BACModel, animations: [String: TRAAnimation], motion: MotionGraph) throws {
        guard let parents = BACTree.parents(of: model.parts) else { throw PoseSourceError.badHierarchy }
        self.parents = parents
        var clips: [String: Clip] = [:]
        for (name, animation) in animations {
            func bad(_ reason: String) -> PoseSourceError { .badClip(name: name, reason: reason) }
            guard animation.boneCount == parents.count else { throw bad("bone count differs from model") }
            guard let state = motion.states[name] else { throw bad("not in the motion graph") }
            // Header lines: speed, turn, rate, ..., next clip.
            let header = state.rawHeaderValues
            guard header.count > 3, let rate = Double(header[2]), rate > 0, let next = header.last
            else { throw bad("header has no usable rate and successor") }
            clips[name] = Clip(animation: animation, rate: rate, next: next)
        }
        self.clips = clips
    }

    public init(model: BACModel, traURLs: [String: URL], motion: MotionGraph) throws {
        try self.init(
            model: model, animations: traURLs.mapValues { try TRALoader.load(url: $0) }, motion: motion)
    }

    // MARK: PoseSource

    public func frameCount(forState state: String) -> Int? {
        clips[state]?.animation.frameCount
    }

    /// Model-space pose after `tick + 1` ticks of undisturbed playback from frame 0,
    /// following each clip's successor.
    public func pose(state: String, tick: Int) -> [PartTransform] {
        guard let at = clock(state: state, subSteps: (max(tick, 0) + 1) * Self.subStepsPerTick)
        else { return [] }
        return modelPose(state: at.state, frame: Float(at.frame))
    }

    /// The motion clock (§5.4). `frame` is accumulated by repeated addition, never `k * rate`,
    /// because the rounding of that sum is visible in the original.
    func clock(state: String, subSteps: Int) -> (state: String, frame: Double)? {
        guard var clip = clips[state] else { return nil }
        var name = state
        var frame = 0.0
        var remaining = subSteps
        var stepsInClip = 0
        while remaining > 0 {
            frame += clip.rate
            remaining -= 1
            stepsInClip += 1
            guard Double(clip.animation.lastFrame) <= frame else { continue }
            // A self-loop restarts at exactly 0, so whole periods can be skipped.
            if clip.next == name { remaining %= stepsInClip }
            guard let next = clips[clip.next] else { break }
            (name, clip, frame, stepsInClip) = (clip.next, next, 0, 0)
        }
        return (name, frame)
    }

    // MARK: Poses at an exact clip frame

    /// Each part relative to its parent.
    public func localPose(state: String, frame: Float) -> [PartTransform] {
        clips[state].map { localPose(of: $0.animation, frame: frame) } ?? []
    }

    /// Model space: the heading is excluded. This is what the renderer consumes.
    public func modelPose(state: String, frame: Float) -> [PartTransform] {
        clips[state].map { modelPose(of: $0.animation, frame: frame) } ?? []
    }

    /// World space: the hierarchy composed under a root rotated by the heading.
    public func worldPose(state: String, frame: Float, yawRadians: Float) -> [PartTransform] {
        clips[state].map { worldPose(of: $0.animation, frame: frame, yawRadians: yawRadians) } ?? []
    }

    public func localPose(of animation: TRAAnimation, frame: Float) -> [PartTransform] {
        animation.tracks.map { $0.local(frame).partTransform }
    }

    public func modelPose(of animation: TRAAnimation, frame: Float) -> [PartTransform] {
        composed(animation, frame: frame, root: nil)
    }

    public func worldPose(of animation: TRAAnimation, frame: Float, yawRadians: Float) -> [PartTransform] {
        composed(animation, frame: frame, root: Mat34(r: SwingTwistMath.rotY(yawRadians), t: .zero))
    }

    private func composed(_ animation: TRAAnimation, frame: Float, root: Mat34?) -> [PartTransform] {
        var out: [Mat34] = []
        out.reserveCapacity(parents.count)
        for (index, parent) in parents.enumerated() {
            let local = animation.tracks[index].local(frame)
            if let above = parent == BACTree.root ? root : out[parent] {
                out.append(.compose(above, local))
            } else {
                out.append(local)
            }
        }
        return out.map(\.partTransform)
    }

    // MARK: Cross-state blend (§6.2)

    /// Builds the transition clip from `from` at `fromFrame` to `to` at `toFrame`: a linear
    /// blend of every channel (not a slerp). `length` is the original's `3 * n`; play the
    /// result at one frame per sub-step and switch to `to` once frame >= `length - 1`.
    ///
    /// Returns nil for an unknown state or `length < 2`.
    public func blend(
        from: String, fromFrame: Float, to: String, toFrame: Float, length: Int
    ) -> TRAAnimation? {
        guard let source = clips[from]?.animation, let target = clips[to]?.animation else { return nil }
        return blend(from: source, fromFrame: fromFrame, to: target, toFrame: toFrame, length: length)
    }

    public func blend(
        from source: TRAAnimation, fromFrame: Float,
        to target: TRAAnimation, toFrame: Float, length: Int
    ) -> TRAAnimation? {
        guard length >= 2, source.boneCount == target.boneCount else { return nil }
        let last = Int32(length - 1)
        let tracks = zip(source.tracks, target.tracks).map { src, dst -> BoneTrack in
            var s = src.sample(fromFrame)
            var d = dst.sample(toFrame)
            s.replaceSubrange(6...8, with: Self.direction(s))
            d.replaceSubrange(6...8, with: Self.direction(d))
            // The base matrices and the fast flag come from the source only.
            var track = src
            track.curves = (0..<10).map { c in
                KeyCurve(keys: [
                    Key(frame: 0, dt: Float(last), v: s[c], dv: d[c] - s[c]),
                    Key(frame: last, dt: 0, v: d[c], dv: 0),
                ])
            }
            // A bone that does not move is evaluated once. Same result, no per-tick trig.
            track.baked = []
            if s == d { track.baked = [BakedPose(frame: 0, next: .max, mat: track.local(0))] }
            return track
        }
        return TRAAnimation(lastFrame: length - 1, tracks: tracks)
    }

    private static func direction(_ v: [Float]) -> [Float] {
        let d = SwingTwistMath.normalized([v[6], v[7], v[8]])
        return [d.x, d.y, d.z]
    }

    /// Model-space pose `frame` frames into a blend.
    public func blendPose(
        from: String, fromFrame: Float, to: String, toFrame: Float, length: Int, frame: Float
    ) -> [PartTransform] {
        blend(from: from, fromFrame: fromFrame, to: to, toFrame: toFrame, length: length)
            .map { modelPose(of: $0, frame: frame) } ?? []
    }
}
