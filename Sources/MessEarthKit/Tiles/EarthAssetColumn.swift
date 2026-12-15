import Foundation
import simd

/// Resolve native tile footprints before looking at partitioned mesh bounds.
/// A tower may occupy multiple stacked tiles and multiple prepared models.
struct EarthAssetColumn
{
    struct Selection
    {
        let rootHash: String
        let tiles: [Int]
    }

    struct Footprint
    {
        let center: SIMD2<Double>
        let half: SIMD2<Double>

        init(tile: EarthTileset.Tile, transform: simd_double4x4) throws
        {
            guard tile.children?.isEmpty != false, tile.contents == nil, tile.content?.uri.hasSuffix(".glb") == true,
                  tile.implicitTiling == nil, try tile.localTransform() == matrix_identity_double4x4,
                  let box = tile.boundingVolume.box, box.count == 12, box.allSatisfy(\.isFinite)
            else { throw EarthAssetExportError.invalidSpatialProfile }
            let position = transform * SIMD4(box[0], box[1], box[2], 1)
            let up = transform * SIMD4(box[3], box[4], box[5], 0)
            let east = transform * SIMD4(box[6], box[7], box[8], 0)
            let north = transform * SIMD4(box[9], box[10], box[11], 0)
            center = SIMD2(position.x, position.z)
            half = SIMD2(abs(east.x), abs(north.z))
            // The local tangent plane can differ slightly across a capture.
            // Reject arbitrary box rotations and other axis orders.
            guard center.x.isFinite, center.y.isFinite, half.x.isFinite, half.y.isFinite,
                  half.x > 0, half.y > 0,
                  max(abs(up.x), abs(up.z)) <= abs(up.y) * 0.01,
                  max(abs(east.y), abs(east.z)) <= half.x * 0.01,
                  max(abs(north.x), abs(north.y)) <= half.y * 0.01
            else { throw EarthAssetExportError.invalidSpatialProfile }
        }

        func contains(_ point: SIMD2<Double>) -> Bool
        {
            let offset = abs(point - center)
            return offset.x < half.x && offset.y < half.y
        }

        func cell(_ tile: Footprint, subdivisions: Int) throws -> Int
        {
            let size = half / Double(subdivisions)
            let offset = (tile.center - center) / size
            var result = 0
            for axis in 0 ..< 2
            {
                let coordinate = (offset[axis] + Double(subdivisions - 1)) / 2
                guard let index = Int(exactly: coordinate.rounded()), (0 ..< subdivisions).contains(index),
                      abs(coordinate - Double(index)) < 0.02,
                      abs(tile.half[axis] / size[axis] - 1) < 0.02
                else { throw EarthAssetExportError.invalidSpatialProfile }
                result = result * subdivisions + index
            }
            return result
        }
    }

    let footprint: Footprint
    let models: [Int: Selection]
    let request: EarthDownloadRequest

    init(collection: EarthPreparedCollection, point: SIMD2<Double>, parent: Footprint? = nil) throws
    {
        let index = try EarthAssetExporter.checkedIndex(collection)
        guard collection.coversEntireSource, let identity = try EarthPreparedCaptureInfo.read(files: index.files)?.info.identity,
              identity.request.center == collection.geographicOrigin,
              abs(point.x) <= identity.request.widthMeters / 2, abs(point.y) <= identity.request.depthMeters / 2
        else { throw EarthAssetExportError.invalidSpatialProfile }
        request = identity.request
        let transform = collection.geographicOrigin.earthCenteredToLocal
        let subdivisions = parent == nil ? 1 : 4
        var reference = parent
        var selections: [Int: Selection] = [:]
        var occupied: Set<Int> = []
        var count = 0
        try index.forEachModel
        { model in
            try Task.checkCancellation()
            let file = try FileHandle(forReadingFrom: model.rootSourceURL)
            defer { try? file.close() }
            let limit = 4 * 1024 * 1024
            guard let data = try file.read(upToCount: limit + 1), data.count <= limit else { throw EarthAssetExportError.capacityExceeded }
            let graph = try JSONDecoder().decode(EarthTileset.self, from: data)
            try graph.validateSupportedContent()
            let root = graph.root
            guard try root.localTransform() == matrix_identity_double4x4, root.content == nil, root.contents == nil,
                  let tiles = root.children, tiles.count == model.tileCount else { throw EarthPreparationError.invalidCollection }
            var selected: [Int] = []
            for (ordinal, tile) in tiles.enumerated()
            {
                let candidate = try Footprint(tile: tile, transform: transform)
                if let parent
                {
                    if !parent.contains(candidate.center) { continue }
                }
                else
                {
                    if !candidate.contains(point) { continue }
                    // Stacked boxes drift slightly on the tangent plane. A
                    // point too near the edge could select only part of a stack.
                    let ratio = abs(point - candidate.center) / candidate.half
                    guard max(ratio.x, ratio.y) < 0.98 else { throw EarthAssetExportError.invalidSpatialProfile }
                }
                let column = reference ?? candidate
                reference = column
                occupied.insert(try column.cell(candidate, subdivisions: subdivisions))
                count += 1
                guard count <= 4096 else { throw EarthAssetExportError.capacityExceeded }
                selected.append(ordinal)
            }
            if !selected.isEmpty { selections[model.id] = Selection(rootHash: EarthSourceAccess.digest(data), tiles: selected) }
        }
        guard let reference, occupied.count == subdivisions * subdivisions else { throw EarthAssetExportError.invalidSpatialProfile }
        footprint = reference
        models = selections
    }
}
