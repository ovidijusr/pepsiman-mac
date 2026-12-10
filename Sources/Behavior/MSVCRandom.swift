/// MSVC CRT `rand` (00412c40). One instance is shared by every call site so that the
/// call order of `specs/behavior.md` §11.4 replays exactly.
public struct MSVCRandom: Sendable, Equatable {
    public static let max: Int = 32767
    public private(set) var state: UInt32

    /// `srand(seed)`. The original seeds with `time(NULL)`.
    public init(seed: UInt32) { state = seed }

    public mutating func next() -> Int {
        state = state &* 214013 &+ 2531011
        return Int((state >> 16) & 0x7fff)
    }

    /// `rand() / 32767`, in 0...1.
    mutating func unit() -> Double { Double(next()) / Double(Self.max) }
}
