import Foundation

/// Parsed representation of `pepsiman.bac` (47 hierarchical parts, 1,500 vertices, 1,640 faces).
public struct BACModel: Sendable, Equatable {
    public let magic: UInt32
    public let unknownU1: UInt32 // VERIFY
    public let unknownU2: UInt32 // VERIFY
    public let unknownU3: UInt32 // VERIFY
    public let unknownU4: UInt32 // VERIFY
    public let unknownU5: UInt32 // VERIFY
    public let unknownU6: UInt32 // VERIFY
    public let parts: [BACPart]

    public init(
        magic: UInt32,
        unknownU1: UInt32,
        unknownU2: UInt32,
        unknownU3: UInt32,
        unknownU4: UInt32,
        unknownU5: UInt32,
        unknownU6: UInt32,
        parts: [BACPart]
    ) {
        self.magic = magic
        self.unknownU1 = unknownU1
        self.unknownU2 = unknownU2
        self.unknownU3 = unknownU3
        self.unknownU4 = unknownU4
        self.unknownU5 = unknownU5
        self.unknownU6 = unknownU6
        self.parts = parts
    }
}

public struct BACPart: Sendable, Equatable {
    public let index: Int
    public let name: String
    public let flag0: UInt8 // VERIFY: tree push/pop marker
    public let flag1: UInt8 // VERIFY: tree push/pop marker
    public let parentIndex: Int? // Populated once tree flag semantics are verified
    public let headerWord: UInt32 // VERIFY: per-part unknown word
    public let vertices: [BACVertex]
    public let faces: [BACFace]

    public init(
        index: Int,
        name: String,
        flag0: UInt8,
        flag1: UInt8,
        parentIndex: Int?,
        headerWord: UInt32,
        vertices: [BACVertex],
        faces: [BACFace]
    ) {
        self.index = index
        self.name = name
        self.flag0 = flag0
        self.flag1 = flag1
        self.parentIndex = parentIndex
        self.headerWord = headerWord
        self.vertices = vertices
        self.faces = faces
    }
}

public struct BACVertex: Sendable, Equatable {
    public let x: Float
    public let y: Float
    public let z: Float

    public init(x: Float, y: Float, z: Float) {
        self.x = x
        self.y = y
        self.z = z
    }
}

public struct BACCorner: Sendable, Equatable {
    public let vertexIndex: UInt16
    /// Integer pixel U coordinate into the 834x1936 texture atlas.
    public let u: UInt16
    /// Integer pixel V coordinate into the 834x1936 texture atlas.
    public let v: UInt16

    public init(vertexIndex: UInt16, u: UInt16, v: UInt16) {
        self.vertexIndex = vertexIndex
        self.u = u
        self.v = v
    }
}

public struct BACFace: Sendable, Equatable {
    /// 3 (triangle) or 4 (quad) corners.
    public let corners: [BACCorner]
    public let materialWord: UInt16 // Observed 0xFFFF; VERIFY

    public init(corners: [BACCorner], materialWord: UInt16) {
        self.corners = corners
        self.materialWord = materialWord
    }
}
