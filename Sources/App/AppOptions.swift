import Foundation

/// Command line: `PepsiApp [--smoke-seconds N] [--mute] [--seed N] [--assets DIR]`.
struct AppOptions {
    /// Quit by itself after this many seconds and print tick statistics.
    var smokeSeconds: Double?
    var mute = false
    /// The original seeds `rand` with `time(NULL)`.
    var seed = UInt32(truncatingIfNeeded: time(nil))
    var assetsPath: String?

    static let usage = "usage: PepsiApp [--smoke-seconds N] [--mute] [--seed N] [--assets DIR]"

    static func parse(_ arguments: [String]) throws -> AppOptions {
        var options = AppOptions()
        var rest = arguments.dropFirst()
        func value(_ flag: String) throws -> String {
            guard let next = rest.popFirst() else { throw AppError.usage("\(flag) needs a value") }
            return next
        }
        while let flag = rest.popFirst() {
            switch flag {
            case "--smoke-seconds":
                guard let seconds = Double(try value(flag)), seconds > 0 else {
                    throw AppError.usage("--smoke-seconds needs a positive number")
                }
                options.smokeSeconds = seconds
            case "--mute":
                options.mute = true
            case "--seed":
                guard let seed = UInt32(try value(flag)) else { throw AppError.usage("--seed needs a UInt32") }
                options.seed = seed
            case "--assets":
                options.assetsPath = try value(flag)
            case "-h", "--help":
                throw AppError.usage(nil)
            default:
                // LaunchServices passes `-psn_…` and AppKit `-NSKey value` pairs; leave them be.
                if flag.hasPrefix("-psn_") || flag.hasPrefix("-NS") || flag.hasPrefix("-Apple") {
                    if flag.hasPrefix("-NS") || flag.hasPrefix("-Apple") { _ = rest.popFirst() }
                    continue
                }
                throw AppError.usage("unknown argument \(flag)")
            }
        }
        return options
    }
}

enum AppError: Error, CustomStringConvertible {
    case usage(String?)
    case assetsNotFound([URL])

    var description: String {
        switch self {
        case .usage(let message):
            return [message, AppOptions.usage].compactMap { $0 }.joined(separator: "\n")
        case .assetsNotFound(let tried):
            return "PepsiApp: no assets directory found. Tried:\n"
                + tried.map { "  \($0.path)" }.joined(separator: "\n")
                + "\nSet PEPSIMAN_ASSETS to the folder that holds `blue pepsi.tbd`."
        }
    }
}
