import Foundation
import XCTest
import PepsiContracts
import PepsiAssets
import PepsiRender
import PepsiBehavior
import PepsiPipeline
import PepsiShell

/// The whole app minus AppKit: Behavior → Anim → Render from the initial state alone.
/// Nothing from the oracle is injected except its desktop: 1024x768, the cursor pinned at
/// (0, 0), Active mode, +40 ms per tick, rand seed 1.
final class EndToEndOracleTests: XCTestCase {
    private static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    private static let desktop = ScreenRect(x: 0, y: 0, width: 1024, height: 768)

    private struct Frame: Decodable {
        let tick: Int
        let file: String
        let texture: Int
        let bounds: [Int]
        let screen: [Int]
    }

    private func loadFrames() throws -> [Frame] {
        try String(contentsOf: Self.root.appendingPathComponent("oracle/logs/frames.jsonl"), encoding: .utf8)
            .split(whereSeparator: \.isNewline)
            .map { try JSONDecoder().decode(Frame.self, from: Data($0.utf8)) }
    }

    private func makePipeline() throws -> MascotPipeline {
        try MascotPipeline(
            assets: try AssetBundle.load(directory: Self.root.appendingPathComponent("assets")),
            sizeStep: 5, seed: 1)
    }

    private func input(
        tick: UInt64, command: Character? = nil, cursor: ScreenPoint = ScreenPoint(x: 0, y: 0)
    ) -> InputSnapshot {
        InputSnapshot(
            tick: tick, nowMs: 100_000 + (tick - 1) * 40, mode: .active, cursor: cursor,
            trickCommand: command, screenBounds: Self.desktop)
    }

    func testEveryOracleTickFromInitialStateAlone() throws {
        let frames = try loadFrames()
        XCTAssertEqual(frames.count, 300)
        let pipeline = try makePipeline()

        var exact = 0, compared = 0, mismatched = 0, pixels = 0, skipped = 0
        var worst = (count: 0, file: "-")
        for frame in frames {
            let result = pipeline.step(input(tick: UInt64(frame.tick)))
            if !result.rendered { skipped += 1 }
            let at = "tick \(frame.tick)"
            XCTAssertEqual(pipeline.renderedTexture?.rawValue, frame.texture, at)

            let b = pipeline.sprite.bounds
            XCTAssertEqual([b.minX, b.minY, b.maxX, b.maxY], frame.bounds, "bounds, \(at)")
            // The log's `screen` is where the camera axis lands, not the sprite's corner.
            XCTAssertEqual([Int(result.origin.x) - b.minX, Int(result.origin.y) - b.minY], frame.screen,
                           "origin, \(at)")

            let golden = Self.root.appendingPathComponent("oracle/goldens/\(frame.file).png")
            guard let count = compareFrameBuffer(
                pipeline.sprite.buffer, againstPNG: golden, maxAllowedMismatchedPixels: 0)
            else { continue }
            compared += 1
            pixels += pipeline.sprite.buffer.width * pipeline.sprite.buffer.height
            mismatched += count
            if count == 0 { exact += 1 }
            if count > worst.count { worst = (count, frame.file) }
        }
        print("END-TO-END: \(exact)/\(compared) frames exact, \(mismatched) mismatched of \(pixels) pixels, "
            + "worst \(worst.count) (\(worst.file)), \(pipeline.renderCount) renders, \(skipped) ticks skipped")
        XCTAssertEqual(compared, 300)
        XCTAssertEqual(exact, 300)
        XCTAssertEqual(mismatched, 0)
    }

    /// `ac8` swaps to the alternate face. The sprite must keep the old face for exactly the
    /// tick of the swap and show the new one from the next tick.
    func testTextureSwapIsShownOneTickLate() throws {
        let pipeline = try makePipeline()
        var tick: UInt64 = 0
        func step(_ command: Character? = nil) -> PipelineTick {
            tick += 1
            return pipeline.step(input(tick: tick, command: command, cursor: ScreenPoint(x: 250, y: 250)))
        }
        for _ in 0..<60 { _ = step() }   // walk to the cursor and stand
        _ = step("s")

        var swapTick: UInt64?
        for _ in 0..<200 where swapTick == nil {
            let result = step()
            if result.effects.contains(.setTexture(.alternateExpression)) {
                swapTick = tick
                XCTAssertEqual(pipeline.engine.motion.textureIndex, 1)
                XCTAssertEqual(pipeline.renderedTexture, .primary, "the swap tick still shows the old face")
                XCTAssertEqual(pipeline.sprite.buffer.indices, render(pipeline, .primary))
            }
        }
        XCTAssertNotNil(swapTick)
        let next = step()
        XCTAssertTrue(next.rendered)
        XCTAssertEqual(pipeline.renderedTexture, .alternateExpression)
        XCTAssertEqual(pipeline.sprite.buffer.indices, render(pipeline, .alternateExpression))
        XCTAssertNotEqual(render(pipeline, .primary), render(pipeline, .alternateExpression),
                          "the face must be visible for this check to mean anything")
    }

