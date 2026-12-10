import Darwin
import Foundation
import XCTest
import PepsiContracts
import PepsiAssets
import PepsiRender

/// Renders oracle-dumped matrices and compares with the original's sprites. No PepsiAnim.
final class RenderOracleTests: XCTestCase {
    private static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    private struct Frame: Decodable {
        let tick: Int
        let file: String
        let texture: Int
        let heading: Double
        let x, y: Double
        let bounds: [Int]
        let screen: [Int]
    }

    private func loadScene() throws -> (BACModel, TextureAtlas8, [Frame]) {
        let resources = Self.root.appendingPathComponent("assets/blue pepsi")
        let model = try BACLoader.load(url: resources.appendingPathComponent("pepsiman.bac"))
        let atlas = try BMPLoader.loadAtlas(
            primary: resources.appendingPathComponent("pepsi(blue).bmp"),
            alternate: resources.appendingPathComponent("pepsi(blue)2.bmp"))
        let log = try String(
            contentsOf: Self.root.appendingPathComponent("oracle/logs/frames.jsonl"), encoding: .utf8)
        let frames = try log.split(whereSeparator: \.isNewline).map {
            try JSONDecoder().decode(Frame.self, from: Data($0.utf8))
        }
        return (model, atlas, frames)
    }

    private func transforms(_ name: String) throws -> [PartTransform] {
        let data = try Data(contentsOf: Self.root.appendingPathComponent("oracle/poses/\(name)"))
        let f: [Float] = data.withUnsafeBytes { raw in
            (0..<raw.count / 4).map {
                Float(bitPattern: UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: $0 * 4, as: UInt32.self)))
            }
        }
        return stride(from: 0, to: f.count, by: 12).map { i in
            PartTransform(
                m00: f[i], m01: f[i + 1], m02: f[i + 2], m03: f[i + 3],
                m10: f[i + 4], m11: f[i + 5], m12: f[i + 6], m13: f[i + 7],
                m20: f[i + 8], m21: f[i + 9], m22: f[i + 10], m23: f[i + 11])
        }
    }

    /// Every captured tick, through both supported transform conventions.
    func testEveryFrameMatchesOracle() throws {
        let (model, atlas, frames) = try loadScene()
        XCTAssertEqual(frames.count, 300)
        let rasterizer = SoftwareRasterizer()

        for useModelMatrices in [false, true] {
            var sprite = CroppedSprite()
            var exact = 0, mismatched = 0, compared = 0, pixels = 0, worst = 0
            var worstFile = "-"
            for frame in frames {
                let pose = try transforms(frame.file + (useModelMatrices ? ".model.bin" : ".bin"))
                let camera = Camera(
                    sizeStep: 5, yOffset: -60, yawRadians: useModelMatrices ? Float(frame.heading) : 0)
                rasterizer.renderCropped(
                    model: model, transforms: pose, atlas: atlas, camera: camera,
                    texture: frame.texture == 0 ? .primary : .alternateExpression, into: &sprite)

                let b = sprite.bounds
                XCTAssertEqual([b.minX, b.minY, b.maxX, b.maxY], frame.bounds, "bounds, tick \(frame.tick)")
                let origin = sprite.screenOrigin(motionX: frame.x, motionY: frame.y, camera: camera)
                // The log's `screen` is where the camera axis lands, not the sprite's corner.
                XCTAssertEqual([Int(origin.x) - b.minX, Int(origin.y) - b.minY], frame.screen,
                               "origin, tick \(frame.tick)")

                let golden = Self.root.appendingPathComponent("oracle/goldens/\(frame.file).png")
                guard let count = compareFrameBuffer(
                    sprite.buffer, againstPNG: golden, maxAllowedMismatchedPixels: 0)
                else { continue }
                compared += 1
                pixels += sprite.buffer.width * sprite.buffer.height
                mismatched += count
                if count == 0 { exact += 1 }
                if count > worst { (worst, worstFile) = (count, frame.file) }
            }
            print("RENDER-ORACLE \(useModelMatrices ? "model+yaw" : "world"): \(exact)/\(compared) frames exact, "
                + "\(mismatched) mismatched of \(pixels) pixels, worst \(worst) (\(worstFile))")
            XCTAssertEqual(compared, frames.count)
        }
    }

    /// Swapping the expression patches the cached texture and swapping back restores it.
    func testAlternateExpressionMatchesFullTexture() throws {
        let (model, atlas, frames) = try loadScene()
        let full = try BMPLoader.load(
            url: Self.root.appendingPathComponent("assets/blue pepsi/pepsi(blue)2.bmp"))
        let pose = try transforms(frames[0].file + ".model.bin")
        let patched = SoftwareRasterizer()
        var visibleSwaps = 0

        // Turn all the way round so that the face is in view for some of the angles.
        for eighth in 0..<8 {
            let camera = Camera(sizeStep: 5, yOffset: -60, yawRadians: Float(eighth) * .pi / 4)
            func draw(_ r: SoftwareRasterizer, _ a: TextureAtlas8, _ id: TextureID) -> [UInt8] {
                r.renderCropped(model: model, transforms: pose, atlas: a, camera: camera, texture: id).buffer.indices
            }
            let primary = draw(patched, atlas, .primary)
            let alternate = draw(patched, atlas, .alternateExpression)
            if primary != alternate { visibleSwaps += 1 }
            XCTAssertTrue(alternate == draw(SoftwareRasterizer(), full, .primary), "patched != full, \(eighth)")
            XCTAssertTrue(draw(patched, atlas, .primary) == primary, "not restored, \(eighth)")
        }
        XCTAssertGreaterThan(visibleSwaps, 0)
    }

    /// The fixed-stage `Rasterizer` entry point is the cropped sprite, translated.
    func testStageRenderingMatchesCroppedAtEverySize() throws {
        let (model, atlas, frames) = try loadScene()
        let pose = try transforms(frames[40].file + ".bin")
        let rasterizer = SoftwareRasterizer()
        for step in 1...5 {
            let size = RenderSizeStep(step: step)
            let camera = Camera(sizeStep: step, yOffset: -60, yawRadians: 0)
            let sprite = rasterizer.renderCropped(model: model, transforms: pose, atlas: atlas, camera: camera)
            var stage = FrameBuffer8(width: size.surfaceWidth, height: size.surfaceHeight, palette: [])
            rasterizer.render(
                model: model, transforms: pose, atlas: atlas, camera: camera, texture: .primary, into: &stage)

            var expected = [UInt8](repeating: 0, count: stage.indices.count)
            let left = stage.width / 2 + sprite.bounds.minX, top = stage.height / 2 + sprite.bounds.minY
            for y in 0..<sprite.buffer.height {
                for x in 0..<sprite.buffer.width {
                    expected[(top + y) * stage.width + left + x] = sprite.buffer.indices[y * sprite.buffer.width + x]
                }
            }
            XCTAssertEqual(stage.indices, expected, "step \(step)")
            XCTAssertTrue(zip(stage.indices, stage.mask).allSatisfy { ($0 != 0) == ($1 == 255) })
        }
        XCTAssertEqual((1...5).map { RenderSizeStep(step: $0).surfaceWidth }, [448, 576, 640, 704, 800])
        XCTAssertEqual((1...5).map { RenderSizeStep(step: $0).surfaceHeight }, [280, 360, 400, 440, 500])
        XCTAssertEqual(RenderSizeStep(step: 5).focal, 734.212158203125)
    }

    func testBenchmark() throws {
        let (model, atlas, frames) = try loadScene()
        let poses = try frames.map { try transforms($0.file + ".bin") }
        let camera = Camera(sizeStep: 5, yOffset: -60, yawRadians: 0)
        let rasterizer = SoftwareRasterizer()
        #if DEBUG
        let count = 1_000
        let build = "debug"
        #else
        let count = 10_000
        let build = "release"
        #endif

        var stage = FrameBuffer8(width: 800, height: 500, palette: [])
        var sprite = CroppedSprite()
        func drawStage(_ i: Int) {
            rasterizer.render(model: model, transforms: poses[i % poses.count], atlas: atlas,
                              camera: camera, texture: .primary, into: &stage)
        }
        func drawCropped(_ i: Int) {
            rasterizer.renderCropped(model: model, transforms: poses[i % poses.count], atlas: atlas,
                                     camera: camera, into: &sprite)
        }
        drawStage(0) // warm the caches
        drawCropped(0)

        for (name, draw) in [("stage 800x500", drawStage), ("cropped", drawCropped)] {
            let start = DispatchTime.now().uptimeNanoseconds
            for i in 0..<count { draw(i) }
            let micros = Double(DispatchTime.now().uptimeNanoseconds - start) / 1000 / Double(count)
            print(String(format: "RENDER-BENCH %@ %@: %.1f us/frame over %d frames", build, name, micros, count))
        }

        let allocations = countAllocations { for i in 0..<300 { drawStage(i) } }
        print("RENDER-ALLOC stage: \(allocations.map(String.init) ?? "unavailable") allocations in 300 frames")
        #if !DEBUG
        XCTAssertEqual(allocations ?? 0, 0)
        #endif
    }
}

private typealias MallocLogger = @convention(c) (UInt32, UInt, UInt, UInt, UInt, UInt32) -> Void
nonisolated(unsafe) private var allocationCount = 0
nonisolated(unsafe) private var countedThread: pthread_t?

/// Counts this thread's heap allocations through libmalloc's logging hook.
private func countAllocations(_ body: () -> Void) -> Int? {
    guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "malloc_logger") else { return nil }
    let hook = symbol.assumingMemoryBound(to: MallocLogger?.self)
    let previous = hook.pointee
    countedThread = pthread_self()
    allocationCount = 0
    hook.pointee = { type, _, _, _, _, _ in
        // Bit 1 marks an allocation (including the allocating half of realloc).
        if type & 2 != 0, pthread_self() == countedThread { allocationCount += 1 }
    }
    body()
    hook.pointee = previous
    return allocationCount
}
