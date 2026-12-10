import XCTest
import PepsiContracts
import PepsiAssets
@testable import PepsiBehavior

final class BehaviorTests: XCTestCase {
    private static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    /// A headless desktop that matches the oracle: 1024x768, +40 ms per tick, seed 1.
    private struct Rig {
        var engine: PepsiBehaviorEngine
        var tick: UInt64 = 0
        var extraMs: UInt64 = 0
        var mode: AppMode = .active
        var cursor = ScreenPoint(x: 0, y: 0)
        var sounds: [(tick: UInt64, name: String)] = []
        var effects: [Effect] = []
        var now: UInt64 { 100_000 + (tick - 1) * 40 + extraMs }
        var motion: String { engine.motion.motionName }

        init() throws {
            let bundle = try AssetBundle.load(directory: BehaviorTests.root.appendingPathComponent("assets"))
            var counts: [String: Int] = [:]
            for (name, url) in bundle.traURLs {
                let header = [UInt8](try Data(contentsOf: url).prefix(6))
                counts[name] = Int(header[4]) | Int(header[5]) << 8
            }
            engine = try PepsiBehaviorEngine(
                graph: bundle.motion, frameCounts: counts, baseSpeed: bundle.config.baseSpeed, seed: 1)
        }

        mutating func step(
            command: Character? = nil, key: UInt8? = nil, hotkey: Character? = nil,
            drag: ScreenPoint? = nil, sizeDelta: Int = 0
        ) {
            tick += 1
            effects = engine.step(InputSnapshot(
                tick: tick, nowMs: now, mode: mode,
                cursor: mode == .active ? cursor : nil,
                isDragging: drag != nil, dragPosition: drag,
                pressedHotkey: hotkey, lastKeyByte: key, trickCommand: command,
                requestedSizeDelta: sizeDelta,
                screenBounds: ScreenRect(x: 0, y: 0, width: 1024, height: 768)))
            for case let .playSound(name) in effects { sounds.append((tick, name)) }
        }

        mutating func run(_ ticks: Int) { for _ in 0..<ticks { step() } }

        /// Steps until `done`, returning the motion names passed through (without repeats).
        mutating func run(limit: Int, until done: (Rig) -> Bool) -> [String] {
            var path = [motion]
            for _ in 0..<limit where !done(self) {
                step()
                if path.last != motion { path.append(motion) }
            }
            return path
        }

        /// Walk to the cursor and settle into the idle stand.
        static func idle() throws -> Rig {
            var rig = try Rig()
            rig.run(60)
            return rig
        }
    }

    // MARK: Oracle replay

    private struct OracleFrame: Decodable {
        let tick: Int, motion: String, motionFrame: Double, heading: Double
        let x: Double, y: Double, texture: Int, target: [Double]
    }

    private struct OracleEvent: Decodable {
        let type: String, tick: Int, name: String?, value: Int?
    }

    private func jsonl<T: Decodable>(_ path: String) throws -> [T] {
        try String(contentsOf: Self.root.appendingPathComponent(path), encoding: .utf8)
            .split(whereSeparator: \.isNewline)
            .map { try JSONDecoder().decode(T.self, from: Data($0.utf8)) }
    }

    func testStartupApproachIdleMatchesOracleTickForTick() throws {
        let frames: [OracleFrame] = try jsonl("oracle/logs/frames.jsonl")
        let events: [OracleEvent] = try jsonl("oracle/logs/events.jsonl")
        XCTAssertEqual(frames.count, 300)
        var rig = try Rig()
        var path: [String] = []

        for frame in frames {
            rig.step()
            let motion = rig.engine.motion
            let at = "tick \(frame.tick)"
            XCTAssertEqual(motion.motionName, frame.motion, at)
            XCTAssertEqual(motion.frame, frame.motionFrame, accuracy: 1e-9, at)
            XCTAssertEqual(motion.heading, frame.heading, accuracy: 1e-9, at)
            XCTAssertEqual(motion.x, frame.x, accuracy: 1e-9, at)
            XCTAssertEqual(motion.y, frame.y, accuracy: 1e-9, at)
            XCTAssertEqual(motion.textureIndex, frame.texture, at)
            XCTAssertEqual([rig.engine.target.x, rig.engine.target.y], frame.target, at)
            if path.last != motion.motionName { path.append(motion.motionName) }
            if motion.motionName != frame.motion { break }
        }
        XCTAssertEqual(path, [
            "Interpolation", "ac14", "Interpolation", "ac12", "Interpolation", "ac11", "Interpolation", "ac16",
        ])

        // The oracle's rand() calls are all Rest.Evaluate; the engine must have drawn as many.
        let draws = events.filter { $0.type == "rand" }.compactMap(\.value)
        var reference = MSVCRandom(seed: 1)
        XCTAssertEqual(draws, draws.map { _ in reference.next() })
        XCTAssertEqual(rig.engine.random, reference)
        XCTAssertEqual(rig.sounds.map(\.name), ["start"])
    }

