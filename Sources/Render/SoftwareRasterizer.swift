import Foundation
import PepsiContracts

/// Derived projection and surface parameters for one of the five size steps (`specs/render.md` §3.4).
public struct RenderSizeStep: Sendable, Equatable {
    public static let scales: [Double] = [1.4, 1.8, 2.0, 2.2, 2.5]

    public let scale: Double
    /// Sprite surface limits; a larger sprite is cropped at the right and bottom.
    public let surfaceWidth: Int
    public let surfaceHeight: Int
    public let focal: Float

    /// `step` is 1...5; out-of-range values are clamped.
    public init(step: Int) {
        scale = Self.scales[min(max(step, 1), Self.scales.count) - 1]
        surfaceWidth = (Int(scale * 320) + 3) & ~3
        surfaceHeight = Int(scale * 200)
        let width = Float(Int(scale * 700))
        let fov: Float = 1.7453293 // 100 degrees
        focal = Float(Double(width) * 0.5 / tan(Double(fov) * 0.5))
    }
}

/// Bounds of the inserted vertices, in pixels relative to the camera axis, y down.
/// `maxX`/`maxY` are exclusive.
public struct SpriteBounds: Sendable, Equatable {
    public var minX, minY, maxX, maxY: Int

    public init(minX: Int, minY: Int, maxX: Int, maxY: Int) {
        (self.minX, self.minY, self.maxX, self.maxY) = (minX, minY, maxX, maxY)
    }
}

/// A tight-cropped sprite, matching the original's visible `min(w,W) x min(h,H)` output.
public struct CroppedSprite: Sendable {
    public var buffer: FrameBuffer8
    public var bounds: SpriteBounds

    public init() {
        buffer = FrameBuffer8(width: 0, height: 0, palette: [])
        bounds = SpriteBounds(minX: 0, minY: 0, maxX: 0, maxY: 0)
    }

    /// Top-left of the sprite in the original's y-down desktop space (§3.5).
    /// `motionX`/`motionY` is the character position (roughly the foot point).
    public func screenOrigin(motionX: Double, motionY: Double, camera: Camera) -> ScreenPoint {
        let scale = RenderSizeStep(step: camera.sizeStep).scale
        let offsetY = Int(Double(camera.yOffset) * scale)
        return ScreenPoint(
            x: Double(Int(motionX) + bounds.minX),
            y: Double(Int(motionY) + offsetY + bounds.minY))
    }
}

/// Port of the original painter-sorted, affine, 8-bit rasteriser (`specs/render.md`).
///
/// `transforms` are per-part matrices. `camera.yawRadians` is applied as a further rotation about
/// world Y, so pass either world matrices with yaw 0, or model matrices with yaw = heading
/// (the original's compose order).
///
/// All scratch storage is reused: after the first frame for a model and atlas, `render` does not
/// allocate. Switching `texture` patches the one bordered texture in place. The original shows a
/// texture swap one tick late; that timing is the caller's job.
public final class SoftwareRasterizer: Rasterizer, @unchecked Sendable {
    private static let bucketCount = 5000
    private static let zMin: Float = 1000
    private static let zMax: Float = 6000

    private struct Face {
        var count: Int
        /// Global vertex indices and UVs; quads are stored as (a, b, d, c).
        var v: (Int, Int, Int, Int)
        var u: (Int32, Int32, Int32, Int32)
        var t: (Int32, Int32, Int32, Int32)
        var doubleSided: Bool
        var keyed: Bool
    }

    private struct ScreenVertex {
        var x: Int32
        var y: Int32
        var z: Float
    }

    private let lock = NSLock()

    // Geometry cache.
    private var parts: [BACPart] = []
    private var faces: [Face] = []
    private var partFaceEnd: [Int] = []
    private var projected: [ScreenVertex] = []

    // Painter buckets: intrusive lists of face indices.
    private var bucketHead = [Int32](repeating: -1, count: SoftwareRasterizer.bucketCount)
    private var nextFace: [Int32] = []

