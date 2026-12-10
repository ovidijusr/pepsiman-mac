import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import XCTest
import PepsiContracts

// Wave 3 helpers. Each records an XCTest failure and also returns what it measured.

/// Compares the framebuffer with a golden PNG of the same size. Uncovered pixels
/// (`mask == 0`) must be fully transparent in the PNG; covered ones must match exactly.
/// Returns the number of mismatched pixels, or nil if the comparison could not run.
@discardableResult
func compareFrameBuffer(
    _ actual: FrameBuffer8,
    againstPNG url: URL,
    maxAllowedMismatchedPixels: Int,
    file: StaticString = #filePath,
    line: UInt = #line
) -> Int? {
    guard let expected = decodeRGBA(url) else {
        XCTFail("cannot decode golden PNG \(url.path)", file: file, line: line)
        return nil
    }
    guard expected.width == actual.width, expected.height == actual.height else {
        XCTFail(
            "size \(actual.width)x\(actual.height) != golden \(expected.width)x\(expected.height)",
            file: file, line: line)
        return nil
    }
    let rgba = rgbaPixels(actual)
    var mismatches = 0
    var first: (x: Int, y: Int)?
    for i in 0..<actual.width * actual.height where rgba[i * 4..<i * 4 + 4] != expected.rgba[i * 4..<i * 4 + 4] {
        mismatches += 1
        if first == nil { first = (i % actual.width, i / actual.width) }
    }
    if mismatches > maxAllowedMismatchedPixels {
        XCTFail(
            "\(mismatches) mismatched pixels (allowed \(maxAllowedMismatchedPixels)), "
                + "first at \(first!) vs \(url.lastPathComponent)",
            file: file, line: line)
    }
    return mismatches
}

/// Compares poses with an oracle dump: raw packed little-endian Float32, one row-major
/// 3x4 matrix per part (47 x 12 values for one frame).
/// Returns the largest absolute difference, or nil if the comparison could not run.
@discardableResult
func comparePoses(
    _ actual: [PartTransform],
    againstOracle url: URL,
    tolerance: Float,
    file: StaticString = #filePath,
    line: UInt = #line
) -> Float? {
    guard let data = try? Data(contentsOf: url) else {
        XCTFail("cannot read oracle \(url.path)", file: file, line: line)
        return nil
    }
    let partCount = 47
    guard actual.count == partCount, data.count == partCount * 12 * 4 else {
        XCTFail(
            "expected \(partCount) transforms and \(partCount * 48) bytes, "
                + "got \(actual.count) and \(data.count)",
            file: file, line: line)
        return nil
    }
    let bytes = [UInt8](data)
    var worst: Float = 0
    var worstAt = (part: 0, element: 0)
    for (part, t) in actual.enumerated() {
        for (element, value) in elements(t).enumerated() {
            let o = (part * 12 + element) * 4
            let bits = (0..<4).reduce(UInt32(0)) { $0 | UInt32(bytes[o + $1]) << (8 * $1) }
            let delta = abs(value - Float(bitPattern: bits))
            // NaN never compares greater, so treat it as an infinite error.
            let error = delta.isNaN ? .infinity : delta
            if error > worst { (worst, worstAt) = (error, (part, element)) }
        }
    }
    if worst > tolerance {
        XCTFail(
            "pose differs by \(worst) (tolerance \(tolerance)) at part \(worstAt.part), "
                + "m\(worstAt.element / 4)\(worstAt.element % 4)",
            file: file, line: line)
    }
    return worst
}

func elements(_ t: PartTransform) -> [Float] {
    [t.m00, t.m01, t.m02, t.m03, t.m10, t.m11, t.m12, t.m13, t.m20, t.m21, t.m22, t.m23]
}

func rgbaPixels(_ buffer: FrameBuffer8) -> [UInt8] {
    var out = [UInt8](repeating: 0, count: buffer.width * buffer.height * 4)
    for i in 0..<buffer.width * buffer.height where buffer.mask[i] != 0 {
        let c = buffer.palette[Int(buffer.indices[i])]
        (out[i * 4], out[i * 4 + 1], out[i * 4 + 2], out[i * 4 + 3]) = (c.r, c.g, c.b, 255)
    }
    return out
}

private func decodeRGBA(_ url: URL) -> (width: Int, height: Int, rgba: [UInt8])? {
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
          let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
    else { return nil }
    // Draw in the image's own colour space so that no colour conversion alters the values.
    let space = image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil }
        ?? CGColorSpace(name: CGColorSpace.sRGB)!
    var rgba = [UInt8](repeating: 0, count: image.width * image.height * 4)
    let drawn = rgba.withUnsafeMutableBytes { raw -> Bool in
        guard let context = CGContext(
            data: raw.baseAddress, width: image.width, height: image.height,
            bitsPerComponent: 8, bytesPerRow: image.width * 4, space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return false }
        context.interpolationQuality = .none
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return true
    }
    return drawn ? (image.width, image.height, rgba) : nil
}

/// The harness is only useful if it is itself correct, including row order and colour fidelity.
final class GoldenDiffHarnessTests: XCTestCase {
    private func temporaryURL(_ ext: String) -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("golden-\(UUID().uuidString).\(ext)")
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    func testFrameBufferRoundTripsThroughPNG() throws {
        var palette = [BGRA8](repeating: BGRA8(r: 0, g: 0, b: 0), count: 256)
        palette[1] = BGRA8(r: 12, g: 99, b: 201)
        palette[2] = BGRA8(r: 250, g: 3, b: 127)
        var fb = FrameBuffer8(width: 3, height: 2, palette: palette)
        (fb.indices[0], fb.mask[0]) = (1, 255)
        (fb.indices[5], fb.mask[5]) = (2, 255)

        let url = temporaryURL("png")
        let provider = try XCTUnwrap(CGDataProvider(data: Data(rgbaPixels(fb)) as CFData))
        let image = try XCTUnwrap(CGImage(
            width: 3, height: 2, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 12,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(
            url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))

        XCTAssertEqual(compareFrameBuffer(fb, againstPNG: url, maxAllowedMismatchedPixels: 0), 0)
        fb.indices[0] = 2
        XCTAssertEqual(compareFrameBuffer(fb, againstPNG: url, maxAllowedMismatchedPixels: 1), 1)
    }

    func testPoseComparisonAgainstDump() throws {
        let pose = [PartTransform](repeating: .identity, count: 47)
        var data = Data()
        for value in pose.flatMap(elements) {
            withUnsafeBytes(of: value.bitPattern.littleEndian) { data.append(contentsOf: $0) }
        }
        let url = temporaryURL("bin")
        try data.write(to: url)

        XCTAssertEqual(comparePoses(pose, againstOracle: url, tolerance: 0), 0)
        var moved = pose
        moved[46].m23 = 0.5
        XCTAssertEqual(comparePoses(moved, againstOracle: url, tolerance: 1), 0.5)
    }
}
