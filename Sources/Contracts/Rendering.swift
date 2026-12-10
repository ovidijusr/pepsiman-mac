import Foundation

public struct BGRA8: Sendable, Equatable {
    public var b: UInt8
    public var g: UInt8
    public var r: UInt8
    public var a: UInt8

    public init(r: UInt8, g: UInt8, b: UInt8, a: UInt8 = 255) {
        self.b = b
        self.g = g
        self.r = r
        self.a = a
    }
}

public enum TextureID: Int, Sendable, Equatable, Hashable {
    case primary = 0
    case alternateExpression = 1
}

/// Compact patch representing differing pixels between `pepsi(blue).bmp` and `pepsi(blue)2.bmp`.
public struct TexturePatch8: Sendable, Equatable {
    public let x: Int
    public let y: Int
    public let width: Int
    public let height: Int
    public let indices: [UInt8]

    public init(x: Int, y: Int, width: Int, height: Int, indices: [UInt8]) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
        self.indices = indices
    }
}

/// 8-bit palettized texture atlas (834x1936 = 1.6 MB) + 256-color LUT + alternate expression patches.
public struct TextureAtlas8: Sendable, Equatable {
    public let width: Int
    public let height: Int
    public let palette: [BGRA8] // 256 entries
    public let pixels: [UInt8]  // width * height
    public let alternatePatches: [TexturePatch8]

    public init(
        width: Int,
        height: Int,
        palette: [BGRA8],
        pixels: [UInt8],
        alternatePatches: [TexturePatch8] = []
    ) {
        self.width = width
        self.height = height
        self.palette = palette
        self.pixels = pixels
        self.alternatePatches = alternatePatches
    }
}

/// Indexed 8-bit framebuffer matching the original GDI DIB output, with a separate alpha/coverage mask.
public struct FrameBuffer8: Sendable {
    public let width: Int
    public let height: Int
    /// Palette index per pixel (0 = transparent when `mask[i] == 0`).
    public var indices: [UInt8]
    /// 0 = transparent, 255 = opaque (also used for O(1) click-through hit-testing).
    public var mask: [UInt8]
    /// 256-entry BGRA palette used when blitting to IOSurface.
    public var palette: [BGRA8]

    public init(width: Int, height: Int, palette: [BGRA8]) {
        self.width = width
        self.height = height
        self.indices = [UInt8](repeating: 0, count: width * height)
        self.mask = [UInt8](repeating: 0, count: width * height)
        self.palette = palette
    }

    public mutating func clear() {
        indices.withUnsafeMutableBufferPointer { $0.initialize(repeating: 0) }
        mask.withUnsafeMutableBufferPointer { $0.initialize(repeating: 0) }
    }

    @inline(__always)
    public func isOpaque(x: Int, y: Int) -> Bool {
        guard x >= 0, x < width, y >= 0, y < height else { return false }
        return mask[y * width + x] != 0
    }
}

/// Camera & scale parameters for projection (exact formulas verified in Phase 0 / `specs/render.md`).
public struct Camera: Sendable, Equatable {
    public var sizeStep: Int
    public var yOffset: Float
    public var yawRadians: Float

    public init(sizeStep: Int = 5, yOffset: Float = -60, yawRadians: Float = 0) {
        self.sizeStep = sizeStep
        self.yOffset = yOffset
        self.yawRadians = yawRadians
    }
}

public protocol Rasterizer: Sendable {
    func render(
        model: BACModel,
        transforms: [PartTransform],
        atlas: TextureAtlas8,
        camera: Camera,
        texture: TextureID,
        into buffer: inout FrameBuffer8
    )
}
