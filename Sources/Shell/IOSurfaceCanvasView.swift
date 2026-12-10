import AppKit
import IOSurface
import PepsiContracts

/// Layer-hosting view that blits a `FrameBuffer8` into one of two `IOSurface`s and swaps it
/// onto `layer.contents`. Row 0 of the frame buffer is the top row.
public final class IOSurfaceCanvasView: NSView {
    public static let hitTestReach: CGFloat = 40

    private let canvasLayer = CALayer()
    private var surfaces: [IOSurface] = []
    private var backIndex = 0
    /// Own copy of the last mask. Retaining the caller's buffer would force a copy-on-write
    /// allocation on the renderer's next frame.
    private var hitBuffer = FrameBuffer8(width: 0, height: 0, palette: [])
    private var lut = [UInt32](repeating: 0, count: 256)

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        canvasLayer.magnificationFilter = .nearest
        canvasLayer.minificationFilter = .nearest
        canvasLayer.contentsGravity = .resize
        // Assigning `layer` before `wantsLayer` makes this layer-hosting: AppKit never
        // overwrites `contents`.
        let host = CALayer()
        host.addSublayer(canvasLayer)
        layer = host
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    public override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    public func present(_ buffer: FrameBuffer8, pointsPerPixel: CGFloat) {
        let width = buffer.width
        let height = buffer.height
        let count = width * height
        guard width > 0, height > 0,
              buffer.indices.count == count, buffer.mask.count == count else { return }

        if hitBuffer.width != width || hitBuffer.height != height {
            surfaces = (0..<2).compactMap { _ in Self.makeSurface(width: width, height: height) }
            hitBuffer = FrameBuffer8(width: width, height: height, palette: [])
            backIndex = 0
        }
        guard surfaces.count == 2 else { return }

        let surface = surfaces[backIndex]
        blit(buffer, into: surface)
        hitBuffer.mask.withUnsafeMutableBufferPointer { destination in
            buffer.mask.withUnsafeBufferPointer { source in
                destination.baseAddress!.update(from: source.baseAddress!, count: count)
            }
        }

        let target = CGRect(
            x: MascotPanel.margin,
            y: MascotPanel.margin,
            width: CGFloat(width) * pointsPerPixel,
            height: CGFloat(height) * pointsPerPixel
        )
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if canvasLayer.frame != target { canvasLayer.frame = target }
        canvasLayer.contents = surface
        CATransaction.commit()
        backIndex ^= 1
    }

    /// Whether the screen point lies on an opaque mascot pixel.
    public func isOpaque(atScreenPoint point: NSPoint) -> Bool {
        guard let window, hitBuffer.width > 0 else { return false }
        let local = convert(window.convertPoint(fromScreen: point), from: nil)
        let image = canvasLayer.frame
        guard image.width > 0, image.height > 0 else { return false }
        let x = ((local.x - image.minX) / image.width * CGFloat(hitBuffer.width)).rounded(.down)
        let y = ((image.maxY - local.y) / image.height * CGFloat(hitBuffer.height)).rounded(.down)
        return hitBuffer.isOpaque(x: Int(x), y: Int(y))
    }

    /// Makes transparent pixels click-through. The per-pixel lookup runs only when the cursor is
    /// within `hitTestReach` of the panel.
    public func updateClickThrough(panel: NSPanel, cursor: NSPoint) {
        let near = panel.frame.insetBy(dx: -Self.hitTestReach, dy: -Self.hitTestReach).contains(cursor)
        let ignores = !(near && isOpaque(atScreenPoint: cursor))
        if panel.ignoresMouseEvents != ignores { panel.ignoresMouseEvents = ignores }
    }

    private func blit(_ buffer: FrameBuffer8, into surface: IOSurface) {
        let entries = min(buffer.palette.count, 256)
        for i in 0..<256 {
            guard i < entries else { lut[i] = 0xFF00_0000; continue }
            let c = buffer.palette[i]
            lut[i] = 0xFF00_0000 | UInt32(c.r) << 16 | UInt32(c.g) << 8 | UInt32(c.b)
        }

        surface.lock(options: [], seed: nil)
        defer { surface.unlock(options: [], seed: nil) }
        let base = surface.baseAddress
        let stride = surface.bytesPerRow
        let width = buffer.width

        buffer.indices.withUnsafeBufferPointer { indices in
            buffer.mask.withUnsafeBufferPointer { mask in
                lut.withUnsafeBufferPointer { lut in
                    for y in 0..<buffer.height {
                        let row = (base + y * stride).assumingMemoryBound(to: UInt32.self)
                        let offset = y * width
                        for x in 0..<width {
                            // Mask is binary, so transparent = all zero (valid premultiplied alpha).
                            row[x] = mask[offset + x] == 0 ? 0 : lut[Int(indices[offset + x])]
                        }
                    }
                }
            }
        }
    }

    private static func makeSurface(width: Int, height: Int) -> IOSurface? {
        let bytesPerRow = IOSurfaceAlignProperty(kIOSurfaceBytesPerRow, width * 4)
        let surface = IOSurface(properties: [
            .width: width,
            .height: height,
            .bytesPerElement: 4,
            .bytesPerRow: bytesPerRow,
            .pixelFormat: kCVPixelFormatType_32BGRA
        ])
        if let surface, let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)?.copyPropertyList() {
            IOSurfaceSetValue(unsafeBitCast(surface, to: IOSurfaceRef.self), kIOSurfaceColorSpace, colorSpace)
        }
        return surface
    }
}
