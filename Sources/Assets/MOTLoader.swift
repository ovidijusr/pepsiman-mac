import Foundation
import PepsiContracts

/// Parser for `figure.mot`.
///
///     # <baseSpeed> <yOffset>
///     <state>  [#comment]            (not indented)
///         <header lines>             (indented; ends with the first lone clip name)
///         <to> <mode> [bridge] [int...]
///
/// `rawHeaderValues` has one entry per header line (tokens joined by a single space), so
/// that an optional extra line such as `20 1` in `ac8` cannot shift the earlier fields.
/// The last entry is always the lone clip name that closes the header.
public enum MOTLoader {
    public static func load(url: URL) throws -> MotionGraph {
        try parse(Data(contentsOf: url), file: url.lastPathComponent)
    }

    public static func parse(_ data: Data, file: String = "mot") throws -> MotionGraph {
        var lineNumber = 1
        func fail(_ reason: String) -> AssetError {
            .malformed(file: file, reason: "line \(lineNumber): \(reason)")
        }

        let lines = try TextDecoding.decode(data, file: file)
            .split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        let first = lines.first?.split(whereSeparator: \.isWhitespace).map(String.init) ?? []
        guard first.count == 3, first[0] == "#",
              let baseSpeed = Double(first[1]), let yOffset = Int(first[2])
        else { throw fail("expected '# <baseSpeed> <yOffset>'") }

        var states: [String: MotionState] = [:]
        var name: String?
        var comment: String?
        var header: [String] = []
        var transitions: [MotionTransition] = []
        var headerClosed = false

        func finishState() throws {
            guard let name else { return }
            guard headerClosed else { throw fail("state \(name): header has no closing clip name") }
            guard states[name] == nil else { throw fail("duplicate state \(name)") }
            states[name] = MotionState(
                name: name, comment: comment, rawHeaderValues: header, transitions: transitions)
        }

        for line in lines.dropFirst() {
            lineNumber += 1
            let hash = line.firstIndex(of: "#")
            let tokens = line[..<(hash ?? line.endIndex)]
                .split(whereSeparator: \.isWhitespace).map(String.init)
            if tokens.isEmpty { continue }

            if line.first?.isWhitespace == false {
                try finishState()
                guard tokens.count == 1 else { throw fail("bad state line") }
                name = tokens[0]
                comment = hash.map { line[line.index(after: $0)...].trimmingCharacters(in: .whitespaces) }
                header = []
                transitions = []
                headerClosed = false
            } else if let from = name {
                if !headerClosed {
                    header.append(tokens.joined(separator: " "))
                    headerClosed = tokens.count == 1 && tokens[0].first?.isLetter == true
                } else {
                    guard tokens.count >= 2 else { throw fail("transition needs a target and a mode") }
                    let params = try tokens.dropFirst(3).map { token -> Int in
                        guard let value = Int(token) else { throw fail("non-integer parameter \(token)") }
                        return value
                    }
                    transitions.append(MotionTransition(
                        from: from, to: tokens[0], rawMode: tokens[1],
                        bridgeClip: tokens.count > 2 ? tokens[2] : nil, params: params))
                }
            } else {
                throw fail("indented line before the first state")
            }
        }
        try finishState()

        return MotionGraph(baseSpeed: baseSpeed, yOffset: yOffset, states: states)
    }
}