    // Texture cache: LUT-remapped copy with a 2-pixel zero border.
    private var sourcePixels: [UInt8] = []
    private var sourcePatches: [TexturePatch8] = []
    private var sourcePalette: [BGRA8] = []
    private var currentTexture = TextureID.primary
    private var texels: [UInt8] = []
    private var texturePitch = 0
    private var displayColors: [BGRA8] = []

    /// Scratch surface for cropped rendering, sized for the largest step.
    private var surface: [UInt8]

    public init() {
        let largest = RenderSizeStep(step: 5)
        surface = [UInt8](repeating: 0, count: largest.surfaceWidth * largest.surfaceHeight)
    }

    /// The 256-entry colour table the output indices refer to (§6.3): BMP colour `i` is at `i + 1`.
    public static func displayPalette(for atlas: TextureAtlas8) -> [BGRA8] {
        var table = [BGRA8](repeating: BGRA8(r: 0, g: 0, b: 0), count: 256)
        for i in 0..<min(atlas.palette.count, 254) { table[i + 1] = atlas.palette[i] }
        table[255] = BGRA8(r: 255, g: 255, b: 255)
        return table
    }

    // MARK: - Entry points

    /// Fixed-stage rendering: the camera axis lands at `(buffer.width / 2, buffer.height / 2)`
    /// whatever the pose, and drawing is clipped to the buffer.
    public func render(
        model: BACModel,
        transforms: [PartTransform],
        atlas: TextureAtlas8,
        camera: Camera,
        texture: TextureID,
        into buffer: inout FrameBuffer8
    ) {
        lock.lock()
        defer { lock.unlock() }
        prepare(model: model, atlas: atlas, texture: texture)
        _ = buildBuckets(transforms: transforms, camera: camera)

        buffer.palette = displayColors
        let width = buffer.width, height = buffer.height
        guard width > 0, height > 0 else { return }
        let x0 = Int32(-(width / 2)), y0 = Int32(-(height / 2))
        buffer.indices.withUnsafeMutableBufferPointer { pixels in
            pixels.update(repeating: 0)
            drawBuckets(into: pixels, pitch: width,
                        clipX: x0..<x0 + Int32(width), clipY: y0..<y0 + Int32(height))
            buffer.mask.withUnsafeMutableBufferPointer { mask in
                for i in 0..<pixels.count { mask[i] = pixels[i] != 0 ? 255 : 0 }
            }
        }
    }

    /// Renders the sprite cropped to its projected bounds. `sprite.buffer` is reallocated only
    /// when the cropped size changes.
    public func renderCropped(
        model: BACModel,
        transforms: [PartTransform],
        atlas: TextureAtlas8,
        camera: Camera,
        texture: TextureID = .primary,
        into sprite: inout CroppedSprite
    ) {
        lock.lock()
        defer { lock.unlock() }
        prepare(model: model, atlas: atlas, texture: texture)
        let bounds = buildBuckets(transforms: transforms, camera: camera)
        let step = RenderSizeStep(step: camera.sizeStep)
        let pitch = step.surfaceWidth
        let width = min(bounds.maxX - bounds.minX, pitch)
        let height = min(bounds.maxY - bounds.minY, step.surfaceHeight)

        if sprite.buffer.width != width || sprite.buffer.height != height {
            sprite.buffer = FrameBuffer8(width: width, height: height, palette: displayColors)
        }
        sprite.buffer.palette = displayColors
        sprite.bounds = bounds

        let clipX = Int32(bounds.minX)..<Int32(bounds.minX + pitch)
        let clipY = Int32(bounds.minY)..<Int32(bounds.minY + step.surfaceHeight)
        surface.withUnsafeMutableBufferPointer { dib in
            UnsafeMutableBufferPointer(rebasing: dib[0..<height * pitch]).update(repeating: 0)
            drawBuckets(into: dib, pitch: pitch, clipX: clipX, clipY: clipY)
            sprite.buffer.indices.withUnsafeMutableBufferPointer { out in
                sprite.buffer.mask.withUnsafeMutableBufferPointer { mask in
                    for y in 0..<height {
                        for x in 0..<width {
                            let index = dib[y * pitch + x]
                            out[y * width + x] = index
                            mask[y * width + x] = index != 0 ? 255 : 0
                        }
                    }
                }
            }
        }
    }

