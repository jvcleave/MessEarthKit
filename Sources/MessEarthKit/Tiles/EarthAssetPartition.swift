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
        textureLimit: Int?,
        city: Bool = false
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
        return try split(items, payloadLimit: profile.maximumPageBytes - 16, span: profile.targetSpanMeters, allowsLargeMesh: city)
    }

    static func split(
        _ items: [Item],
        payloadLimit: Int,
        span: Float? = nil,
        allowsLargeMesh: Bool = false
    ) throws -> [Self]
    {
        let pieces = try divide(items.map(\.bounds), span: span, maximumCount: allowsLargeMesh ? .max : EarthAssetCatalog.maximumRegions)
        { indices in
            if allowsLargeMesh, indices.count == 1, let only = indices.first
            { return items[only].bytes <= EarthAssetCatalog.maximumPackBytes - 16 }
            var bytes = 0
            var overview = 0
            var draws = 0
            for index in indices
            {
                bytes += items[index].bytes
                overview += items[index].overviewBytes
                draws += items[index].draws
            }
            return bytes <= payloadLimit && overview <= EarthAssetCatalog.maximumOverviewBytes && draws <= 8192
        }
        return pieces.map { piece in Self(indices: piece.indices.map { items[$0].index }.sorted(), bounds: piece.bounds) }
    }

    /// Split on the widest spread of centers. Preserve source order within
    /// each result so the fit check and the pack writer see identical inputs.
    static func divide(
        _ bounds: [EarthAssetBounds],
        span: Float? = nil,
        maximumCount: Int = .max,
        fits: ([Int]) throws -> Bool
    ) throws -> [Self]
    {
        var result: [Self] = []
        let centers = bounds.map { $0.minimum * 0.5 + $0.maximum * 0.5 }
        func visit(_ indices: [Int]) throws
        {
            try Task.checkCancellation()
            guard let first = indices.first else { throw EarthPreparationError.invalidCollection }
            var low = bounds[first].minimum
            var high = bounds[first].maximum
            var centersLow = centers[first]
            var centersHigh = centers[first]
            for index in indices
            {
                low = simd_min(low, bounds[index].minimum)
                high = simd_max(high, bounds[index].maximum)
                centersLow = simd_min(centersLow, centers[index])
                centersHigh = simd_max(centersHigh, centers[index])
            }
            let extent = high - low
            if indices.count == 1 || max(extent.x, extent.z) <= (span ?? .infinity), try fits(indices)
            {
                guard result.count < maximumCount else { throw EarthAssetExportError.capacityExceeded }
                result.append(Self(indices: indices, bounds: EarthAssetBounds(minimum: low, maximum: high)))
                return
            }
            guard indices.count > 1 else { throw EarthAssetExportError.capacityExceeded }
            let spread = centersHigh - centersLow
            let axis = spread.x >= spread.z ? 0 : 2
            let ordered = indices.sorted
            { a, b in
                let x = centers[a][axis]
                let y = centers[b][axis]
                return x == y ? a < b : x < y
            }
            let middle = ordered.count / 2
            try visit(ordered[..<middle].sorted())
            try visit(ordered[middle...].sorted())
        }
        try visit(Array(bounds.indices))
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
