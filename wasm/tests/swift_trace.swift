// The Swift side of `differential.ts`: the same trace as `examples/trace.rs`, produced by
// the reference implementation. Compiled together with `Sources/` as one module.

import Foundation

@main
struct Trace {
    static func main() throws {
        let assets = try AssetBundle.load(directory: URL(fileURLWithPath: CommandLine.arguments[1]))
        let seed = UInt32(readLine()!)!
        let pipeline = try MascotPipeline(assets: assets, sizeStep: 5, seed: seed)

        var tick: UInt64 = 0
        var keys: [(command: Bool, byte: UInt8)] = []
        var sizeRequest: Int?
        var rgba: [UInt8] = []

        while let line = readLine() {
            let v = line.split(separator: " ").map { Double($0)! }
            if v[10] != 0, keys.count < 8 { keys.append((true, UInt8(v[10]))) }
            if v[11] != 0, keys.count < 8 { keys.append((false, UInt8(v[11]))) }
            if v[12] != 0 { sizeRequest = min(max(Int(v[12]), 1), 5) }

            var command: Character?
            var byte: UInt8?
            if !keys.isEmpty {
                let key = keys.removeFirst()
                if key.command { command = Character(UnicodeScalar(key.byte)) } else { byte = key.byte }
            }
            var delta = 0
            if let sizeRequest { delta = sizeRequest - pipeline.engine.sizeStep }
            sizeRequest = nil

            tick += 1
            let result = pipeline.step(InputSnapshot(
                tick: tick, nowMs: UInt64(v[0]), mode: v[1] != 0 ? .active : .inactive,
                cursor: v[2] != 0 ? ScreenPoint(x: v[3], y: v[4]) : nil,
                isDragging: v[5] != 0,
                dragPosition: v[6].isFinite && v[7].isFinite ? ScreenPoint(x: v[6], y: v[7]) : nil,
                lastKeyByte: byte, trickCommand: command, requestedSizeDelta: delta,
                screenBounds: ScreenRect(x: 0, y: 0, width: v[8], height: v[9])))

            var flags = (result.rendered ? 1 : 0) | (result.moved ? 2 : 0)
            var sound = "-"
            for effect in result.effects {
                switch effect {
                case .playSound(let name): sound = name; flags |= 4
                case .setSizeStep: flags |= 8
                default: break
                }
            }
            let buffer = pipeline.sprite.buffer
            if result.rendered {
                rgba = [UInt8](repeating: 0, count: buffer.width * buffer.height * 4)
                for i in 0..<buffer.width * buffer.height where buffer.mask[i] != 0 {
                    let c = buffer.palette[Int(buffer.indices[i])]
                    (rgba[i * 4], rgba[i * 4 + 1], rgba[i * 4 + 2], rgba[i * 4 + 3]) = (c.r, c.g, c.b, 255)
                }
            }
            var hash: UInt32 = 0x811c9dc5
            for b in rgba { hash = (hash ^ UInt32(b)) &* 0x0100_0193 }
            let motion = pipeline.engine.motion
            func hex(_ value: Double) -> String {
                let s = String(value.bitPattern, radix: 16)
                return String(repeating: "0", count: 16 - s.count) + s
            }
            let h = String(hash, radix: 16)
            print("\(flags) \(buffer.width)x\(buffer.height) \(Int(result.origin.x)),\(Int(result.origin.y)) "
                + "\(hex(motion.x)) \(hex(motion.y)) \(String(repeating: "0", count: 8 - h.count) + h) "
                + "\(pipeline.engine.sizeStep) \(sound)")
        }
    }
}
