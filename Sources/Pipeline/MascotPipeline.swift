import Foundation
import PepsiContracts
import PepsiAssets
import PepsiAnim
import PepsiRender
import PepsiBehavior

/// What one tick produced. Coordinates are desktop pixels, top-left origin, y down.
public struct PipelineTick {
    public var effects: [Effect]
    public var changes: FrameChanges
    /// The sprite was re-rendered this tick.
    public var rendered: Bool
    /// The sprite's top-left moved (or the sprite was re-rendered, which may move it too).
    public var moved: Bool
    /// Top-left of `MascotPipeline.sprite`.
    public var origin: ScreenPoint
}

/// One original tick, end to end: Behavior → pose → software rasteriser.
///
/// AppKit-free, so the golden tests run exactly what the app runs. Not thread-safe; drive it
/// from one thread.
public final class MascotPipeline {
    public let assets: AssetBundle
    public let poses: PepsiPoseSource
    public private(set) var engine: PepsiBehaviorEngine
    public let rasterizer = SoftwareRasterizer()
    /// The last rendered sprite. Its buffer is reused between ticks.
    public private(set) var sprite = CroppedSprite()
    public private(set) var origin = ScreenPoint(x: 0, y: 0)
    /// The texture the last render sampled.
    public private(set) var renderedTexture: TextureID?
    public private(set) var renderCount = 0

    private var blendCache: (serial: UInt64, animation: TRAAnimation)?
    private var camera: Camera

    public init(assets: AssetBundle, sizeStep: Int = 5, seed: UInt32) throws {
        self.assets = assets
        poses = try PepsiPoseSource(model: assets.model, traURLs: assets.traURLs, motion: assets.motion)
        var counts: [String: Int] = [:]
        for name in assets.motion.states.keys {
            if let count = poses.frameCount(forState: name) { counts[name] = count }
        }
        engine = try PepsiBehaviorEngine(
            graph: assets.motion, frameCounts: counts, baseSpeed: assets.config.baseSpeed,
            sizeStep: sizeStep, seed: seed)
        camera = Camera(sizeStep: engine.sizeStep, yOffset: Float(assets.config.yOffset))
    }

    public func step(_ input: InputSnapshot) -> PipelineTick {
        // The original remaps the texture at the start of a tick, so a swap made during this
        // tick's Step is first sampled next tick (specs/render.md §2, 0040c0b0).
        let sampled = TextureID(rawValue: engine.motion.textureIndex) ?? .primary
        let effects = engine.step(input)
        let changes = engine.lastChanges

        let motion = engine.motion
        camera.sizeStep = engine.sizeStep
        camera.yawRadians = Float(motion.heading)

        // A pure translation leaves the pixels alone; so does a texture change, until next tick.
        let needsRender = renderedTexture == nil
            || sampled != renderedTexture
            || !changes.isDisjoint(with: [.pose, .size])
        if needsRender {
            rasterizer.renderCropped(
                model: assets.model, transforms: currentPose(), atlas: assets.atlas,
                camera: camera, texture: sampled, into: &sprite)
            renderedTexture = sampled
            renderCount += 1
        }
        let previous = origin
        origin = sprite.screenOrigin(motionX: motion.x, motionY: motion.y, camera: camera)
        return PipelineTick(
            effects: effects, changes: changes, rendered: needsRender,
            moved: needsRender || origin != previous, origin: origin)
    }

    /// Model-space pose for the engine's current motion and frame. The heading goes to the
    /// camera's yaw only, never into these matrices.
    public func currentPose() -> [PartTransform] {
        let motion = engine.motion
        let frame = Float(motion.frame)
        guard motion.motionName == MotionController.interpolationName, let blend = motion.blend else {
            blendCache = nil
            return poses.modelPose(state: motion.motionName, frame: frame)
        }
        if blendCache?.serial != blend.serial {
            guard let animation = poses.blend(
                from: blend.source, fromFrame: blend.sourceFrame,
                to: blend.target, toFrame: blend.targetFrame, length: blend.length)
            else { return poses.modelPose(state: blend.target, frame: 0) }
            blendCache = (blend.serial, animation)
        }
        return poses.modelPose(of: blendCache!.animation, frame: frame)
    }
}