    public func renderCropped(
        model: BACModel,
        transforms: [PartTransform],
        atlas: TextureAtlas8,
        camera: Camera,
        texture: TextureID = .primary
    ) -> CroppedSprite {
        var sprite = CroppedSprite()
        renderCropped(model: model, transforms: transforms, atlas: atlas,
                      camera: camera, texture: texture, into: &sprite)
        return sprite
    }

    // MARK: - Caches

    private func prepare(model: BACModel, atlas: TextureAtlas8, texture: TextureID) {
        // Array `==` returns at once for shared storage, so the usual per-frame cost is nil.
        if parts != model.parts { cacheGeometry(model) }
        if sourcePixels != atlas.pixels || sourcePatches != atlas.alternatePatches
            || sourcePalette != atlas.palette {
            cacheTexture(atlas)
        }
        if currentTexture != texture { apply(texture) }
    }

    private func cacheGeometry(_ model: BACModel) {
        parts = model.parts
        faces.removeAll()
        partFaceEnd.removeAll()
        var base = 0
        for part in parts {
            for face in part.faces {
                let c = face.corners
                let quad = c.count == 4
                let a = c[0], b = c[1]
                let third = quad ? c[3] : c[2]
                let fourth = c[2] // unused for triangles
                func vertex(_ k: BACCorner) -> Int { base + Int(k.vertexIndex) }
                func signed(_ value: UInt16) -> Int32 { Int32(Int16(bitPattern: value)) }
                let flags = ~Int32(Int16(bitPattern: face.materialWord))
                faces.append(Face(
                    count: c.count,
                    v: (vertex(a), vertex(b), vertex(third), vertex(fourth)),
                    u: (signed(a.u), signed(b.u), signed(third.u), signed(fourth.u)),
                    t: (signed(a.v), signed(b.v), signed(third.v), signed(fourth.v)),
                    doubleSided: flags & 1 != 0,
                    keyed: flags & 2 != 0))
            }
            partFaceEnd.append(faces.count)
            base += part.vertices.count
        }
        projected = [ScreenVertex](repeating: ScreenVertex(x: 0, y: 0, z: 0), count: base)
        nextFace = [Int32](repeating: -1, count: faces.count)
    }

    @inline(__always)
    private static func remap(_ source: UInt8) -> UInt8 {
        source == 0 ? 0 : UInt8(min(Int(source) + 1, 254))
    }

    private func cacheTexture(_ atlas: TextureAtlas8) {
        sourcePixels = atlas.pixels
        sourcePatches = atlas.alternatePatches
        sourcePalette = atlas.palette
        displayColors = Self.displayPalette(for: atlas)
        currentTexture = .primary
        // Source pitch is the width rounded up to 4; the border adds 4 more (§6.2).
        texturePitch = ((atlas.width + 3) & ~3) + 4
        texels = [UInt8](repeating: 0, count: texturePitch * (atlas.height + 4))
        for y in 0..<atlas.height {
            for x in 0..<atlas.width {
                texels[(y + 2) * texturePitch + x + 2] = Self.remap(sourcePixels[y * atlas.width + x])
            }
        }
    }

    private func apply(_ texture: TextureID) {
        currentTexture = texture
        // The atlas width is not stored separately: recover it from the pixel count.
        let height = texels.count / texturePitch - 4
        let width = sourcePixels.count / height
        for patch in sourcePatches {
            for row in 0..<patch.height {
                for column in 0..<patch.width {
                    let x = patch.x + column, y = patch.y + row
                    let source = texture == .primary
                        ? sourcePixels[y * width + x]
                        : patch.indices[row * patch.width + column]
                    texels[(y + 2) * texturePitch + x + 2] = Self.remap(source)
                }
            }
        }
    }

    // MARK: - Projection and painter sort

