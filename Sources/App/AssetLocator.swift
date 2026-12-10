import Foundation

/// Finds the `assets/` folder (the one holding `blue pepsi.tbd`).
enum AssetLocator {
    static let marker = "blue pepsi.tbd"
    static let developmentPath = "/Users/ovi/projects/pepsiman-mac/assets"

    /// In order: `--assets`, `$PEPSIMAN_ASSETS`, the bundle's `Resources/assets`, `assets/` next
    /// to the executable or in one of its parents (so `.build/<config>/PepsiApp` finds the
    /// checkout's folder), then the development checkout.
    static func candidates(explicit: String?) -> [URL] {
        var urls: [URL] = []
        if let explicit { urls.append(URL(fileURLWithPath: explicit)) }
        if let env = ProcessInfo.processInfo.environment["PEPSIMAN_ASSETS"], !env.isEmpty {
            urls.append(URL(fileURLWithPath: env))
        }
        if let resources = Bundle.main.resourceURL { urls.append(resources.appendingPathComponent("assets")) }
        if let executable = Bundle.main.executableURL?.resolvingSymlinksInPath() {
            var directory = executable.deletingLastPathComponent()
            for _ in 0..<5 {
                urls.append(directory.appendingPathComponent("assets"))
                directory = directory.deletingLastPathComponent()
            }
        }
        urls.append(URL(fileURLWithPath: developmentPath))
        var seen = Set<String>()
        return urls.map(\.standardizedFileURL).filter { seen.insert($0.path).inserted }
    }

    static func resolve(explicit: String?) throws -> URL {
        let tried = candidates(explicit: explicit)
        guard let found = tried.first(where: {
            FileManager.default.fileExists(atPath: $0.appendingPathComponent(marker).path)
        }) else { throw AppError.assetsNotFound(tried) }
        return found
    }
}
