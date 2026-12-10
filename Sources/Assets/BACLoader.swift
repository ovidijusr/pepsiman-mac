import Foundation
import PepsiContracts

/// Strict parser for `pepsiman.bac`. All values are little-endian.
///
///     header   u32 magic, u1, u2, u3, u4 = part count, u5 = table offset, u6 = data offset
///     table    per part: u32 blockOffset (from u6), u8 flag0, u8 flag1, name\0
///     block    u32 magic, 0, 0, 0, vertexOffset, vertexCount, faceOffset, faceCount
///              vertices: 3 x f32
///              faces:    u16 cornerCount, u16 material, cornerCount x (u16 vertex, u, v)
///
/// `BACPart.headerWord` is the table's `blockOffset`. `parentIndex` stays nil until the
/// flag semantics are verified.
public enum BACLoader {
    public static let magic: UInt32 = 0x1234_567a
    private static let blockHeaderSize = 32

    public static func load(url: URL) throws -> BACModel {
        try parse(Data(contentsOf: url), file: url.lastPathComponent)
    }

    public static func parse(_ data: Data, file: String = "bac") throws -> BACModel {
        var r = BinaryReader(data: data, file: file)
        let header = try (0..<7).map { _ in try r.u32() }
        guard header[0] == magic else { throw r.fail("bad magic") }
        let partCount = Int(header[4])
        let dataStart = Int(header[6])
        guard Int(header[5]) == r.offset else { throw r.fail("unexpected table offset") }

        var table: [(word: UInt32, flag0: UInt8, flag1: UInt8, name: String)] = []
        for _ in 0..<partCount {
            table.append((try r.u32(), try r.u8(), try r.u8(), try r.cString()))
        }
        guard r.offset == dataStart else { throw r.fail("name table does not end at data offset") }

        var parts: [BACPart] = []
        for (index, entry) in table.enumerated() {
            // Blocks are contiguous, so each one must start where the previous ended.
            guard r.offset == dataStart + Int(entry.word) else {
                throw r.fail("part \(entry.name): block offset mismatch")
            }
            let (vertices, faces) = try block(&r, name: entry.name)
            parts.append(BACPart(
                index: index, name: entry.name, flag0: entry.flag0, flag1: entry.flag1,
                parentIndex: nil, headerWord: entry.word, vertices: vertices, faces: faces))
        }
        guard r.offset == r.bytes.count else { throw r.fail("trailing bytes") }

        return BACModel(
            magic: header[0], unknownU1: header[1], unknownU2: header[2], unknownU3: header[3],
            unknownU4: header[4], unknownU5: header[5], unknownU6: header[6], parts: parts)
    }

    private static func block(_ r: inout BinaryReader, name: String) throws -> ([BACVertex], [BACFace]) {
        let words = try (0..<8).map { _ in try r.u32() }
        let vertexCount = Int(words[5])
        let faceCount = Int(words[7])
        guard words[0] == magic,
              words[1] == 0, words[2] == 0, words[3] == 0,
              Int(words[4]) == blockHeaderSize,
              Int(words[6]) == blockHeaderSize + 12 * vertexCount
        else { throw r.fail("part \(name): bad block header") }

        var vertices: [BACVertex] = []
        for _ in 0..<vertexCount {
            vertices.append(BACVertex(x: try r.f32(), y: try r.f32(), z: try r.f32()))
        }

        var faces: [BACFace] = []
        for _ in 0..<faceCount {
            let cornerCount = try r.u16()
            guard cornerCount == 3 || cornerCount == 4 else {
                throw r.fail("part \(name): \(cornerCount)-corner face")
            }
            let material = try r.u16()
            var corners: [BACCorner] = []
            for _ in 0..<cornerCount {
                let corner = BACCorner(vertexIndex: try r.u16(), u: try r.u16(), v: try r.u16())
                guard Int(corner.vertexIndex) < vertexCount else {
                    throw r.fail("part \(name): vertex index out of range")
                }
                corners.append(corner)
            }
            faces.append(BACFace(corners: corners, materialWord: material))
        }
        return (vertices, faces)
    }
}