    /// Projects every part, culls, and files each surviving face under its depth bucket.
    private func buildBuckets(transforms: [PartTransform], camera: Camera) -> SpriteBounds {
        bucketHead.withUnsafeMutableBufferPointer { $0.update(repeating: -1) }

        let focal = RenderSizeStep(step: camera.sizeStep).focal
        let cosine = Float(cos(Double(camera.yawRadians)))
        let sine = Float(sin(Double(camera.yawRadians)))

        var minX = Int32(0x7fff), minY = Int32(0x7fff)
        var maxX = Int32(-0x8000), maxY = Int32(-0x8000)
        var vertexBase = 0
        var faceStart = 0

        projected.withUnsafeMutableBufferPointer { out in
            for partIndex in 0..<min(parts.count, transforms.count) {
                let m = Self.viewTransform(transforms[partIndex], cosine: cosine, sine: sine)
                let vertices = parts[partIndex].vertices
                for i in 0..<vertices.count {
                    out[vertexBase + i] = Self.project(vertices[i], m, focal: focal)
                }
                vertexBase += vertices.count

                for faceIndex in faceStart..<partFaceEnd[partIndex] {
                    let face = faces[faceIndex]
                    let a = out[face.v.0], b = out[face.v.1], c = out[face.v.2]
                    if !face.doubleSided {
                        let cross = (a.y &- b.y) &* (c.x &- b.x) &+ (c.y &- b.y) &* (b.x &- a.x)
                        if cross <= 0 { continue }
                    }
                    let d = face.count == 4 ? out[face.v.3] : a
                    let near = min(min(a.z, b.z), min(c.z, d.z))
                    let far = max(max(a.z, b.z), max(c.z, d.z))
                    let key = Float((Double(near) + Double(far)) * 0.5)
                    guard key >= Self.zMin, key < Self.zMax else { continue }

                    // `d` repeats `a` for triangles, so it never widens the bounds.
                    minX = min(minX, a.x, min(b.x, c.x, d.x))
                    minY = min(minY, a.y, min(b.y, c.y, d.y))
                    maxX = max(maxX, a.x, max(b.x, c.x, d.x))
                    maxY = max(maxY, a.y, max(b.y, c.y, d.y))

                    let bucket = Int(key - Self.zMin)
                    nextFace[faceIndex] = bucketHead[bucket]
                    bucketHead[bucket] = Int32(faceIndex)
                }
                faceStart = partFaceEnd[partIndex]
            }
        }

        if maxX == -0x8000 {
            return SpriteBounds(minX: -100, minY: -100, maxX: -99, maxY: -99)
        }
        return SpriteBounds(minX: Int(minX), minY: Int(minY), maxX: Int(maxX), maxY: Int(maxY))
    }

    /// `VM · PM`, where `VM = V · RotY(yaw)` and `V` maps `(X, Y, Z)` to `(-X, Y - 600, 3000 - Z)`.
    @inline(__always)
    private static func viewTransform(_ p: PartTransform, cosine: Float, sine: Float) -> PartTransform {
        let c = Double(cosine), s = Double(sine)
        // VM.R = diag(-1,1,-1) · RotY = [[-c,0,-s],[0,1,0],[s,0,-c]]
        func x(_ a: Float, _ b: Float) -> Float { Float(-c * Double(a) - s * Double(b)) }
        func z(_ a: Float, _ b: Float) -> Float { Float(s * Double(a) - c * Double(b)) }
        return PartTransform(
            m00: x(p.m00, p.m20), m01: x(p.m01, p.m21), m02: x(p.m02, p.m22), m03: x(p.m03, p.m23),
            m10: p.m10, m11: p.m11, m12: p.m12, m13: Float(Double(p.m13) - 600),
            m20: z(p.m00, p.m20), m21: z(p.m01, p.m21), m22: z(p.m02, p.m22),
            m23: Float(s * Double(p.m03) - c * Double(p.m23) + 3000))
    }

