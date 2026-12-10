import Foundation
import XCTest
import PepsiContracts
import PepsiAssets
@testable import PepsiAnim

/// Checks `PepsiAnim` against the matrices dumped from the running original.
final class AnimOracleTests: XCTestCase {
    private static let project = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    private static let tolerance: Float = 1e-5

    private struct Frame: Decodable {
        let tick: Int
        let motion: String
        let motionFrame: Double
        let heading: Double
        let file: String
    }

    private struct Request: Decodable {
        let type: String
        let tick: Int
        let name: String?
    }

    private func jsonLines<T: Decodable>(_ type: T.Type, _ path: String) throws -> [T] {
        let text = try String(contentsOf: Self.project.appendingPathComponent(path), encoding: .utf8)
        return try text.split(whereSeparator: \.isNewline).map {
            try JSONDecoder().decode(T.self, from: Data($0.utf8))
        }
    }

    private func bundle() throws -> AssetBundle {
        try AssetBundle.load(directory: Self.project.appendingPathComponent("assets"))
    }

    private func source(_ assets: AssetBundle) throws -> PepsiPoseSource {
        try PepsiPoseSource(model: assets.model, traURLs: assets.traURLs, motion: assets.motion)
    }

    func testHierarchyMatchesSpecTable() throws {
        let expected = [
            -1, 0, 1, 2, 3, 2, 5, 6, 7, 8, 7, 10, 7, 12, 7, 14, 7, 16, 7, 2, 19, 20, 21, 22, 21, 24, 21,
            26, 21, 28, 21, 30, 1, 32, 33, 34, 35, 35, 33, 32, 39, 40, 41, 39, 0, 0, 45,
        ]
        let parts = try bundle().model.parts
        XCTAssertEqual(BACTree.parents(of: parts), expected)
        XCTAssertNil(BACTree.parents(of: Array(parts.dropLast())))
    }

    func testAllClipsParse() throws {
        let expected = [
            "ac1": 148, "ac2": 68, "ac3": 110, "ac4": 72, "ac4b": 149, "ac5": 95, "ac6": 100,
            "ac7": 73, "ac8": 60, "ac9": 20, "ac10": 22, "ac11": 20, "ac12": 20, "ac13": 20,
            "ac14": 20, "ac15": 20, "ac16": 20, "ac17": 60, "ac18": 40, "ac19": 129, "xac11x10": 30,
            "xac16x10": 18, "xac16x17": 78, "xac16x18": 25, "xac16x9": 22, "xac17x16": 48,
            "xac17x18": 100, "xac18x16": 70, "xac18x17": 83, "xac9x16": 51,
        ]
        let clips = try bundle().traURLs.mapValues { try TRALoader.load(url: $0) }
        XCTAssertEqual(clips.mapValues(\.frameCount), expected)
        XCTAssertTrue(clips.values.allSatisfy { $0.boneCount == 47 })
    }

    func testDamagedClipsAreRejected() throws {
        let url = try XCTUnwrap(try bundle().traURLs["ac16"])
        let good = try Data(contentsOf: url)
        XCTAssertThrowsError(try TRALoader.parse(good.dropLast()))
        XCTAssertThrowsError(try TRALoader.parse(good + Data([0])))
        XCTAssertThrowsError(try TRALoader.parse(Data()))
        var emptyChannel = good
        // magic, counts, six base angles, then the first channel's key count.
        emptyChannel.replaceSubrange(32..<34, with: [0, 0])
        XCTAssertThrowsError(try TRALoader.parse(emptyChannel))
    }

    func testDirTwistGeometry() {
        let up = SwingTwistMath.fromDirTwist([0, 1, 0], 0.7)
        XCTAssertEqual(up, SwingTwistMath.rotY(0.7))
        let down = SwingTwistMath.fromDirTwist([0, -1, 0], 0)
        XCTAssertEqual(down, Mat33(r0: [1, 0, 0], r1: [0, -1, 0], r2: [0, 0, -1]))
        let d = SwingTwistMath.normalized([0.3, -0.5, 0.8])
        let m = SwingTwistMath.fromDirTwist(d, 2.1)
        XCTAssertEqual([m.r0.y, m.r1.y, m.r2.y], [d.x, d.y, d.z])
        let product = m * m.transposed
        for (row, want) in zip([product.r0, product.r1, product.r2], [[1, 0, 0], [0, 1, 0], [0, 0, 1]]) {
            for c in 0..<3 { XCTAssertEqual(row[c], Float(want[c]), accuracy: 1e-6) }
        }
    }

