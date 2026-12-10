import Foundation

/// Parsed `blue pepsi.tbd` (an INI file with one `[Settings]` section).
public struct TBDConfig: Sendable, Equatable {
    /// Resource folder, verbatim (Windows style, e.g. `blue pepsi\`).
    public let path: String
    public let body: String
    public let textures: [String]
    public let baseSpeed: Double
    public let motorFile: String
    public let yOffset: Int
    /// Every key/value of `[Settings]`, verbatim.
    public let values: [String: String]
}

public enum TBDLoader {
    public static func load(url: URL) throws -> TBDConfig {
        try parse(Data(contentsOf: url), file: url.lastPathComponent)
    }

    public static func parse(_ data: Data, file: String = "tbd") throws -> TBDConfig {
        func fail(_ reason: String) -> AssetError { .malformed(file: file, reason: reason) }

        var section = ""
        var values: [String: String] = [:]
        for raw in try TextDecoding.decode(data, file: file).split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix(";") { continue }
            if line.hasPrefix("["), line.hasSuffix("]") {
                section = String(line.dropFirst().dropLast())
                continue
            }
            guard let eq = line.firstIndex(of: "=") else { throw fail("line without '=': \(line)") }
            guard section == "Settings" else { continue }
            values[line[..<eq].trimmingCharacters(in: .whitespaces)] =
                line[line.index(after: eq)...].trimmingCharacters(in: .whitespaces)
        }

        func string(_ key: String) throws -> String {
            guard let v = values[key], !v.isEmpty else { throw fail("missing key \(key)") }
            return v
        }
        guard let baseSpeed = Double(try string("BaseSpeed")) else { throw fail("bad BaseSpeed") }
        guard let yOffset = Int(try string("YOffset")) else { throw fail("bad YOffset") }
        return TBDConfig(
            path: try string("Path"),
            body: try string("Body"),
            textures: try string("Texture").split(separator: ",").map {
                $0.trimmingCharacters(in: .whitespaces)
            },
            baseSpeed: baseSpeed,
            motorFile: try string("MotorFile"),
            yOffset: yOffset,
            values: values)
    }
}