    func testRequestSequenceMatchesOracle() throws {
        let events: [OracleEvent] = try jsonl("oracle/logs/events.jsonl")
        let expected = events.filter { $0.type == "RequestMotion" }.map { $0.name! }
        var rig = try Rig()
        let requested: [String] = expected.map { _ in
            rig.step()
            return rig.engine.motion.requestedName
        }
        XCTAssertEqual(expected.count, 300)
        XCTAssertEqual(requested, expected)
    }

    // MARK: Tricks

    private static let tricks: [(key: Character, motion: String, sound: String?)] = [
        ("s", "ac8", "ac8"), ("t", "ac2", nil), ("b", "ac3", nil), ("h", "ac5", nil), ("k", "ac1", "ac1"),
        ("w", "ac7", nil), ("m", "ac4", "ac4b"), ("v", "ac6", nil), ("c", "ac9", nil),
    ]

    func testAllNineHotkeysReachTheirMotionAndSounds() throws {
        let idle = try Rig.idle()
        for trick in Self.tricks {
            for viaHotkey in [true, false] {
                var rig = idle
                rig.sounds = []
                if viaHotkey { rig.step(hotkey: trick.key) } else { rig.step(command: trick.key) }
                XCTAssertEqual(rig.sounds.map(\.name), ["pusyu"], "\(trick.key)")
                XCTAssertEqual(rig.engine.activeBehavior, .tricks, "\(trick.key)")
                _ = rig.run(limit: 200) { $0.motion == trick.motion }
                XCTAssertEqual(rig.motion, trick.motion, "\(trick.key)")
                if let sound = trick.sound {
                    _ = rig.run(limit: 400) { $0.sounds.contains { $0.name == sound } }
                    XCTAssertEqual(rig.sounds.map(\.name), ["pusyu", sound], "\(trick.key)")
                }
            }
        }
    }

    func testShuwaaSwapsTextureAndReturnsToStand() throws {
        var rig = try Rig.idle()
        rig.step(command: "s")
        _ = rig.run(limit: 20) { $0.motion == "ac8" }
        var swapFrame: Double?
        var soundFrame: Double?
        for _ in 0..<80 where rig.motion == "ac8" {
            rig.step()
            if rig.effects.contains(.setTexture(.alternateExpression)) { swapFrame = rig.engine.motion.frame }
            if rig.effects.contains(.playSound(name: "ac8")) { soundFrame = rig.engine.motion.frame }
        }
        // Each fires within the three sub-steps (0.4 frames each) after its frame.
        XCTAssertEqual(try XCTUnwrap(swapFrame), 20.6, accuracy: 0.65)
        XCTAssertEqual(try XCTUnwrap(soundFrame), 25.6, accuracy: 0.65)
        XCTAssertEqual(rig.motion, "ac16")
        XCTAssertEqual(rig.engine.motion.textureIndex, 0)
    }

    func testVendingMachineChainAndBridges() throws {
        var rig = try Rig.idle()
        rig.step(command: "m")
        let path = rig.run(limit: 800) { $0.motion == "ac18" && $0.sounds.contains { $0.name == "ac4b" } }
        XCTAssertEqual(path, [
            "Interpolation", "xac16x18", "ac18", "Interpolation", "ac4", "ac4b", "ac18",
        ])
    }

    func testRunStopsWithASkid() throws {
        var rig = try Rig.idle()
        // The smallest size, so that this small desktop is wide enough to count as "far".
        rig.step(sizeDelta: -4)
        // Running starts only while a far target keeps jumping by more than 90 px.
        for i in 0..<200 where rig.motion != "ac10" {
            rig.cursor = ScreenPoint(x: 1000, y: i % 2 == 0 ? 750 : 640)
            rig.step()
        }
        XCTAssertEqual(rig.motion, "ac10")
        let path = rig.run(limit: 600) { $0.motion == "ac19" }
        XCTAssertEqual(path, ["ac10", "Interpolation", "xac16x10", "ac19"])
        XCTAssertTrue(rig.sounds.contains { $0.name == "xac16x10" })
    }

    func testUnmappedKeyConsumesRandOnlyForJ() throws {
        let idle = try Rig.idle()
        var plain = idle
        var j = idle
        var q = idle
        plain.step()
        j.step(key: UInt8(ascii: "j"))
        q.step(key: UInt8(ascii: "q"))
        XCTAssertEqual(q.engine.activeBehavior, .tricks)
        XCTAssertEqual(q.motion, "ac16")
        XCTAssertTrue(q.sounds.map(\.name) == ["start"])
        XCTAssertEqual(q.engine.random, plain.engine.random)
        XCTAssertNotEqual(j.engine.random, plain.engine.random)
    }

