import Foundation
import simd

/// Share the joints of complete cells. Each joint contributes six faces
/// before connections. Each beam replaces two joint faces with four sides.
struct EarthHeightfieldWireframe: Sendable
{
    static let batch = 16384

    struct Connections: Sendable
    {
        // Neighbor indices in north, east, south, west order.
        private(set) var links = [SIMD4<UInt32>]()
        private(set) var edges = 0

        mutating func addNode()
        {
            links.append(SIMD4(repeating: .max))
        }

        mutating func addCell(_ a: UInt32, _ b: UInt32, _ c: UInt32, _ d: UInt32)
        {
            connect(a, b, side: 1)
            connect(c, d, side: 1)
            connect(a, c, side: 2)
            connect(b, d, side: 2)
        }

        private mutating func connect(_ start: UInt32, _ end: UInt32, side: Int)
        {
            guard links[Int(start)][side] == .max else { return }
            links[Int(start)][side] = end
            links[Int(end)][(side + 2) % 4] = start
            edges += 1
        }
    }

    let positions: [SIMD3<Float>]
    let connections: Connections
    private let offsets: [SIMD3<Float>]
    private let up: SIMD3<Float>

    init(positions: [SIMD3<Float>], connections: Connections, east: SIMD2<Double>, south: SIMD2<Double>, widthCentimeters: Int)
    {
        self.positions = positions
        self.connections = connections
        let half = Float(widthCentimeters) / 200
        let x = SIMD3(Float(east.x), 0, Float(east.y)) * half
        let z = SIMD3(Float(south.x), 0, Float(south.y)) * half
        offsets = [-x - z, x - z, x + z, z - x]
        up = SIMD3(0, half, 0)
    }

    func estimate() throws -> EarthCaptureGeometryEstimate
    {
        let faces = positions.count * 6 + connections.edges * 2
        return try EarthCaptureGeometryEstimate(vertices: faces * 4, indices: faces * 6, textureBytes: 0, textureDimension: 0)
    }

    static func name(layer: Int) -> String { "Heightfield Grid \(layer + 1)" }

    func mesh(layer: Int) throws -> EarthMesh
    {
        let start = layer * Self.batch
        let end = min(positions.count, start + Self.batch)
        var vertices = [EarthVertex](), indices = [UInt32]()
        vertices.reserveCapacity((end - start) * 40)
        indices.reserveCapacity((end - start) * 60)

        func face(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>, _ d: SIMD3<Float>) throws
        {
            let normal = simd_normalize(simd_cross(b - a, c - a))
            guard normal.x.isFinite, normal.y.isFinite, normal.z.isFinite else { throw EarthUSDZExportError.sourceChanged }
            let base = UInt32(vertices.count)
            for point in [a, b, c, d]
            {
                vertices.append(EarthVertex(position: point, normal: normal, textureCoordinate: .zero, color: SIMD4(repeating: 1)))
            }
            indices.append(contentsOf: [base, base + 1, base + 2, base, base + 2, base + 3])
        }

        for i in start ..< end
        {
            if i.isMultiple(of: 512) { try Task.checkCancellation() }
            let center = positions[i]
            let a = center + offsets[0], b = center + offsets[1], c = center + offsets[2], d = center + offsets[3]
            try face(a + up, d + up, c + up, b + up)
            try face(a - up, b - up, c - up, d - up)
            for side in 0 ..< 4
            {
                let neighbor = connections.links[i][side]
                let p = center + offsets[side], q = center + offsets[(side + 1) % 4]
                if neighbor == .max
                {
                    try face(p + up, q + up, q - up, p - up)
                }
                else if side == 1 || side == 2
                {
                    // Own the east and south runs, even across a layer boundary.
                    // Match the neighbor's exact corners to avoid cracks on slopes.
                    let next = positions[Int(neighbor)]
                    let r = next + offsets[side - 1], s = next + offsets[(side + 2) % 4]
                    try face(p + up, q + up, s + up, r + up)
                    try face(p - up, r - up, s - up, q - up)
                    try face(p + up, r + up, r - up, p - up)
                    try face(s + up, q + up, q - up, s - up)
                }
            }
        }
        return EarthMesh(id: 0, name: Self.name(layer: layer), vertices: vertices, triangleIndices: indices, materialIndex: 0)
    }
}