    /// §3.3, keeping the original's summation order and float/double rounding points.
    @inline(__always)
    private static func project(_ v: BACVertex, _ m: PartTransform, focal: Float) -> ScreenVertex {
        let x = Double(v.x), y = Double(v.y), z = Double(v.z)
        let viewX = Float(((Double(m.m01) * y + Double(m.m02) * z) + Double(m.m00) * x) + Double(m.m03))
        let viewY = Float(((Double(m.m12) * z + Double(m.m10) * x) + Double(m.m11) * y) + Double(m.m13))
        let viewZ = Float(((Double(m.m20) * x + Double(m.m21) * y) + Double(m.m22) * z) + Double(m.m23))
        let s = focal / viewZ
        return ScreenVertex(
            x: truncate(Double(s) * Double(viewX)),
            y: 0 &- truncate(Double(s) * Double(viewY)),
            z: viewZ)
    }

    /// Truncation toward zero that cannot trap on degenerate input.
    @inline(__always)
    private static func truncate(_ value: Double) -> Int32 {
        abs(value) < 1_000_000 ? Int32(value) : 0
    }

    // MARK: - Rasteriser

    private struct Target {
        let pixels: UnsafeMutablePointer<UInt8>
        let pitch: Int
        let x0, x1, y0, y1: Int32
        let texels: UnsafePointer<UInt8>
        let texelCount: Int
        let texturePitch: Int
    }

    private struct Corner {
        var x, y, u, v: Int32
    }

    /// Far to near; within a bucket, the last face inserted is drawn first.
    private func drawBuckets(
        into pixels: UnsafeMutableBufferPointer<UInt8>,
        pitch: Int,
        clipX: Range<Int32>,
        clipY: Range<Int32>
    ) {
        texels.withUnsafeBufferPointer { texture in
            let target = Target(
                pixels: pixels.baseAddress!, pitch: pitch,
                x0: clipX.lowerBound, x1: clipX.upperBound,
                y0: clipY.lowerBound, y1: clipY.upperBound,
                texels: texture.baseAddress!, texelCount: texture.count, texturePitch: texturePitch)
            projected.withUnsafeBufferPointer { points in
                faces.withUnsafeBufferPointer { faces in
                    for bucket in stride(from: Self.bucketCount - 1, through: 0, by: -1) {
                        var next = bucketHead[bucket]
                        while next >= 0 {
                            let face = faces[Int(next)]
                            next = nextFace[Int(next)]
                            func corner(_ v: Int, _ u: Int32, _ t: Int32) -> Corner {
                                Corner(x: points[v].x, y: points[v].y, u: u, v: t)
                            }
                            let p0 = corner(face.v.0, face.u.0, face.t.0)
                            let p1 = corner(face.v.1, face.u.1, face.t.1)
                            let p2 = corner(face.v.2, face.u.2, face.t.2)
                            Self.triangle(p0, p1, p2, keyed: face.keyed, target)
                            if face.count == 4 {
                                let p3 = corner(face.v.3, face.u.3, face.t.3)
                                Self.triangle(p1, p2, p3, keyed: face.keyed, target)
                            }
                        }
                    }
                }
            }
        }
    }

