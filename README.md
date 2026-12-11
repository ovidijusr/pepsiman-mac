# Pepsiman New Blue Model — macOS & WebAssembly Port

A reverse-engineered, pixel-exact native **macOS (AppKit)** and **WebAssembly (Rust)** reimplementation of the 1998 Windows 95/98 desktop mascot *"Desktop Character: Pepsiman New Blue Model"* (Orsen).

- **Live Win95 Browser Demo:** https://pepsiman.ovi.lt
- **macOS Download (Signed & Notarized, Apple Silicon):** [Latest Release](https://github.com/ovidijusr/pepsiman-mac/releases/latest)
- **Write-up:** https://ovi.lt/log/pepsiman-1998-desktop-toy/

## Highlights
- **Pixel-exact to the 1998 Windows binary:** Verified against a deterministic 300-tick Frida capture of the original `blue pepsi.exe` — **300/300 frames exact (0 mismatched pixels out of 1,770,533)** and **0.0 max error** across 900 skeletal pose matrices.
- **Resource-efficient native macOS app:** Pure AppKit (`LSUIElement`), CPU software rasterizer into double-buffered `IOSurface` with `.nearest` scaling (~85 µs/tick in Release, <1% CPU, no GPU/Metal wakeups, automatic pause on display sleep/occlusion, **zero macOS permissions required**).
- **Authentic controls:** Click Pepsiman or the menu bar icon to activate, drag to reposition, use the classic 6×2 floating button palette or hotkeys (`S, T, B, H, K, W, M, V, C` for tricks, `Ctrl+L` / `Ctrl+S` for size, `Cmd+Q` / `Ctrl+Q` to quit). Focusing another app switches him to Inactive mode, where he wanders behind windows.
- **WebAssembly Win95 Desktop:** A Rust implementation of the same specification compiled to `wasm32-unknown-unknown` with zero runtime dependencies, running inside a Win95 desktop UI with Web Audio.

## Building from Source

### macOS (Swift 5.9+, macOS 14+)
```bash
swift build -c release
.build/release/PepsiApp --assets /path/to/assets
```

### WebAssembly + Win95 Web UI (Rust + Bun)
```bash
cargo build --manifest-path wasm/Cargo.toml --release --target wasm32-unknown-unknown
bun run web/build.ts
bun run web/server.ts
```

## License
Source code is released under the [MIT License](LICENSE). Original 1998 character data, textures, sounds, and bitmaps belong to their respective rights holders.