    /// Replays the whole capture, including the blends, which are rebuilt from the motion graph.
    func testEveryOraclePose() throws {
        let assets = try bundle()
        let poses = try source(assets)
        let frames = try jsonLines(Frame.self, "oracle/logs/frames.jsonl")
        let requests = Dictionary(
            try jsonLines(Request.self, "oracle/logs/events.jsonl")
                .filter { $0.type == "RequestMotion" }.map { ($0.tick, $0.name!) },
            uniquingKeysWith: { first, _ in first })

        var worst: [String: Float] = [:]
        var compared = 0
        var blendsBuilt = 0
        var blend: TRAAnimation?
        // The original starts in ac16 at frame 0.
        var previous = (motion: "ac16", frame: 0.0)

        for frame in frames {
            let isBlend = frame.motion == "Interpolation"
            // A new blend starts when a blend frame does not simply continue the last one.
            if isBlend && (previous.motion != "Interpolation" || frame.motionFrame <= previous.frame) {
                let name = try XCTUnwrap(requests[frame.tick])
                let entry = try XCTUnwrap(
                    assets.motion.states[previous.motion]?.transitions.first { $0.to == name })
                let n = try XCTUnwrap(Int(entry.rawMode)) * 3
                let target = entry.bridgeClip ?? name
                var targetFrame = 0.0
                if entry.rawMode.hasPrefix("+") {
                    let last = try XCTUnwrap(poses.frameCount(forState: target)) - 1
                    targetFrame = fmod(previous.frame + Double(n), Double(last))
                }
                blend = try XCTUnwrap(poses.blend(
                    from: previous.motion, fromFrame: Float(previous.frame),
                    to: target, toFrame: Float(targetFrame), length: n))
                blendsBuilt += 1
            }
            previous = (frame.motion, frame.motionFrame)

            let animation: TRAAnimation
            if isBlend {
                animation = try XCTUnwrap(blend)
            } else {
                animation = try TRALoader.load(url: try XCTUnwrap(assets.traURLs[frame.motion]))
            }
            let t = Float(frame.motionFrame)
            let base = Self.project.appendingPathComponent("oracle/poses/\(frame.file)")
            let checks: [(String, [PartTransform])] = [
                ("local.bin", poses.localPose(of: animation, frame: t)),
                ("model.bin", poses.modelPose(of: animation, frame: t)),
                ("bin", poses.worldPose(of: animation, frame: t, yawRadians: Float(frame.heading))),
            ]
            for (kind, actual) in checks {
                let url = base.appendingPathExtension(kind)
                let error = try XCTUnwrap(
                    comparePoses(actual, againstOracle: url, tolerance: Self.tolerance))
                let key = "\(isBlend ? "blend" : "clip ") \(kind)"
                worst[key] = max(worst[key] ?? 0, error)
                compared += 1
            }
        }

        XCTAssertEqual(frames.count, 300)
        XCTAssertEqual(compared, 900)
        XCTAssertEqual(blendsBuilt, 4)
        print("oracle: \(compared) dumps, \(frames.count) ticks, \(blendsBuilt) blends rebuilt")
        for (key, error) in worst.sorted(by: { $0.key < $1.key }) {
            print("oracle max error \(key): \(error)")
        }
    }

    /// The logged frame numbers must come out of the clock bit for bit.
    func testClockMatchesOracleFrameNumbers() throws {
        let poses = try source(try bundle())
        let frames = try jsonLines(Frame.self, "oracle/logs/frames.jsonl")
        // ac16 was entered from a blend on tick 34, one sub-step before that tick ended.
        for frame in frames where frame.tick >= 34 {
            let at = try XCTUnwrap(poses.clock(state: "ac16", subSteps: 1 + 3 * (frame.tick - 34)))
            XCTAssertEqual(at.state, "ac16")
            XCTAssertEqual(at.frame, frame.motionFrame, "tick \(frame.tick)")
        }
        // ac14, rate 0.4, entered the same way on tick 4.
        for frame in frames where (4...16).contains(frame.tick) {
            let at = try XCTUnwrap(poses.clock(state: "ac14", subSteps: 1 + 3 * (frame.tick - 4)))
            XCTAssertEqual(at.frame, frame.motionFrame, "tick \(frame.tick)")
        }
    }

    func testPoseSourceContract() throws {
        let poses = try source(try bundle())
        XCTAssertEqual(poses.frameCount(forState: "ac16"), 20)
        XCTAssertNil(poses.frameCount(forState: "nope"))
        XCTAssertTrue(poses.pose(state: "nope", tick: 0).isEmpty)
        XCTAssertEqual(poses.pose(state: "ac16", tick: 0), poses.modelPose(state: "ac16", frame: 1.5))
        // Rate 0.65, last frame 19: the tenth tick wraps to exactly 0 (specs/anim.md §5.4).
        XCTAssertEqual(poses.pose(state: "ac11", tick: 9), poses.modelPose(state: "ac11", frame: 0))
        // Skipping whole loops must agree with stepping through them.
        let far = try XCTUnwrap(poses.clock(state: "ac11", subSteps: 30 * 1_000_000 + 3))
        XCTAssertEqual(far.frame, try XCTUnwrap(poses.clock(state: "ac11", subSteps: 3)).frame)
    }
}
