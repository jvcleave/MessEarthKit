import Foundation
import ImageIO
import MessEarthAssetKit
@testable import MessEarthKit
import Testing

/// Widen the authored four-meter block to meet its neighbor and raise the box
/// to eight meters. A coplanar center vertex gives the simplifier work it can
/// do without touching the four protected corners or changing the UV plane.
func adjacentBlocks(
    _ parent: URL,
    blended: Bool = false,
    count: Int = 2,
    largeTexture: Bool = false,
    texturePNG: Data? = nil
) async throws -> EarthPreparedCollection
{
    let resources = try precheckFixtureResources(flatNormals: false)
    let glb = try #require(resources["/v1/3dtiles/block.glb"])
    let length = Int(glb.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: 12, as: UInt32.self)) })
    var json = try #require(JSONSerialization.jsonObject(with: glb.subdata(in: 20 ..< 20 + length)) as? [String: Any])
    var nodes = try #require(json["nodes"] as? [[String: Any]])
    nodes[1]["scale"] = [2.5, 10, 1]
    json["nodes"] = nodes
    var materials = try #require(json["materials"] as? [[String: Any]])
    materials[0]["doubleSided"] = true
    if blended { materials[0]["alphaMode"] = "BLEND" }
    json["materials"] = materials
    var views = try #require(json["bufferViews"] as? [[String: Int]])
    var accessors = try #require(json["accessors"] as? [[String: Any]])
    var buffers = try #require(json["buffers"] as? [[String: Int]])
    let source = Data(glb.suffix(from: 28 + length))
    let originalEnd = try #require(views[1]["byteOffset"])
    let nextView = try #require(views[2]["byteOffset"])
    var binary = Data(source.prefix(originalEnd))
    for value: Float in [2, 0, -2, 0, 1, 0, 0.5, 0.5]
    { withUnsafeBytes(of: value.bitPattern.littleEndian) { binary.append(contentsOf: $0) } }
    views[0]["byteLength"] = binary.count
    views[1]["byteOffset"] = binary.count
    for index: UInt16 in [0, 1, 4, 1, 2, 4, 2, 3, 4, 3, 0, 4]
    { withUnsafeBytes(of: index.littleEndian) { binary.append(contentsOf: $0) } }
    views[1]["byteLength"] = 24
    let delta = binary.count - nextView
    binary.append(source.suffix(from: nextView))
    for i in 2 ..< views.count { views[i]["byteOffset", default: 0] += delta }
    for i in 0 ..< 3 { accessors[i]["count"] = 5 }
    accessors[3]["count"] = 12
    buffers[0]["byteLength", default: 0] += delta
    var replacement = texturePNG
    if largeTexture
    {
        // Exactly 8 MiB of native texels. Geometry pushes one indivisible
        // draw over the v3 page limit without triggering the index warning.
        let context = try #require(CGContext(
            data: nil,
            width: 2048,
            height: 1024,
            bitsPerComponent: 8,
            bytesPerRow: 8192,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        let png = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(png, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try #require(context.makeImage()), nil)
        try #require(CGImageDestinationFinalize(destination))
        replacement = png as Data
    }
    if let replacement
    {
        let offset = try #require(views[4]["byteOffset"])
        binary = Data(binary.prefix(offset))
        binary.append(replacement)
        views[4]["byteLength"] = replacement.count
        buffers[0]["byteLength"] = binary.count
        while !binary.count.isMultiple(of: 4) { binary.append(0) }
    }
    json["buffers"] = buffers
    json["bufferViews"] = views
    json["accessors"] = accessors
    var encoded = try JSONSerialization.data(withJSONObject: json, options: [.sortedKeys, .withoutEscapingSlashes])
    while !encoded.count.isMultiple(of: 4) { encoded.append(32) }
    var output = Data()
    for word: UInt32 in [0x46546C67, 2, UInt32(28 + encoded.count + binary.count), UInt32(encoded.count), 0x4E4F534A]
    { withUnsafeBytes(of: word.littleEndian) { output.append(contentsOf: $0) } }
    output.append(encoded)
    for word: UInt32 in [UInt32(binary.count), 0x004E4942]
    { withUnsafeBytes(of: word.littleEndian) { output.append(contentsOf: $0) } }
    output.append(binary)
    let archive = try preparationArchive(parent: parent, count: count, sourceOverride: output)
    return try await EarthModelPreparer().prepare(
        archive: archive,
        directoryURL: parent.appendingPathComponent("prepared"),
        profile: EarthPreparationProfile(maximumPlacementsPerModel: 1)
    )
}