    /// A static pose with no movement must cost nothing: no render, no move.
    func testStaticCanNeedsNoRedraw() throws {
        let pipeline = try makePipeline()
        var tick: UInt64 = 0
        func step(_ command: Character? = nil) -> PipelineTick {
            tick += 1
            return pipeline.step(input(tick: tick, command: command, cursor: ScreenPoint(x: 250, y: 250)))
        }
        for _ in 0..<60 { _ = step() }
        _ = step("c")
        for _ in 0..<300 where pipeline.engine.motion.motionName != "ac9" { _ = step() }
        XCTAssertEqual(pipeline.engine.motion.motionName, "ac9")
        _ = step()
        let before = pipeline.renderCount
        var idle = 0
        for _ in 0..<20 {
            let result = step()
            if result.changes.isEmpty {
                idle += 1
                XCTAssertFalse(result.rendered)
                XCTAssertFalse(result.moved)
            }
        }
        XCTAssertGreaterThan(idle, 0)
        XCTAssertEqual(pipeline.renderCount - before, 20 - idle)
    }

    /// Per-tick cost of the whole pipeline, split into pose evaluation and the rest.
    func testPipelineBenchmark() throws {
        let pipeline = try makePipeline()
        #if DEBUG
        let ticks: UInt64 = 300
        let build = "debug"
        #else
        let ticks: UInt64 = 3000
        let build = "release"
        #endif
        var poseNanoseconds: UInt64 = 0
        let start = DispatchTime.now().uptimeNanoseconds
        for tick in 1...ticks {
            // Keep the target moving so the character keeps walking and turning.
            let angle = Double(tick) * 0.02
            _ = pipeline.step(input(tick: tick, cursor: ScreenPoint(x: 512 + 300 * cos(angle), y: 384 + 250 * sin(angle))))
            let poseStart = DispatchTime.now().uptimeNanoseconds
            _ = pipeline.currentPose()
            poseNanoseconds += DispatchTime.now().uptimeNanoseconds - poseStart
        }
        let total = DispatchTime.now().uptimeNanoseconds - start - poseNanoseconds
        print(String(format: "END-TO-END-BENCH %@: %.1f us/tick (pose alone %.1f us), %d renders in %d ticks",
                     build, Double(total) / Double(ticks) / 1000, Double(poseNanoseconds) / Double(ticks) / 1000,
                     pipeline.renderCount, ticks))
    }

    /// The sprite the pipeline's current pose gives with `texture`, rendered independently.
    private func render(_ pipeline: MascotPipeline, _ texture: TextureID) -> [UInt8] {
        let motion = pipeline.engine.motion
        let camera = Camera(
            sizeStep: pipeline.engine.sizeStep, yOffset: Float(pipeline.assets.config.yOffset),
            yawRadians: Float(motion.heading))
        return SoftwareRasterizer().renderCropped(
            model: pipeline.assets.model, transforms: pipeline.currentPose(), atlas: pipeline.assets.atlas,
            camera: camera, texture: texture).buffer.indices
    }
}

/// The y-down desktop the simulation uses against AppKit's y-up global space.
final class DesktopSpaceTests: XCTestCase {
    // A primary display of 1440x900 points; AppKit's origin is its bottom-left.
    private let space = DesktopSpace(frame: CGRect(x: 0, y: 0, width: 1440, height: 900))

    func testPointsRoundTripAndFlip() {
        XCTAssertEqual(space.bounds, ScreenRect(x: 0, y: 0, width: 1440, height: 900))
        XCTAssertEqual(space.desktopPoint(fromAppKit: CGPoint(x: 0, y: 900)), ScreenPoint(x: 0, y: 0))
        XCTAssertEqual(space.desktopPoint(fromAppKit: CGPoint(x: 100, y: 0)), ScreenPoint(x: 100, y: 900))
        // A display above the primary has negative desktop y; one to the left, negative x.
        XCTAssertEqual(space.desktopPoint(fromAppKit: CGPoint(x: -50, y: 1000)), ScreenPoint(x: -50, y: -100))
        let p = ScreenPoint(x: 321.5, y: 77.25)
        XCTAssertEqual(space.desktopPoint(fromAppKit: space.appKitPoint(fromDesktop: p)), p)
    }

    func testSpriteFrameHangsDownFromItsTopLeft() {
        let rect = space.spriteFrame(origin: ScreenPoint(x: 230, y: 119), size: CGSize(width: 38, height: 133))
        XCTAssertEqual(rect, CGRect(x: 230, y: 900 - 119 - 133, width: 38, height: 133))
    }

    func testSpriteFrameStaysPartlyOnTheDesktop() {
        let size = CGSize(width: 40, height: 130)
        let above = space.spriteFrame(origin: ScreenPoint(x: 10, y: -500), size: size)
        XCTAssertEqual(above.minY, 900 - 8)
        let right = space.spriteFrame(origin: ScreenPoint(x: 5000, y: 100), size: size)
        XCTAssertEqual(right.minX, 1440 - 8)
        let left = space.spriteFrame(origin: ScreenPoint(x: -5000, y: 100), size: size)
        XCTAssertEqual(left.maxX, 8)
        let below = space.spriteFrame(origin: ScreenPoint(x: 10, y: 5000), size: size)
        XCTAssertEqual(below.maxY, 8)
    }
}
