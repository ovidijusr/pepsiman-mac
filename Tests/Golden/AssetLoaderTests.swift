import XCTest
import PepsiContracts
@testable import PepsiAssets

final class AssetLoaderTests: XCTestCase {
    private static let assets = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("assets", isDirectory: true)
    private static let resources = assets.appendingPathComponent("blue pepsi", isDirectory: true)

    private func data(_ name: String) throws -> Data {
        try Data(contentsOf: Self.resources.appendingPathComponent(name))
    }

    func testBACGoldenCounts() throws {
        let model = try BACLoader.parse(try data("pepsiman.bac"))
        XCTAssertEqual(model.magic, 0x1234_567a)
        XCTAssertEqual(
            [model.unknownU1, model.unknownU2, model.unknownU3,
             model.unknownU4, model.unknownU5, model.unknownU6],
            [0, 0, 0, 47, 28, 630])
        XCTAssertEqual(model.parts.count, 47)
        XCTAssertEqual(model.parts.first?.name, "not")
        XCTAssertEqual(model.parts.last?.name, "kan-2")
        XCTAssertEqual(model.parts[1].headerWord, 240)

        let faces = model.parts.flatMap(\.faces)
        XCTAssertEqual(model.parts.reduce(0) { $0 + $1.vertices.count }, 1500)
        XCTAssertEqual(faces.count, 1640)
        XCTAssertEqual(faces.filter { $0.corners.count == 4 }.count, 1137)
        XCTAssertEqual(faces.filter { $0.corners.count == 3 }.count, 503)
        XCTAssertTrue(faces.allSatisfy { $0.materialWord == 0xFFFF })
        let corners = faces.flatMap(\.corners)
        XCTAssertLessThanOrEqual(corners.map(\.u).max()!, 834)
        XCTAssertLessThanOrEqual(corners.map(\.v).max()!, 1936)
    }

    func testBACRejectsDamagedInput() throws {
        let good = try data("pepsiman.bac")
        XCTAssertThrowsError(try BACLoader.parse(good.dropLast()))
        XCTAssertThrowsError(try BACLoader.parse(good + Data([0])))
        var badMagic = good
        badMagic[badMagic.startIndex] = 0
        XCTAssertThrowsError(try BACLoader.parse(badMagic))
        XCTAssertThrowsError(try BACLoader.parse(Data()))
    }

    func testAtlasAndAlternatePatches() throws {
        let atlas = try BMPLoader.loadAtlas(
            primary: Self.resources.appendingPathComponent("pepsi(blue).bmp"),
            alternate: Self.resources.appendingPathComponent("pepsi(blue)2.bmp"))
        XCTAssertEqual(atlas.width, 834)
        XCTAssertEqual(atlas.height, 1936)
        XCTAssertEqual(atlas.pixels.count, 834 * 1936)
        XCTAssertEqual(atlas.palette.count, 256)
        XCTAssertEqual(atlas.palette[0], BGRA8(r: 255, g: 255, b: 255))

        // The file is bottom-up, so its last stored row is our first.
        let raw = [UInt8](try data("pepsi(blue).bmp"))
        let lastFileRow = 950 + 1935 * 836
        XCTAssertEqual(Array(atlas.pixels[0..<834]), Array(raw[lastFileRow..<lastFileRow + 834]))

        var patched = atlas.pixels
        for p in atlas.alternatePatches {
            XCTAssertEqual(p.indices.count, p.width * p.height)
            for row in 0..<p.height {
                let start = (p.y + row) * atlas.width + p.x
                patched.replaceSubrange(
                    start..<start + p.width, with: p.indices[row * p.width..<(row + 1) * p.width])
            }
        }
        let alternate = try BMPLoader.parse(try data("pepsi(blue)2.bmp"))
        XCTAssertEqual(patched, alternate.pixels, "primary + patches must reproduce the second BMP")
        XCTAssertEqual(zip(atlas.pixels, patched).filter { $0 != $1 }.count, 2434)
        XCTAssertLessThan(
            atlas.alternatePatches.reduce(0) { $0 + $1.indices.count }, atlas.pixels.count / 20)
    }

    func testTBD() throws {
        let config = try TBDLoader.load(url: Self.assets.appendingPathComponent("blue pepsi.tbd"))
        XCTAssertEqual(config.path, "blue pepsi\\")
        XCTAssertEqual(config.body, "pepsiman.bac")
        XCTAssertEqual(config.textures, ["pepsi(blue).bmp", "pepsi(blue)2.bmp"])
        XCTAssertEqual(config.baseSpeed, 1.0)
        XCTAssertEqual(config.motorFile, "figure.mot")
        XCTAssertEqual(config.yOffset, -60)
        XCTAssertEqual(config.values.count, 6)
    }

    func testMOT() throws {
        let graph = try MOTLoader.parse(try data("figure.mot"))
        XCTAssertEqual(graph.baseSpeed, 1.0)
        XCTAssertEqual(graph.yOffset, -60)
        XCTAssertEqual(graph.states.count, 30)

        let walk = try XCTUnwrap(graph.states["ac11"])
        XCTAssertEqual(walk.comment, "waniwalk")
        XCTAssertEqual(walk.rawHeaderValues, ["1.15 1.15", "0.0 0.0 0.75", "0.65", "-", "0 0", "ac11"])
        XCTAssertEqual(walk.transitions.count, 18)
        XCTAssertEqual(
            walk.transitions[0],
            MotionTransition(from: "ac11", to: "ac11", rawMode: "-", bridgeClip: nil, params: []))
        XCTAssertEqual(
            walk.transitions[1],
            MotionTransition(from: "ac11", to: "ac10", rawMode: "3", bridgeClip: "xac11x10", params: []))
        XCTAssertTrue(walk.transitions.contains { $0.rawMode == "+2" })

        let punch = try XCTUnwrap(graph.states["ac8"])
        XCTAssertEqual(punch.comment, "punch")
        XCTAssertEqual(punch.rawHeaderValues, ["0.0 0.0", "0.0 0.0 0.0", "0.4", "25", "0 0", "20 1", "ac16"])
        XCTAssertTrue(punch.transitions.isEmpty)

        XCTAssertEqual(graph.states.values.reduce(0) { $0 + $1.transitions.count }, 306)
    }

    func testWholeBundle() throws {
        let bundle = try AssetBundle.load(directory: Self.assets)
        XCTAssertEqual(bundle.model.parts.count, 47)
        XCTAssertFalse(bundle.atlas.alternatePatches.isEmpty)
        XCTAssertEqual(bundle.wavURLs.count, 7)
        XCTAssertEqual(bundle.iconURLs.count, 5)
        XCTAssertEqual(bundle.traURLs.count, 30)
        XCTAssertEqual(Set(bundle.traURLs.keys), Set(bundle.motion.states.keys))
    }
}