private func checkPreview(_ url: URL, catalog: EarthAssetCatalog) throws
{
    let metadata = try Data(contentsOf: url.appendingPathComponent("metadata.json"))
    let png = try Data(contentsOf: url.appendingPathComponent("thumbnail.png"))
    let record = try EarthAssetPreview(metadata: metadata, thumbnail: png, catalog: catalog)
    #expect(record.name == url.deletingPathExtension().lastPathComponent)
    #expect(record.regionCount == catalog.manifest.regions.count)
    let source = try #require(CGImageSourceCreateWithData(png as CFData, nil))
    let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
    #expect(image.width == EarthAssetPreview.width && image.height == EarthAssetPreview.height)
    let pixels = try #require(image.dataProvider?.data) as Data
    #expect(pixels.contains { $0 != 0 })
    #expect(throws: EarthAssetError.integrityMismatch)
    { try EarthAssetPreview(metadata: metadata, thumbnail: Data(png.dropLast()), catalog: catalog) }
}

@Test func earthAssetRoundTripPreservesPreparedDetail() async throws
{
    let parent = try preparationParent()
    defer { try? FileManager.default.removeItem(at: parent) }
    let collection = try await adjacentBlocks(parent)
    let exporter = EarthAssetExporter()
    let plan = try await exporter.preflight(collection: collection, overview: EarthMeshOptimizationProfile(), overviewTextureDimension: 1)
    let result = try await exporter.export(plan: plan, directoryURL: parent.appendingPathComponent("Adjacent.messearth"))
    let manifest = try Data(contentsOf: result.appendingPathComponent(EarthAssetCatalog.manifestName))
    let catalog = try EarthAssetCatalog(manifestData: manifest, expectedSHA256: plan.manifestSHA256)
    try checkPreview(result, catalog: catalog)
    #expect(plan.coversEntireSource && plan.regionCount == 2)
    #expect(catalog.manifest.sourceSHA256 == collection.sourceIdentifier)
    #expect(catalog.manifest.attributions == ["MessEarthKit reference fixture"])
    #expect(catalog.manifest.origin == .zero)
    var bytes = manifest.count
    for region in catalog.manifest.regions
    {
        let capture = try await collection.importModel(id: region.id)
        #expect(region.sourceSHA256 == EarthGLBExporter.fingerprint(capture))
        let detail = try Data(contentsOf: result.appendingPathComponent(region.detail.name))
        let overview = try Data(contentsOf: result.appendingPathComponent(region.overview.name))
        bytes += detail.count + overview.count
        let page = try catalog.decode(detail, regionID: region.id, level: .detail)
        let coarse = try catalog.decode(overview, regionID: region.id, level: .overview)
        #expect(coarse.draws.count == capture.meshes.count)
        #expect(coarse.draws[0].triangleCount < page.draws[0].triangleCount)
        #expect(page.draws.count == capture.meshes.count)
        for (draw, mesh) in zip(page.draws, capture.meshes)
        {
            let material = capture.materials[mesh.materialIndex]
            #expect(draw.meshID == mesh.id)
            #expect(draw.isDoubleSided == material.isDoubleSided)
            #expect(draw.baseColor == material.baseColor)
            #expect(draw.vertexCount == mesh.vertices.count)
            let pixels = try material.baseColorTexture?.decodedRGBA8() ?? Data()
            #expect(detail.subdata(in: draw.pixels) == pixels)
            let topology = detail.subdata(in: draw.indices).withUnsafeBytes { Array($0.bindMemory(to: UInt32.self)) }
            #expect(topology == mesh.triangleIndices)
            let scalars = detail.subdata(in: draw.vertices).withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
            var expected: [Float] = []
            for vertex in mesh.vertices
            {
                let p = vertex.position, uv = vertex.textureCoordinate, c = vertex.color
                expected.append(contentsOf: [p.x, p.y, p.z, uv.x, uv.y, c.x, c.y, c.z, c.w])
            }
            #expect(scalars == expected)
        }
    }
    #expect(bytes == plan.outputByteCount)
    if let path = ProcessInfo.processInfo.environment["MESS_EARTH_FIXTURE_DESTINATION"]
    { try FileManager.default.copyItem(at: result, to: URL(fileURLWithPath: path)) }
}

