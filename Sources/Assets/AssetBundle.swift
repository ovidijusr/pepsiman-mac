import Foundation
import PepsiContracts

/// Everything in the `assets/` directory. URL dictionaries are keyed by the lowercased file
/// name without extension (`ac1`, `xac16x10`, `start`, `active`), which matches the state names.
public struct AssetBundle: Sendable {
    public let config: TBDConfig
    public let model: BACModel
    public let atlas: TextureAtlas8
    public let motion: MotionGraph
    public let wavURLs: [String: URL]
    public let traURLs: [String: URL]
    public let iconURLs: [String: URL]

    public static func load(directory: URL, configName: String = "blue pepsi.tbd") throws -> AssetBundle {
        let config = try TBDLoader.load(url: try file(configName, in: directory))

        let folder = config.path.replacingOccurrences(of: "\\", with: "/")
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let resources = directory.appendingPathComponent(folder, isDirectory: true)

        let model = try BACLoader.load(url: try file(config.body, in: resources))
        guard let primary = config.textures.first else { throw AssetError.missing("Texture entry") }
        let alternate = try config.textures.dropFirst().first.map { try file($0, in: resources) }
        let atlas = try BMPLoader.loadAtlas(primary: try file(primary, in: resources), alternate: alternate)

        let uvFits = model.parts.allSatisfy { part in
            part.faces.allSatisfy { face in
                face.corners.allSatisfy { Int($0.u) <= atlas.width && Int($0.v) <= atlas.height }
            }
        }
        guard uvFits else {
            throw AssetError.malformed(file: config.body, reason: "UV outside the texture atlas")
        }

        return AssetBundle(
            config: config,
            model: model,
            atlas: atlas,
            motion: try MOTLoader.load(url: try file(config.motorFile, in: resources)),
            wavURLs: try files(withExtension: "wav", in: resources),
            traURLs: try files(withExtension: "tra", in: resources),
            iconURLs: try files(withExtension: "ico", in: directory))
    }

    private static func contents(of directory: URL) throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
    }

    /// Case-insensitive lookup: the assets come from Windows and mix `.wav` and `.WAV`.
    private static func file(_ name: String, in directory: URL) throws -> URL {
        guard let url = try contents(of: directory).first(where: {
            $0.lastPathComponent.caseInsensitiveCompare(name) == .orderedSame
        }) else { throw AssetError.missing(name) }
        return url
    }

    private static func files(withExtension ext: String, in directory: URL) throws -> [String: URL] {
        var result: [String: URL] = [:]
        for url in try contents(of: directory) where url.pathExtension.lowercased() == ext {
            result[url.deletingPathExtension().lastPathComponent.lowercased()] = url
        }
        return result
    }
}
