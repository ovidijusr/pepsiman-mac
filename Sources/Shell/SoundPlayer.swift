import AVFoundation

/// Single-slot, on-demand sound playback. A player exists only while a sound is audible.
@MainActor
public final class SoundPlayer: NSObject, AVAudioPlayerDelegate {
    private var player: AVAudioPlayer?
    private var completion: (() -> Void)?
    /// When false, `play` does nothing (completions still run).
    public var isEnabled = true

    public override init() { super.init() }

    public func play(contentsOf url: URL) {
        start { try AVAudioPlayer(contentsOf: url) }
    }

    /// Plays `url` and calls `completion` once, when it finishes, fails, is replaced or stopped,
    /// or after `timeout` seconds, whichever comes first. For `end.wav` before quitting.
    public func play(contentsOf url: URL, timeout: TimeInterval, completion: @escaping () -> Void) {
        start { try AVAudioPlayer(contentsOf: url) }
        guard player != nil else { return completion() }
        self.completion = completion
        let id = player.map(ObjectIdentifier.init)
        DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, let player = self.player, ObjectIdentifier(player) == id else { return }
                self.stop()
            }
        }
    }

    public func play(data: Data) {
        start { try AVAudioPlayer(data: data) }
    }

    public func stop() {
        player?.stop()
        player = nil
        finish()
    }

    private func finish() {
        let done = completion
        completion = nil
        done?()
    }

    private func start(_ make: () throws -> AVAudioPlayer) {
        stop()
        guard isEnabled else { return }
        // A missing or unreadable sound is not worth interrupting the mascot for.
        guard let next = try? make() else { return }
        next.delegate = self
        player = next
        if !next.play() { player = nil }
    }

    private func release(_ finished: ObjectIdentifier) {
        // A late callback from a replaced sound must not release the current one.
        if let player, ObjectIdentifier(player) == finished {
            self.player = nil
            finish()
        }
    }

    public nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        let id = ObjectIdentifier(player)
        Task { @MainActor in self.release(id) }
    }

    public nonisolated func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
        let id = ObjectIdentifier(player)
        Task { @MainActor in self.release(id) }
    }
}