    /// 16.16 fixed-point affine triangle (§5). All arithmetic wraps like the original's Int32.
    private static func triangle(_ p0: Corner, _ p1: Corner, _ p2: Corner, keyed: Bool, _ t: Target) {
        @inline(__always) func outcode(_ q: Corner) -> Int {
            (q.x < t.x0 ? 1 : q.x >= t.x1 ? 2 : 0) | (q.y < t.y0 ? 4 : q.y >= t.y1 ? 8 : 0)
        }
        if outcode(p0) & outcode(p1) & outcode(p2) != 0 { return }

        // Sort by y with the original's exact tie rules.
        let top, mid, bot: Corner
        if !(p1.y < p0.y || p2.y < p0.y) {
            top = p0
            if p2.y < p1.y { bot = p1; mid = p2 } else { bot = p2; mid = p1 }
        } else if p2.y < p1.y {
            top = p2
            if p0.y <= p1.y { bot = p1; mid = p0 } else { mid = p1; bot = p0 }
        } else {
            top = p1
            if p0.y <= p2.y { bot = p2; mid = p0 } else { mid = p2; bot = p0 }
        }

        var y = top.y
        if bot.y == y { return }

        let height = bot.y &- y
        let dxL = ((bot.x &- top.x) &<< 16) / height
        var xL = (top.x &<< 16) &+ 0x8000
        let duL = ((bot.u &- top.u) &<< 16) / height
        let dvL = ((bot.v &- top.v) &<< 16) / height
        var uL = (top.u &<< 16) &+ 0x8000
        var vL = (top.v &<< 16) &+ 0x8000

        // Horizontal gradients, measured once at the middle row.
        let upper = mid.y &- y
        let ex = (mid.x &- top.x) &<< 16
        let eu = (mid.u &- top.u) &<< 16
        let ev = (mid.v &- top.v) &<< 16
        var width = (ex &- dxL &* upper &+ 0x8000) >> 16
        if width == 0 { return }
        if width < 0 { width = 0 &- width }
        if width < 5 { width = 4 }
        let dudx = (eu &- duL &* upper) / width
        let dvdx = (ev &- dvL &* upper) / width

        if upper > 0 {
            let dxS = ex / upper, duS = eu / upper, dvS = ev / upper
            var xS = xL
            if dxL < dxS {
                for _ in 0..<upper {
                    span(y, xL >> 16, xS >> 16, uL, vL, dudx, dvdx, keyed, t)
                    y &+= 1; xL &+= dxL; xS &+= dxS; uL &+= duL; vL &+= dvL
                }
            } else {
                // Long edge on the right. uL/vL are deliberately not advanced here.
                var uS = uL, vS = vL
                for _ in 0..<upper {
                    span(y, xS >> 16, xL >> 16, uS, vS, 0 &- dudx, 0 &- dvdx, keyed, t)
                    y &+= 1; xL &+= dxL; xS &+= dxS; uS &+= duS; vS &+= dvS
                }
            }
        }

        let lower = bot.y &- mid.y
        if lower == 0 { return }
        let dxS = ((bot.x &- mid.x) &<< 16) / lower
        var xS = (mid.x &<< 16) &+ 0x8000
        if dxS < dxL {
            while y < bot.y {
                span(y, xL >> 16, xS >> 16, uL, vL, dudx, dvdx, keyed, t)
                y &+= 1; xL &+= dxL; xS &+= dxS; uL &+= duL; vL &+= dvL
            }
        } else {
            let duS = ((bot.u &- mid.u) &<< 16) / lower
            let dvS = ((bot.v &- mid.v) &<< 16) / lower
            var uS = (mid.u &<< 16) &+ 0x8000, vS = (mid.v &<< 16) &+ 0x8000
            while y < bot.y {
                span(y, xS >> 16, xL >> 16, uS, vS, 0 &- dudx, 0 &- dvdx, keyed, t)
                y &+= 1; xL &+= dxL; xS &+= dxS; uS &+= duS; vS &+= dvS
            }
        }
    }

    /// One row, `[from, to)`. `du`/`dv` already carry the walking direction's sign.
    @inline(__always)
    private static func span(
        _ y: Int32, _ from: Int32, _ to: Int32, _ u0: Int32, _ v0: Int32,
        _ du: Int32, _ dv: Int32, _ keyed: Bool, _ t: Target
    ) {
        guard y >= t.y0, y < t.y1 else { return }
        var x = from, u = u0, v = v0
        if x < t.x0 {
            let skipped = t.x0 &- x
            u &+= du &* skipped
            v &+= dv &* skipped
            x = t.x0
        }
        let end = min(to, t.x1)
        guard x < end else { return }
        var out = t.pixels + (Int(y &- t.y0) &* t.pitch &+ Int(x &- t.x0))
        for _ in x..<end {
            let offset = Int(v >> 16) &* t.texturePitch &+ Int(u >> 16)
            let texel = UInt(bitPattern: offset) < UInt(t.texelCount) ? t.texels[offset] : 0
            if !keyed || texel != 0 { out.pointee = texel }
            out += 1
            u &+= du
            v &+= dv
        }
    }
}
