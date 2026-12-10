import Foundation
import PepsiContracts

/// Strict loader for uncompressed 8-bit palettized Windows bitmaps.
public enum BMPLoader {
    /// Loads `primary` and, if given, stores `alternate` only as the rectangles that differ.
    public static func loadAtlas(primary: URL, alternate: URL? = nil) throws -> TextureAtlas8 {
        let base = try load(url: primary)
        guard let alternate else { return base }
        let other = try load(url: alternate)
        guard other.width == base.width, other.height == base.height, other.palette == base.palette else {
            throw AssetError.malformed(
                file: alternate.lastPathComponent, reason: "size or palette differs from primary")
        }
        return TextureAtlas8(
            width: base.width, height: base.height, palette: base.palette, pixels: base.pixels,
            alternatePatches: diff(base.pixels, other.pixels, width: base.width, height: base.height))
    }

    public static func load(url: URL) throws -> TextureAtlas8 {
        try parse(Data(contentsOf: url), file: url.lastPathComponent)
    }

    /// Returns pixels in top-down row order with the palette padded to 256 entries.
    public static func parse(_ data: Data, file: String = "bmp") throws -> TextureAtlas8 {
        var r = BinaryReader(data: data, file: file)
        guard try r.read(2).elementsEqual("BM".utf8) else { throw r.fail("not a BMP") }
        _ = try r.read(8) // file size, reserved
        let pixelOffset = Int(try r.u32())
        guard try r.u32() == 40 else { throw r.fail("expected BITMAPINFOHEADER") }
        let width = Int(try r.i32())
        let signedHeight = Int(try r.i32())
        let planes = try r.u16()
        let bitsPerPixel = try r.u16()
        let compression = try r.u32()
        guard planes == 1, bitsPerPixel == 8, compression == 0 else {
            throw r.fail("expected uncompressed 8-bit")
        }
        let height = abs(signedHeight)
        guard (1...8192).contains(width), (1...8192).contains(height) else {
            throw r.fail("implausible size \(width)x\(height)")
        }
        _ = try r.read(12) // image size, resolution
        let used = Int(try r.u32())
        _ = try r.u32() // important colours
        let colorCount = used == 0 ? 256 : used
        guard colorCount <= 256 else { throw r.fail("palette too large") }

        var palette: [BGRA8] = []
        for _ in 0..<colorCount {
            let q = [UInt8](try r.read(4))
            palette.append(BGRA8(r: q[2], g: q[1], b: q[0]))
        }
        palette += repeatElement(BGRA8(r: 0, g: 0, b: 0), count: 256 - colorCount)

        guard pixelOffset >= r.offset else { throw r.fail("pixel data overlaps palette") }
        r.offset = pixelOffset
        let stride = (width + 3) & ~3
        let raw = try r.read(stride * height)

        var pixels: [UInt8] = []
        pixels.reserveCapacity(width * height)
        for y in 0..<height {
            let fileRow = signedHeight > 0 ? height - 1 - y : y
            let start = raw.startIndex + fileRow * stride
            pixels += raw[start..<start + width]
        }
        guard Int(pixels.max() ?? 0) < colorCount else { throw r.fail("pixel index outside palette") }
        return TextureAtlas8(width: width, height: height, palette: palette, pixels: pixels)
    }

    // MARK: - Diffing

    private struct Point { let x: Int; let y: Int }

    /// Recursive XY-cut: split the differing pixels wherever a run of more than `gap`
    /// unchanged rows or columns separates them, then take each cluster's bounding box.
    static func diff(_ base: [UInt8], _ other: [UInt8], width: Int, height: Int, gap: Int = 4) -> [TexturePatch8] {
        var points: [Point] = []
        for i in 0..<width * height where base[i] != other[i] {
            points.append(Point(x: i % width, y: i / width))
        }
        guard !points.isEmpty else { return [] }

        return clusters(points, gap: gap).map { cluster in
            let xs = cluster.map(\.x), ys = cluster.map(\.y)
            let x = xs.min()!, y = ys.min()!
            let w = xs.max()! - x + 1, h = ys.max()! - y + 1
            var indices: [UInt8] = []
            indices.reserveCapacity(w * h)
            for row in y..<y + h {
                indices += other[(row * width + x)..<(row * width + x + w)]
            }
            return TexturePatch8(x: x, y: y, width: w, height: h, indices: indices)
        }.sorted { ($0.y, $0.x) < ($1.y, $1.x) }
    }

    private static func clusters(_ points: [Point], gap: Int) -> [[Point]] {
        for axis in [\Point.y, \Point.x] {
            let sorted = points.sorted { $0[keyPath: axis] < $1[keyPath: axis] }
            var groups = [[sorted[0]]]
            for p in sorted.dropFirst() {
                if p[keyPath: axis] - groups[groups.count - 1].last![keyPath: axis] > gap + 1 {
                    groups.append([p])
                } else {
                    groups[groups.count - 1].append(p)
                }
            }
            if groups.count > 1 { return groups.flatMap { clusters($0, gap: gap) } }
        }
        return [points]
    }
}
