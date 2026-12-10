import AppKit
import PepsiContracts
import PepsiAssets
import PepsiBehavior
import PepsiPipeline
import PepsiShell

/// Wires the assets, the AppKit-free `MascotPipeline` and the `ShellController` together.
@MainActor
final class AppController: NSObject, NSApplicationDelegate {
    /// The tray menu's trick entries (`specs/behavior.md` §10.3), in menu order.
    static let tricks: [StatusAction] = [
        StatusAction(title: "Shuwaa! (S)", hotkey: "s"),
        StatusAction(title: "Backflip (T)", hotkey: "t"),
        StatusAction(title: "Snowboard (B)", hotkey: "b"),
        StatusAction(title: "Training 1 (H)", hotkey: "h"),
        StatusAction(title: "Training 2 (K)", hotkey: "k"),
        StatusAction(title: "Training 3 (W)", hotkey: "w"),
        StatusAction(title: "Vending machine 1 (M)", hotkey: "m"),
        StatusAction(title: "Vending machine 2 (V)", hotkey: "v"),
        StatusAction(title: "Turn into a can (C)", hotkey: "c"),
    ]

    private let options: AppOptions
    private let shell = ShellController()
    private var pipeline: MascotPipeline!
    private var stats = Stats()
    private var isQuitting = false

    init(options: AppOptions) {
        self.options = options
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let directory: URL
        do {
            directory = try AssetLocator.resolve(explicit: options.assetsPath)
            let assets = try AssetBundle.load(directory: directory)
            pipeline = try MascotPipeline(assets: assets, sizeStep: ScreenScale.load(), seed: options.seed)
            log("assets \(directory.path), seed \(options.seed), size step \(pipeline.engine.sizeStep)")
        } catch {
            FileHandle.standardError.write(Data("PepsiApp: \(error)\n".utf8))
            exit(1)
        }

        let icons = pipeline.assets.iconURLs
        shell.statusIcons = (
            StatusBarController.loadIcon(icons["active"], template: false),
            StatusBarController.loadIcon(icons["inactive"], template: true)
        )
        shell.actions = Self.tricks
        shell.sizeStep = pipeline.engine.sizeStep
        shell.menuButtonsDirectory = directory.appendingPathComponent("menu", isDirectory: true)
        let defaults = UserDefaults.standard
        if defaults.object(forKey: "MenuDialog") != nil {
            shell.showMenuPaletteOnStart = defaults.bool(forKey: "MenuDialog")
        } else {
            shell.showMenuPaletteOnStart = true
        }
        shell.onMenuPaletteVisibilityChange = { visible in
            UserDefaults.standard.set(visible, forKey: "MenuDialog")
        }
        shell.soundPlayer.isEnabled = !options.mute
        let motion = pipeline.engine.motion
        shell.characterPosition = ScreenPoint(x: motion.x, y: motion.y)
        shell.onTick = { [unowned self] input in tick(input) }
        shell.onQuit = { NSApp.terminate(nil) }
        shell.start()
        // The original's new top-most frame takes the focus at launch, so it starts Active.
        shell.activate()

        if let seconds = options.smokeSeconds {
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds) {
                MainActor.assumeIsolated { NSApp.terminate(nil) }
            }
        }
    }

    private func tick(_ input: InputSnapshot) {
        let start = DispatchTime.now().uptimeNanoseconds
        let result = pipeline.step(input)
        let simulated = DispatchTime.now().uptimeNanoseconds
        for effect in result.effects {
            switch effect {
            case .playSound(let name):
                play(name)
            case .setSizeStep(let step):
                shell.sizeStep = step
                ScreenScale.save(step)
            default:
                break
            }
        }

        let motion = pipeline.engine.motion
        shell.characterPosition = ScreenPoint(x: motion.x, y: motion.y)
        if result.rendered {
            shell.present(pipeline.sprite.buffer, anchor: result.origin)
        } else if result.moved {
            shell.move(anchor: result.origin)
        }
        stats.record(result, motion: motion.motionName, nowMs: input.nowMs,
                     pipeline: simulated - start, total: DispatchTime.now().uptimeNanoseconds - start)
    }

    private func play(_ name: String) {
        guard let url = pipeline.assets.wavURLs[name] else { return }
        shell.soundPlayer.play(contentsOf: url)
        stats.sounds.append(name)
    }

    /// `~CMainFrame` closes the window, then plays `end.wav` synchronously, then the tray icon
    /// goes. Here: stop ticking and hide, play it to the end (at most 5 s), then quit.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !isQuitting else { return .terminateLater }
        isQuitting = true
        if options.smokeSeconds != nil { print(stats.report(pipeline)) }
        shell.stop()

        let name = pipeline.engine.shutdownEffects().compactMap { effect -> String? in
            if case .playSound(let name) = effect { return name }
            return nil
        }.first
        guard !options.mute, let name, let url = pipeline.assets.wavURLs[name] else { return .terminateNow }
        shell.soundPlayer.play(contentsOf: url, timeout: 5) {
            // Never reply from inside `applicationShouldTerminate` itself.
            DispatchQueue.main.async { NSApp.reply(toApplicationShouldTerminate: true) }
        }
        return .terminateLater
    }

    private func log(_ message: String) {
        if options.smokeSeconds != nil { print("PepsiApp: \(message)") }
    }
}

