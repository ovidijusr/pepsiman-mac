import Foundation

public enum AssetError: Error, Equatable, CustomStringConvertible {
    case malformed(file: String, reason: String)
    case missing(String)

    public var description: String {
        switch self {
        case let .malformed(file, reason): return "\(file): \(reason)"
        case let .missing(what): return "missing asset: \(what)"
        }
    }
}

/// Bounds-checked little-endian cursor over a whole file.
struct BinaryReader {
    let bytes: [UInt8]
    let file: String
    var offset = 0

    init(data: Data, file: String) {
        self.bytes = [UInt8](data)
        self.file = file
    }

    func fail(_ reason: String) -> AssetError {
        .malformed(file: file, reason: "\(reason) (offset \(offset))")
    }

    mutating func read(_ count: Int) throws -> ArraySlice<UInt8> {
        guard count >= 0, offset >= 0, count <= bytes.count - offset else {
            throw fail("truncated: need \(count) bytes")
        }
        defer { offset += count }
        return bytes[offset..<offset + count]
    }

    mutating func u8() throws -> UInt8 { try read(1).first! }

    mutating func u16() throws -> UInt16 {
        try read(2).reversed().reduce(0) { $0 << 8 | UInt16($1) }
    }

    mutating func u32() throws -> UInt32 {
        try read(4).reversed().reduce(0) { $0 << 8 | UInt32($1) }
    }

    mutating func i32() throws -> Int32 { Int32(bitPattern: try u32()) }

    mutating func f32() throws -> Float { Float(bitPattern: try u32()) }

    mutating func cString() throws -> String {
        guard offset < bytes.count, let end = bytes[offset...].firstIndex(of: 0) else {
            throw fail("unterminated string")
        }
        let raw = try read(end - offset)
        offset += 1
        return try TextDecoding.decode(Data(raw), file: file)
    }
}

enum TextDecoding {
    /// Pure ASCII is decoded directly so that 0x5C stays a backslash; anything else is
    /// treated as Windows code page 932 (Japanese Shift-JIS).
    static func decode(_ data: Data, file: String) throws -> String {
        if data.allSatisfy({ $0 < 0x80 }) {
            return String(decoding: data, as: UTF8.self)
        }
        let cp932 = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(
            CFStringEncoding(CFStringEncodings.dosJapanese.rawValue)))
        guard let text = String(data: data, encoding: cp932) else {
            throw AssetError.malformed(file: file, reason: "not ASCII or Shift-JIS")
        }
        return text
    }
}