@Test func earthAssetCityPacksAllLevelsAndPreservesNativeGeometry() async throws
{
    let parent = try preparationParent()
    defer { try? FileManager.default.removeItem(at: parent) }
    let collection = try await adjacentBlocks(parent)
    let destination = parent.appendingPathComponent("Blocks.messearth")
    let exporter = EarthAssetExporter()
    let root = try await exporter.exportCity(collection: collection, directoryURL: destination)
    let manifest = try Data(contentsOf: root.appendingPathComponent(EarthAssetCatalog.manifestName))
    let catalog = try EarthAssetCatalog(manifestData: manifest)
    try checkPreview(root, catalog: catalog)
    #expect(catalog.manifest.version == 3)
    #expect(catalog.manifest.regions.count == 2)
    for (index, region) in catalog.manifest.regions.enumerated()
    {
        let capture = try await collection.importModel(id: index + 1)
        let overview = try Data(contentsOf: root.appendingPathComponent(region.overview.name))
        let base = try catalog.decode(overview, regionID: region.id, level: .overview)
        #expect(base.draws.map(\.meshID) == capture.meshes.map(\.id))
        for level in EarthAssetCatalog.Refinement.allCases
        {
            let slice = try catalog.slice(region.id, level: level)
            let pack = try Data(contentsOf: root.appendingPathComponent(catalog.packs[slice.pack].name))
            let page = try catalog.decode(pack.subdata(in: slice.range), regionID: region.id, refinement: level)
            #expect(page.draws.map(\.meshID) == base.draws.map(\.meshID))
            if level == .native
            {
                for (draw, mesh) in zip(page.draws, capture.meshes)
                {
                    let indices = page.bytes.subdata(in: draw.indices).withUnsafeBytes { Array($0.bindMemory(to: UInt32.self)) }
                    #expect(indices == (try EarthAssetPartition.compact(mesh)).triangleIndices)
                }
            }
        }
    }
    await #expect(throws: EarthPreparationError.invalidDestination)
    { try await exporter.exportCity(collection: collection, directoryURL: destination) }
}

@Test func earthAssetCancellationSourceChangeAndDestinationSafety() async throws
{
    let parent = try preparationParent()
    defer { try? FileManager.default.removeItem(at: parent) }
    let collection = try await adjacentBlocks(parent)
    let exporter = EarthAssetExporter()
    let plan = try await exporter.preflight(collection: collection, selection: .only([2]), overview: EarthMeshOptimizationProfile(), overviewTextureDimension: 1)
    #expect(plan.regionCount == 1 && !plan.coversEntireSource)
    let destination = parent.appendingPathComponent("Subset.messearth")
    let manager = FileManager.default
    let job = Task
    {
        try await exporter.export(plan: plan, directoryURL: destination)
        { _ in withUnsafeCurrentTask { $0?.cancel() } }
    }
    await #expect(throws: CancellationError.self) { try await job.value }
    #expect(!manager.fileExists(atPath: destination.path))
    let subset = try await exporter.export(plan: plan, directoryURL: destination)
    let data = try Data(contentsOf: subset.appendingPathComponent(EarthAssetCatalog.manifestName))
    let catalog = try EarthAssetCatalog(manifestData: data)
    #expect(catalog.manifest.regions.map(\.id) == [2])
    await #expect(throws: EarthPreparationError.invalidDestination)
    { try await exporter.export(plan: plan, directoryURL: destination) }
    let model = try #require(try await collection.models().first { $0.id == 2 })
    var changed = try Data(contentsOf: model.rootSourceURL)
    changed.append(32)
    try changed.write(to: model.rootSourceURL)
    let other = parent.appendingPathComponent("Changed.messearth")
    await #expect(throws: EarthPreparationError.sourceChanged)
    { try await exporter.export(plan: plan, directoryURL: other) }
    #expect(!manager.fileExists(atPath: other.path))
    #expect(try manager.contentsOfDirectory(atPath: parent.path).allSatisfy { !$0.hasSuffix(".partial") })
    #expect(try Data(contentsOf: subset.appendingPathComponent(EarthAssetCatalog.manifestName)) == data)
}