/// The original's `ScreenScale` profile string (`"2.5"` … `"1.4"`), kept in `UserDefaults`.
enum ScreenScale {
    static let key = "ScreenScale"
    static let values = ["1.4", "1.8", "2.0", "2.2", "2.5"]

    static func load(_ defaults: UserDefaults = .standard) -> Int {
        let stored = defaults.object(forKey: key)
        let scale = (stored as? String).flatMap(Double.init) ?? (stored as? Double) ?? 2.5
        let nearest = values.indices.min { abs(Double(values[$0])! - scale) < abs(Double(values[$1])! - scale) }
        return (nearest ?? values.count - 1) + 1
    }

    static func save(_ step: Int, _ defaults: UserDefaults = .standard) {
        defaults.set(values[min(max(step, 1), values.count) - 1], forKey: key)
    }
}

/// Smoke-run counters, printed on exit with `--smoke-seconds`.
private struct Stats {
    var ticks = 0, renders = 0, movesOnly = 0, idle = 0
    var totalNanoseconds: UInt64 = 0, worstNanoseconds: UInt64 = 0, pipelineNanoseconds: UInt64 = 0
    var firstMs: UInt64?, lastMs: UInt64 = 0
    var motions: [String] = []
    var sounds: [String] = []

    mutating func record(_ result: PipelineTick, motion: String, nowMs: UInt64, pipeline: UInt64, total nanoseconds: UInt64) {
        ticks += 1
        if firstMs == nil { firstMs = nowMs }
        lastMs = nowMs
        pipelineNanoseconds += pipeline
        if result.rendered { renders += 1 } else if result.moved { movesOnly += 1 } else { idle += 1 }
        totalNanoseconds += nanoseconds
        worstNanoseconds = max(worstNanoseconds, nanoseconds)
        if motions.last != motion { motions.append(motion) }
    }

    func report(_ pipeline: MascotPipeline) -> String {
        let n = Double(max(ticks, 1))
        let mean = Double(totalNanoseconds) / n / 1000
        let simulation = Double(pipelineNanoseconds) / n / 1000
        let hz = ticks > 1 ? Double(ticks - 1) * 1000 / Double(lastMs - (firstMs ?? lastMs)) : 0
        let motion = pipeline.engine.motion
        return String(
            format: "PepsiApp smoke: %d ticks at %.2f Hz, %d renders, %d moves only, %d idle; "
                + "per tick mean %.1f us (pipeline %.1f us), worst %.1f us; at (%.1f, %.1f) heading %.3f; "
                + "motions %@; sounds %@",
            ticks, hz, renders, movesOnly, idle, mean, simulation, Double(worstNanoseconds) / 1000,
            motion.x, motion.y, motion.heading,
            motions.suffix(12).joined(separator: ">"), sounds.joined(separator: ","))
    }
}
