internal import MessEarthAssetKit
import Foundation
import simd

/// A whole mesh is the smallest assignable unit. The bounds contain every
/// vertex even when the surface crosses a cut between neighboring regions.
struct EarthAssetPartition
{
    struct Item
    {
        let index: Int
        let bounds: EarthAssetBounds
        let bytes: Int
        let overviewBytes: Int
        let draws: Int
    }

    let indices: [Int]
    let bounds: EarthAssetBounds

    static func regions(
        meshes: [EarthMesh],
        materials: [EarthMaterial],
        profile: EarthAssetSpatialProfile,
        textureLimit: Int?
    ) throws -> [Self]
    {
        var items: [Item] = []
        for (index, mesh) in meshes.enumerated()
        {
            try Task.checkCancellation()
            guard mesh.id == index, materials.indices.contains(mesh.materialIndex),
                  let first = mesh.vertices.first else { throw EarthPreparationError.invalidCollection }
            var low = first.position
            var high = first.position
            for vertex in mesh.vertices
            {
                low = simd_min(low, vertex.position)
                high = simd_max(high, vertex.position)
            }
            let texture = materials[mesh.materialIndex].baseColorTexture
            let (width, height) = EarthAssetRegion.imageSize(
                width: texture?.width ?? 0,
                height: texture?.height ?? 0,
                limit: textureLimit ?? Int.max
            )
            let imageBytes = width * height * 4
            let geometryBytes = mesh.vertices.count * EarthAssetPage.vertexStride + mesh.triangleIndices.count * 4
            items.append(Item(
                index: index,
                bounds: EarthAssetBounds(minimum: low, maximum: high),
                bytes: 40 + geometryBytes + imageBytes,
                overviewBytes: 0,
                draws: 1
            ))
        }
        return try split(items, payloadLimit: profile.maximumPageBytes - 16, span: profile.targetSpanMeters)
    }

    /// Median cuts keep recursion bounded. Split in the horizontal plane,
    /// using the stable input ordinal for equal centers and vertical stacks.
    static func split(_ items: [Item], payloadLimit: Int, span: Float? = nil) throws -> [Self]
    {
        var result: [Self] = []
        func visit(_ members: [Item]) throws
        {
            try Task.checkCancellation()
            guard let first = members.first else { throw EarthPreparationError.invalidCollection }
            var low = first.bounds.minimum
            var high = first.bounds.maximum
            var bytes = 0
            var overview = 0
            var draws = 0
            var centersLow = SIMD3<Float>(repeating: .infinity)
            var centersHigh = SIMD3<Float>(repeating: -.infinity)
            for item in members
            {
                low = simd_min(low, item.bounds.minimum)
                high = simd_max(high, item.bounds.maximum)
                let center = item.bounds.minimum * 0.5 + item.bounds.maximum * 0.5
                centersLow = simd_min(centersLow, center)
                centersHigh = simd_max(centersHigh, center)
                bytes += item.bytes
                overview += item.overviewBytes
                draws += item.draws
            }
            let extent = high - low
            let fits = bytes <= payloadLimit && overview <= EarthAssetCatalog.maximumOverviewBytes && draws <= 8192
            if fits, members.count == 1 || max(extent.x, extent.z) <= (span ?? .infinity)
            {
                guard result.count < EarthAssetCatalog.maximumRegions else { throw EarthAssetExportError.capacityExceeded }
                result.append(Self(indices: members.map(\.index).sorted(), bounds: EarthAssetBounds(minimum: low, maximum: high)))
                return
            }
            guard members.count > 1 else { throw EarthAssetExportError.capacityExceeded }
            let spread = centersHigh - centersLow
            let axis = spread.x >= spread.z ? 0 : 2
            let ordered = members.sorted
            { a, b in
                let x = a.bounds.minimum[axis] * 0.5 + a.bounds.maximum[axis] * 0.5
                let y = b.bounds.minimum[axis] * 0.5 + b.bounds.maximum[axis] * 0.5
                return x == y ? a.index < b.index : x < y
            }
            let middle = ordered.count / 2
            try visit(Array(ordered[..<middle]))
            try visit(Array(ordered[middle...]))
        }
        try visit(items)
        return result
    }

    private struct UnlitVertex: Hashable
    {
        let position: SIMD3<UInt32>
        let uv: SIMD2<UInt32>
        let color: SIMD4<UInt32>

        init(_ vertex: EarthVertex)
        {
            let p = vertex.position
            let t = vertex.textureCoordinate
            let c = vertex.color
            position = SIMD3(p.x.bitPattern, p.y.bitPattern, p.z.bitPattern)
            uv = SIMD2(t.x.bitPattern, t.y.bitPattern)
            color = SIMD4(c.x.bitPattern, c.y.bitPattern, c.z.bitPattern, c.w.bitPattern)
        }
    }

    /// Only normal differences may disappear. Keep input index order and
    /// exact IEEE bits for every attribute consumed by the unlit profile.
    static func compact(_ mesh: EarthMesh) throws -> EarthMesh
    {
        var lookup: [UnlitVertex: UInt32] = [:]
        var vertices: [EarthVertex] = []
        var remap: [UInt32] = []
        remap.reserveCapacity(mesh.vertices.count)
        for (ordinal, vertex) in mesh.vertices.enumerated()
        {
            if ordinal.isMultiple(of: 8192) { try Task.checkCancellation() }
            let key = UnlitVertex(vertex)
            if let shared = lookup[key] { remap.append(shared) }
            else
            {
                let next = UInt32(vertices.count)
                lookup[key] = next
                remap.append(next)
                vertices.append(vertex)
            }
        }
        guard vertices.count != mesh.vertices.count else { return mesh }
        var indices: [UInt32] = []
        indices.reserveCapacity(mesh.triangleIndices.count)
        for (ordinal, index) in mesh.triangleIndices.enumerated()
        {
            if ordinal.isMultiple(of: 16384) { try Task.checkCancellation() }
            guard index < remap.count else { throw EarthPreparationError.invalidCollection }
            indices.append(remap[Int(index)])
        }
        return EarthMesh(id: mesh.id, name: mesh.name, vertices: vertices, triangleIndices: indices, materialIndex: mesh.materialIndex)
    }
}