    // MARK: Rest

    func testRestStartsAfterTwentySeconds() throws {
        var rig = try Rig()
        var lastApproach: UInt64 = 0
        while rig.engine.activeBehavior != .rest && rig.tick < 700 {
            rig.step()
            if rig.engine.activeBehavior == .approach { lastApproach = rig.now }
        }
        XCTAssertEqual(rig.engine.activeBehavior, .rest)
        XCTAssertGreaterThan(rig.now - lastApproach, 19_000)
        XCTAssertLessThanOrEqual(rig.now - lastApproach, 21_080)

        let path = rig.run(limit: 400) { $0.motion == "ac17" || $0.motion == "ac18" }
        XCTAssertTrue(["ac17", "ac18"].contains(rig.motion), "\(path)")

        rig.cursor = ScreenPoint(x: 600, y: 400)
        rig.step()
        XCTAssertEqual(rig.engine.activeBehavior, .approach)
    }

    func testRestUsesWallClockNotTickCount() throws {
        var rig = try Rig.idle()
        rig.extraMs = 25_000
        rig.step()
        XCTAssertEqual(rig.engine.activeBehavior, .rest)
    }

    // MARK: Inactive mode

    func testInactiveWandersWithTheOriginalRandOrder() throws {
        var rig = try Rig()
        rig.mode = .inactive
        rig.run(200)
        XCTAssertEqual(rig.engine.target, ScreenPoint(x: 25, y: 12))

        var expected = rig.engine.random
        rig.step()
        let x = Int(Double(expected.next()) * 1024 / 32767)
        let y = Int(Double(expected.next()) * 768 / 32767)
        XCTAssertEqual(rig.engine.target, ScreenPoint(
            x: Double(min(max(x, 25), 999)), y: Double(min(max(y, 12), 755))))
        XCTAssertEqual(rig.engine.activeBehavior, .approach)

        let before = (rig.engine.motion.x, rig.engine.motion.y)
        rig.run(30)
        XCTAssertNotEqual(rig.engine.motion.x, before.0)
        XCTAssertNotEqual(rig.engine.motion.y, before.1)

        var targets: Set<String> = []
        for _ in 0..<2000 {
            rig.step()
            targets.insert("\(rig.engine.target.x),\(rig.engine.target.y)")
        }
        XCTAssertGreaterThan(targets.count, 2)
    }

    // MARK: Drag and size

    func testDragRepositionsWithoutChangingMotion() throws {
        var rig = try Rig.idle()
        rig.step(drag: ScreenPoint(x: 500, y: 300))
        XCTAssertEqual(rig.engine.motion.x, 500)
        XCTAssertEqual(rig.engine.motion.y, 300)
        XCTAssertEqual(rig.motion, "ac16")
        XCTAssertTrue(rig.effects.contains(.moveAnchor(ScreenPoint(x: 500, y: 300))))
    }

    func testSizeStepsClamp() throws {
        var rig = try Rig.idle()
        XCTAssertEqual(rig.engine.sizeStep, 5)
        XCTAssertEqual(rig.engine.scale, 2.5)
        rig.step(sizeDelta: -10)
        XCTAssertEqual(rig.engine.scale, 1.4)
        XCTAssertTrue(rig.effects.contains(.setSizeStep(1)))
        rig.step(sizeDelta: -1)
        XCTAssertFalse(rig.effects.contains(.setSizeStep(1)))
        rig.step(sizeDelta: 2)
        XCTAssertEqual(rig.engine.scale, 2.0)
        XCTAssertEqual(rig.engine.shutdownEffects(), [.playSound(name: "end")])
    }

    // MARK: Redraw detection

    func testIdleStandChangesOnlyThePose() throws {
        var rig = try Rig.idle()
        for _ in 0..<100 {
            rig.step()
            XCTAssertEqual(rig.engine.lastChanges, .pose)
        }
    }

    func testStaticPosesNeedNoRedraw() throws {
        var can = try Rig.idle()
        can.step(command: "c")
        _ = can.run(limit: 200) { $0.motion == "ac9" }
        can.run(2)
        // Until Approach, Rest or Stand outbids Tricks the can does not move at all.
        for _ in 0..<5 {
            can.step()
            XCTAssertEqual(can.motion, "ac9")
            XCTAssertEqual(can.engine.lastChanges, [])
            XCTAssertEqual(can.effects, [])
        }

        var stand = try Rig.idle()
        stand.engine.staticMotions.insert("ac16")
        stand.step()
        for _ in 0..<100 {
            stand.step()
            XCTAssertEqual(stand.engine.lastChanges, [])
            XCTAssertEqual(stand.effects, [])
        }
    }
}
