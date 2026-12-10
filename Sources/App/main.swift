import AppKit

let options: AppOptions
do {
    options = try AppOptions.parse(CommandLine.arguments)
} catch {
    FileHandle.standardError.write(Data("\(error)\n".utf8))
    exit(2)
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let controller = AppController(options: options)
    app.delegate = controller
    // A menu bar item, no Dock icon, like the original's tray-only presence.
    app.setActivationPolicy(.accessory)
    withExtendedLifetime(controller) { app.run() }
}