@Test func earthAssetSpatialAreasPreserveCoverageAndSeams() async throws
{
    let parent = try preparationParent()
    defer { try? FileManager.default.removeItem(at: parent) }
    let collection = try await adjacentBlocks(parent)
    let exporter = EarthAssetExporter()
    let profile = try EarthAssetSpatialProfile(maximumPageBytes: 1200, maximumAreaPayloadBytes: 3100, targetSpanMeters: 6)
    let plan = try await exporter.preflight(
        collection: collection,
        overview: EarthMeshOptimizationProfile(),
        overviewTextureDimension: 1,
        spatial: profile
    )
    #expect(plan.coversEntireSource && plan.packageCount == 2 && plan.regionCount == 4)
    let destination = parent.appendingPathComponent("Areas")
    let job = Task
    {
        try await exporter.export(plan: plan, directoryURL: destination)
        { progress in if progress.completedModels == 1 { withUnsafeCurrentTask { $0?.cancel() } } }
    }
    await #expect(throws: CancellationError.self) { try await job.value }
    #expect(!FileManager.default.fileExists(atPath: destination.path))
    let root = try await exporter.export(plan: plan, directoryURL: destination)
    let index = try Data(contentsOf: root.appendingPathComponent("areas.json"))
    #expect(EarthSourceAccess.digest(index) == plan.manifestSHA256)
    let json = try #require(JSONSerialization.jsonObject(with: index) as? [String: Any])
    let areas = try #require(json["areas"] as? [[String: Any]])
    var total = index.count
    var seen: Set<Int> = []
    var inputVertices = 0
    var outputVertices = 0
    for area in areas
    {
        let folder = root.appendingPathComponent(try #require(area["folder"] as? String))
        let manifest = try Data(contentsOf: folder.appendingPathComponent("manifest.json"))
        let catalog = try EarthAssetCatalog(manifestData: manifest, expectedSHA256: #require(area["manifestSHA256"] as? String))
        #expect(!catalog.manifest.coversEntireSource)
        let id = catalog.bounds.minimum.x == -4 ? 1 : 2
        let capture = try await collection.importModel(id: id)
        #expect(catalog.manifest.origin == .zero)
        #expect(catalog.bounds.minimum == capture.bounds.minimum && catalog.bounds.maximum == capture.bounds.maximum)
        var payloadBytes = 0
        var meshIDs: Set<Int> = []
        for region in catalog.manifest.regions
        {
            #expect(seen.insert(region.id).inserted)
            #expect(region.sourceSHA256 == EarthGLBExporter.fingerprint(capture))
            for level in [EarthAssetCatalog.Level.overview, .detail]
            {
                let file = region.file(level)
                let data = try Data(contentsOf: folder.appendingPathComponent(file.name))
                payloadBytes += data.count
                #expect(data.count <= profile.maximumPageBytes)
                let decoded = try catalog.decode(data, regionID: region.id, level: level)
                if level == .overview { continue }
                for draw in decoded.draws
                {
                    #expect(meshIDs.insert(draw.meshID).inserted)
                    let mesh = capture.meshes[draw.meshID]
                    inputVertices += mesh.vertices.count
                    outputVertices += draw.vertexCount
                    let material = capture.materials[mesh.materialIndex]
                    let pixels = try material.baseColorTexture?.decodedRGBA8() ?? Data()
                    #expect(data.subdata(in: draw.pixels) == pixels)
                    // Expand delivered indices, then compare every source corner in order.
                    let indices = data.subdata(in: draw.indices).withUnsafeBytes { Array($0.bindMemory(to: UInt32.self)) }
                    #expect(indices.count == mesh.triangleIndices.count)
                    let scalars = data.subdata(in: draw.vertices).withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
                    for (delivered, original) in zip(indices, mesh.triangleIndices)
                    {
                        let offset = Int(delivered) * 9
                        let v = mesh.vertices[Int(original)]
                        let p = v.position, uv = v.textureCoordinate, c = v.color
                        let expected = [p.x, p.y, p.z, uv.x, uv.y, c.x, c.y, c.z, c.w]
                        #expect(scalars[offset ..< offset + 9].map(\.bitPattern) == expected.map(\.bitPattern))
                    }
                }
            }
        }
        #expect(meshIDs == Set(capture.meshes.map(\.id)))
        #expect(payloadBytes <= profile.maximumAreaPayloadBytes)
        total += manifest.count + payloadBytes
    }
    #expect(outputVertices < inputVertices && seen.count == 4)
    #expect(total == plan.outputByteCount)
    let subset = try await exporter.preflight(
        collection: collection,
        selection: .only([2]),
        overview: EarthMeshOptimizationProfile(),
        overviewTextureDimension: 1,
        spatial: profile
    )
    #expect(!subset.coversEntireSource)
    #expect(Set(subset.packages[0].catalog.manifest.regions.map(\.id)).isSubset(of: seen))
    await #expect(throws: EarthAssetExportError.capacityExceeded)
    {
        try await exporter.preflight(
            collection: collection,
            overview: EarthMeshOptimizationProfile(),
            overviewTextureDimension: 1,
            spatial: EarthAssetSpatialProfile(maximumPageBytes: 250)
        )
    }
}

@Test func earthAssetOptimizedOverviewRetainsTheWholeFootprintAndEnforcesBudgets() async throws
{
    let parent = try preparationParent()
    defer { try? FileManager.default.removeItem(at: parent) }
    let collection = try await adjacentBlocks(parent)
    let exporter = EarthAssetExporter()
    let geometry = try EarthMeshOptimizationProfile(triangleFraction: 0.25, maximumErrorMeters: 4)
    let profile = try EarthAssetOverviewProfile(geometry: geometry, detailTextureDimension: 2, overviewTextureDimension: 1)
    let plan = try await exporter.preflightOverview(collection: collection, profile: profile)
    #expect(plan.coversEntireSource && plan.packageCount == 1 && plan.regionCount == 2)
    let root = try await exporter.export(plan: plan, directoryURL: parent.appendingPathComponent("Overview.messearth"))
    let bytes = try Data(contentsOf: root.appendingPathComponent("manifest.json"))
    let catalog = try EarthAssetCatalog(manifestData: bytes, expectedSHA256: plan.manifestSHA256)
    #expect(catalog.manifest.optimizedOverview?.sourceTriangleCount == 32)
    #expect(catalog.manifest.sourceSHA256 == collection.sourceIdentifier)
    #expect(catalog.bounds.minimum.x == -4 && catalog.bounds.maximum.x == 16)
    #expect(catalog.bounds.maximum.y - catalog.bounds.minimum.y == 8)
    var count = bytes.count
    var triangles = 0
    for region in catalog.manifest.regions
    {
        var geometryBytes: [Data] = []
        for level in [EarthAssetCatalog.Level.overview, .detail]
        {
            let file = region.file(level)
            let data = try Data(contentsOf: root.appendingPathComponent(file.name))
            count += data.count
            let page = try catalog.decode(data, regionID: region.id, level: level)
            let surface = try #require(page.draws.first)
            #expect(surface.width == (level == .overview ? 1 : 2))
            geometryBytes.append(data.subdata(in: surface.vertices.lowerBound ..< surface.indices.upperBound))
            if level == .detail { triangles += page.draws.reduce(0) { $0 + $1.triangleCount } }
        }
        #expect(geometryBytes[0] == geometryBytes[1])
    }
    #expect(count == plan.outputByteCount && triangles == plan.detailTriangleCount && triangles <= 32)
    for limited in try [
        EarthAssetOverviewProfile(geometry: geometry, maximumTriangles: triangles - 1),
        EarthAssetOverviewProfile(geometry: geometry, detailTextureDimension: 2, overviewTextureDimension: 1, maximumBytes: count - 1),
        EarthAssetOverviewProfile(geometry: geometry, maximumRegions: 1),
    ]
    {
        await #expect(throws: EarthAssetExportError.capacityExceeded)
        {
            try await exporter.preflightOverview(collection: collection, profile: limited)
        }
    }
}

@Test func earthAssetSkirtOnlyClosesOpenOutwardEdges() throws
{
    let skirt = EarthAssetSkirt(center: .zero, half: [10, 10], depth: 2)
    func vertex(_ x: Float, _ z: Float, _ v: Float) -> EarthVertex
    {
        EarthVertex(position: [x, 5, z], normal: [0, 1, 0], textureCoordinate: [0.5, v], color: SIMD4(repeating: 1))
    }
    let vertices = [vertex(10, 1, 0), vertex(10, -1, 1), vertex(0, 0, 0)]
    let original = EarthMesh(id: 0, name: "Rim", vertices: vertices, triangleIndices: [0, 1, 2], materialIndex: 0)
    let closed = try skirt.closeBoundary(original)
    #expect(closed.vertices.count == 5)
    #expect(closed.triangleIndices.count == 9)
    #expect(closed.vertices[3].position == SIMD3<Float>(10, 3, 1))
    #expect(closed.vertices[3].textureCoordinate == vertices[0].textureCoordinate)
    let split = EarthMesh(
        id: 0,
        name: "Split",
        vertices: vertices + [vertex(10, -1, 0), vertex(10, 1, 1), vertex(11, 0, 0)],
        triangleIndices: [0, 1, 2, 3, 4, 5],
        materialIndex: 0
    )
    let unchanged = try skirt.closeBoundary(split)
    #expect(unchanged.triangleIndices == split.triangleIndices)
    #expect(unchanged.vertices.count == split.vertices.count)
}

@Test func earthAssetOverviewRetainsAReferencedRoofTip() throws
{
    // A small closed cap can vanish if its neighbors collapse around a locked tip.
    let points: [SIMD3<Float>] = [
        [-8, 0, -8], [8, 0, -8], [8, 0, 8], [-8, 0, 8], [0, 0, 0],
        [0, 2, 0], [0.1, 2, 0], [0, 2, 0.1], [0, 12, 0],
    ]
    let vertices = points.map { EarthVertex(position: $0, normal: [0, 1, 0], textureCoordinate: .zero, color: SIMD4(repeating: 1)) }
    let mesh = EarthMesh(
        id: 0,
        name: "Roof",
        vertices: vertices,
        triangleIndices: [0, 4, 1, 1, 4, 2, 2, 4, 3, 3, 4, 0, 5, 6, 7, 5, 8, 6, 6, 8, 7, 7, 8, 5],
        materialIndex: 0
    )
    let material = EarthMaterial(
        name: "Surface",
        baseColor: SIMD4(repeating: 1),
        baseColorTexture: nil,
        metallic: 0,
        roughness: 1,
        isUnlit: true,
        isDoubleSided: false,
        alphaMode: .opaque,
        alphaCutoff: 0.5
    )
    let result = try EarthMeshOptimization.optimize(
        mesh,
        material: material,
        options: EarthExportOptions(includeNormals: false),
        profile: EarthMeshOptimizationProfile(triangleFraction: 0.25, maximumErrorMeters: 4),
        overviewCopy: true
    )
    #expect(result.mesh.triangleIndices.contains { result.mesh.vertices[Int($0)].position == points[8] })
}

@Test func earthAssetRejectsBlendedMaterialDuringPreflight() async throws
{
    let parent = try preparationParent()
    defer { try? FileManager.default.removeItem(at: parent) }
    let collection = try await adjacentBlocks(parent, blended: true)
    let capture = try await collection.importModel(id: 1)
    let ground = try #require(capture.meshes.first)
    await #expect(throws: EarthAssetExportError.unsupportedMaterial(modelID: 1, meshID: ground.id))
    { try await EarthAssetExporter().preflight(collection: collection, overview: EarthMeshOptimizationProfile(), overviewTextureDimension: 1) }
}

@Test func earthAssetExpandedAndSplitCitiesHaveIdenticalCoverage() async throws
{
    let parent = try preparationParent()
    defer { try? FileManager.default.removeItem(at: parent) }
    let collection = try await adjacentBlocks(parent)
    let exporter = EarthAssetExporter()
    let estimate = try await exporter.assessCity(collection: collection)
    #expect(estimate.isEstimate && estimate.limit == nil)
    let destination = parent.appendingPathComponent("Expanded.messearth")
    let root = try await exporter.exportCity(collection: collection, directoryURL: destination, delivery: .unrestricted, maximumJobs: 2)
    let full = try EarthAssetCatalog(manifestData: Data(contentsOf: root.appendingPathComponent("manifest.json")))
    #expect(full.manifest.version == 4 && full.manifest.coversEntireSource)
    try checkPreview(root, catalog: full)
    let url = parent.appendingPathComponent("Split 41.88 -87.63.messearth")
    let folder = try await exporter.exportCity(collection: collection, directoryURL: url, delivery: .multiplePackages, maximumJobs: 4)
    #expect(folder.lastPathComponent == "Split 41.88 -87.63 Parts")
    let inventory = try Data(contentsOf: folder.appendingPathComponent("collection.json"))
    let json = try #require(JSONSerialization.jsonObject(with: inventory) as? [String: Any])
    let parts = try #require(json["parts"] as? [[String: Any]])
    #expect(parts.count == 2)
    var seen = Set<Int>()
    for part in parts
    {
        let area = folder.appendingPathComponent(try #require(part["folder"] as? String))
        let bytes = try Data(contentsOf: area.appendingPathComponent("manifest.json"))
        let catalog = try EarthAssetCatalog(manifestData: bytes, expectedSHA256: #require(part["manifestSHA256"] as? String))
        try checkPreview(area, catalog: catalog)
        #expect(catalog.manifest.version == 4 && !catalog.manifest.coversEntireSource)
        #expect(catalog.manifest.sourceSHA256 == full.manifest.sourceSHA256)
        #expect(catalog.manifest.origin == full.manifest.origin)
        #expect(catalog.manifest.attributions == full.manifest.attributions)
        for region in catalog.manifest.regions
        {
            #expect(seen.insert(region.id).inserted)
            #expect(try full.region(region.id).overview.sha256 == region.overview.sha256)
            for level in EarthAssetCatalog.Refinement.allCases
            {
                let slice = try catalog.slice(region.id, level: level)
                let pack = try Data(contentsOf: area.appendingPathComponent(catalog.packs[slice.pack].name))
                _ = try catalog.decode(pack[slice.range], regionID: region.id, refinement: level)
                #expect(try full.slice(region.id, level: level).file.sha256 == slice.file.sha256)
            }
        }
    }
    #expect(seen == Set(full.manifest.regions.map(\.id)))
    await #expect(throws: EarthPreparationError.invalidDestination)
    { try await exporter.exportCity(collection: collection, directoryURL: url, delivery: .multiplePackages, maximumJobs: 4) }
}

@Test func earthAssetLargeCityCanCancelBeforeOpeningGeometry() async throws
{
    let parent = try preparationParent()
    defer { try? FileManager.default.removeItem(at: parent) }
    let index = try EarthPreparationIndex(
        directoryURL: parent.appendingPathComponent("prepared"),
        profile: EarthPreparationProfile(),
        origin: EarthGeographicOrigin(latitude: 0, longitude: 0),
        sourceIdentifier: String(repeating: "a", count: 64)
    )
    // An index and empty roots suffice. Attempting to decode even one model
    // before asking for the choice would throw an import error here.
    for id in 1 ... 32
    {
        try EarthPreparedCollectionFiles.createModel(id: id, files: index.files)
        try index.files.write(Data(), to: "models/model-\(id)/tileset.json")
        try index.commitModel(
            id: id,
            tileCount: 64,
            estimate: EarthCaptureGeometryEstimate(vertices: 900000, indices: 900000, textureBytes: 33554432, textureDimension: 512),
            bytes: 1000000,
            assets: []
        )
    }
    try index.files.write(Data(), to: "tileset.json")
    try index.finish(.ready)
    let collection = try index.snapshot()
    let destination = parent.appendingPathComponent("Large.messearth")
    let exporter = EarthAssetExporter()
    await #expect(throws: CancellationError.self)
    {
        try await exporter.exportCity(collection: collection, directoryURL: destination, maximumJobs: 4, chooseLargeCity: { assessment in
            #expect(assessment.isEstimate && assessment.limit == .overview)
            #expect(assessment.overviewBytes > EarthCityAssessment.overviewLimit)
            #expect(assessment.tileCount == 2048)
            #expect(try FileManager.default.contentsOfDirectory(atPath: parent.path) == ["prepared"])
            throw CancellationError()
        })
    }
    #expect(try FileManager.default.contentsOfDirectory(atPath: parent.path) == ["prepared"])
}
