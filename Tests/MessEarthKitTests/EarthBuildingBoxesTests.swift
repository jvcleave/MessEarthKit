import Foundation
import MessEarthAssetKit
@testable import MessEarthKit
import simd
import Testing

private func surface(_ x: ClosedRange<Float>, _ z: ClosedRange<Float>, height: Float, angle: Float = 0) -> EarthMesh
{
    let vertices = [x.lowerBound, x.upperBound].flatMap
    { u in
        [z.lowerBound, z.upperBound].map
        { v in
            let position = SIMD3(u * cos(angle) - v * sin(angle), height, v * cos(angle) + u * sin(angle))
            return EarthVertex(position: position, normal: SIMD3(0, 1, 0), textureCoordinate: .zero, color: SIMD4(repeating: 1))
        }
    }
    return EarthMesh(id: 0, name: "Test", vertices: vertices, triangleIndices: [0, 1, 2, 2, 1, 3], materialIndex: 0)
}

@Test func buildingBoxesJoinRotatedPartsAndIgnoreSpire() throws
{
    let request = try EarthDownloadRequest(center: .init(latitude: 0, longitude: 0), widthMeters: 70, depthMeters: 45, rotationDegrees: 17)
    let field = try EarthBuildingBoxes(request: request)
    try field.consume(surface(-60 ... 60, -60 ... 60, height: 150))
    #expect(throws: EarthUSDZExportError.self) { try field.fit() }
    let angle = Float.pi / 6
    for x: ClosedRange<Float> in [-14 ... 0, 0 ... 14]
    { try field.consume(surface(x, -6 ... 6, height: 210, angle: angle)) }
    try field.consume(surface(-1 ... 1, -1 ... 1, height: 270))
    let fit = try field.fit()
    #expect(fit.boxes.count == 1 && fit.incomplete == 0)
    let mesh = try #require(fit.boxes.first).mesh(id: 0)
    let axis = SIMD3(cos(angle), Float(0), sin(angle))
    let span = mesh.vertices.map { abs(simd_dot($0.position, axis)) }
    #expect(abs((span.max() ?? 0) - 14) < 0.6)
    #expect(mesh.vertices.map(\.position.y).max() == 210)
    for i in stride(from: 0, to: 36, by: 3)
    {
        let p = mesh.triangleIndices[i ... i + 2].map { mesh.vertices[Int($0)] }
        let normal = simd_cross(p[1].position - p[0].position, p[2].position - p[0].position)
        #expect(simd_dot(normal, p[0].normal) > 0)
    }
}

@Test func buildingBoxesSeparateTowersAndReportClippedRoofs() throws
{
    let request = try EarthDownloadRequest(center: .init(latitude: 0, longitude: 0), widthMeters: 60, depthMeters: 60)
    let field = try EarthBuildingBoxes(request: request)
    try field.consume(surface(-30 ... 30, -30 ... 30, height: 0))
    try field.consume(surface(-30 ... 22, -12 ... 12, height: 18))
    try field.consume(surface(-35 ... -15, -6 ... 6, height: 80))
    try field.consume(surface(5 ... 18, -6 ... 6, height: 65))
    let fit = try field.fit()
    #expect(fit.boxes.count == 2 && fit.incomplete == 1)
    #expect(fit.boxes.allSatisfy { $0.mesh(id: 0).vertices.map(\.position.y).min() == 0 })
}

@Test func buildingBoxesFitLargeAndLongSelectionsInMeters() throws
{
    // Both footprints previously downsampled to 1 m. Preserve half-meter offsets.
    for (width, depth) in [(4000.0, 3000.0), (16384.0, 80.0)]
    {
        let request = try EarthDownloadRequest(center: .init(latitude: 0, longitude: 0), widthMeters: width, depthMeters: depth, rotationDegrees: 30)
        let field = try EarthBuildingBoxes(request: request)
        let angle = Float.pi / 6
        try field.consume(surface(870 ... 950, -35 ... 35, height: 120, angle: angle))
        try field.consume(surface(890.5 ... 910.5, -5 ... 5, height: 155, angle: angle))
        try field.consume(surface(920 ... 930, -4 ... 4, height: 155, angle: angle))
        let fit = try field.fit()
        #expect(fit.boxes.count == 1 && fit.incomplete == 0)
        let mesh = try #require(fit.boxes.first).mesh(id: 0)
        let long = SIMD3(cos(angle), Float(0), sin(angle))
        let short = SIMD3(-sin(angle), Float(0), cos(angle))
        for vertex in mesh.vertices
        {
            #expect(abs(abs(simd_dot(vertex.position, long) - 900.5) - 10) < 0.01)
            #expect(abs(abs(simd_dot(vertex.position, short)) - 5) < 0.01)
            #expect(vertex.position.y == 120 || vertex.position.y == 155)
        }
    }
}

@Test func buildingBoxesUSDZReadsMergedLayers() async throws
{
    let parent = try preparationParent()
    defer { try? FileManager.default.removeItem(at: parent) }
    // Scale and center the authored orientation fixture. Two overlapping
    // placements in separate prepared parts should deliver a single 12 x 20 x 12 box.
    let transform = simd_double4x4(columns: (SIMD4(0, 6, 0, 0), SIMD4(0, 0, 6, 0), SIMD4(25, 0, 0, 0), SIMD4(6378124.5, -18, -18, 1)))
    let raw = try preparationArchive(parent: parent, count: 2, transformOverride: transform)
    let collection = try await EarthModelPreparer().prepare(archive: raw, directoryURL: parent.appendingPathComponent("prepared"), profile: EarthPreparationProfile(maximumPlacementsPerModel: 1))
    let identity = try EarthCaptureIdentity(locationName: "Tower", request: raw.request, detailName: "Standard")
    let exporter = EarthUSDZExporter()
    await #expect(throws: EarthUSDZExportError.self)
    {
        try await exporter.preflight(collection: collection, selection: .only([1]), destination: EarthPreparationProfile(), options: EarthBuildingBoxes.options, optimization: .buildingBoxes, identity: identity)
    }
    await #expect(throws: EarthUSDZExportError.invalidOptions)
    {
        try await exporter.preflight(collection: collection, destination: EarthPreparationProfile(), options: .full, optimization: .buildingBoxes, identity: identity)
    }
    let plan = try await exporter.preflight(collection: collection, destination: EarthPreparationProfile(), options: EarthBuildingBoxes.options, optimization: .buildingBoxes, identity: identity)
    #expect(plan.selectedModelCount == 2 && plan.buildingBoxCount == 1)
    let result = try await exporter.export(plan: plan, fileURL: parent.appendingPathComponent("tower.usdz"))
    let info = try #require(await exporter.metadata(fileURL: result.fileURL))
    #expect(info.selectedModels == [1, 2] && info.optimization == .buildingBoxes)
    #expect(info.buildingGroundMeters == 0 && info.incompleteBoxCount == 0)
    let restored = try await EarthUSDZExportReader().read(fileURL: result.fileURL)
    #expect(restored.identity == identity && restored.attributions == info.attributions)
    #expect(restored.triangleCount == 12 && restored.meshes.first?.name == "Building Box 1")
    #expect(restored.materials.first?.baseColorTexture == nil)
    #expect(simd_distance(restored.bounds.dimensions, SIMD3(12, 20, 12)) < 0.1)
}

@Test func buildingBoxesJoinEvictedTilesAcrossBothAxes() throws
{
    // The roof spans four tiles and two source meshes, with only two tiles
    // resident. The unobserved rest of this very large selection stays sparse.
    let request = try EarthDownloadRequest(center: .init(latitude: 0, longitude: 0), widthMeters: 65536, depthMeters: 65536)
    let field = try EarthBuildingBoxes(request: request, residentTiles: 2)
    try field.consume(surface(-30 ... 30, -30 ... 30, height: 10))
    for x: ClosedRange<Float> in [-7.5 ... 0, 0 ... 8.5]
    { try field.consume(surface(x, -5.5 ... 5.5, height: 70)) }
    let result = try field.fit()
    #expect(result.boxes.count == 1 && result.incomplete == 0)
    let box = try #require(result.boxes.first)
    #expect(simd_distance(box.center, SIMD3(0.5, 40, 0)) < 0.01)
    #expect(simd_distance(box.halfSize, SIMD3(8, 30, 5.5)) < 0.01)
}

/// Author a single untextured glTF primitive containing a street plane
/// and a grid of disjoint or adjoining flat roofs, using local Y-up coordinates.
private func roofGridGLB(count: Int, courtyard: Bool = false) throws -> Data
{
    var binary = Data()
    func plane(_ x: Float, _ z: Float, _ half: Float, _ y: Float)
    {
        for corner in [(-1, -1), (-1, 1), (1, 1), (-1, -1), (1, 1), (1, -1)]
        {
            for value: Float in [x + Float(corner.0) * half, y, z + Float(corner.1) * half, 0, 1, 0]
            { withUnsafeBytes(of: value.bitPattern.littleEndian) { binary.append(contentsOf: $0) } }
        }
    }
    plane(0, 0, 512, 0)
    if courtyard
    {
        for x in -1 ... 1
        {
            for z in -1 ... 1 where x != 0 || z != 0 { plane(Float(x) * 10, Float(z) * 10, 5, 25) }
        }
    }
    else { for i in 0 ..< count { plane(Float(i % 65 - 32) * 15, Float(i / 65 - 32) * 15, 5, 25) } }
    let vertices = binary.count / 24
    let json: [String: Any] = [
        "asset": ["version": "2.0"], "scene": 0, "scenes": [["nodes": [0]]], "nodes": [["mesh": 0]],
        "meshes": [["primitives": [["attributes": ["POSITION": 0, "NORMAL": 1]]]]],
        "buffers": [["byteLength": binary.count]],
        "bufferViews": [["buffer": 0, "byteStride": 24, "byteLength": binary.count]],
        "accessors": [
            ["bufferView": 0, "componentType": 5126, "count": vertices, "type": "VEC3", "min": [-512, 0, -512], "max": [512, 25, 512]],
            ["bufferView": 0, "byteOffset": 12, "componentType": 5126, "count": vertices, "type": "VEC3"],
        ],
    ]
    var encoded = try JSONSerialization.data(withJSONObject: json)
    while !encoded.count.isMultiple(of: 4) { encoded.append(32) }
    var output = Data()
    for word: UInt32 in [0x46546C67, 2, UInt32(28 + encoded.count + binary.count), UInt32(encoded.count), 0x4E4F534A]
    { withUnsafeBytes(of: word.littleEndian) { output.append(contentsOf: $0) } }
    output.append(encoded)
    for word: UInt32 in [UInt32(binary.count), 0x004E4942]
    { withUnsafeBytes(of: word.littleEndian) { output.append(contentsOf: $0) } }
    output.append(binary)
    return output
}

@Test func buildingBoxesRoundTripBeyondOneLayer() async throws
{
    let parent = try preparationParent()
    defer { try? FileManager.default.removeItem(at: parent) }
    let request = try EarthDownloadRequest(center: .init(latitude: 0, longitude: 0), widthMeters: 2048, depthMeters: 2048)
    let transform = simd_double4x4(columns: (SIMD4(0, 1, 0, 0), SIMD4(0, 0, 1, 0), SIMD4(1, 0, 0, 0), SIMD4(6378137, 0, 0, 1)))
    let raw = try preparationArchive(parent: parent, count: 1, sourceOverride: roofGridGLB(count: 4097), transformOverride: transform, requestOverride: request)
    let profile = try EarthPreparationProfile()
    let collection = try await EarthModelPreparer().prepare(archive: raw, directoryURL: parent.appendingPathComponent("prepared"), profile: profile)
    let identity = try EarthCaptureIdentity(locationName: "Grid", request: raw.request, detailName: "Standard")
    let exporter = EarthUSDZExporter()
    let plan = try await exporter.preflight(collection: collection, destination: profile, options: EarthBuildingBoxes.options, optimization: .buildingBoxes, identity: identity)
    try #require(plan.buildingBoxCount == 4097)
    let result = try await exporter.export(plan: plan, fileURL: parent.appendingPathComponent("grid.usdz"))
    let info = try #require(await exporter.metadata(fileURL: result.fileURL))
    #expect(info.selectedModels == [1] && info.layerIDs == [1, 2])
    #expect(info.triangleCount == 4097 * 12 && info.vertexCount == 4097 * 24)
    let reopened = try await EarthUSDZExportReader().read(fileURL: result.fileURL)
    #expect(reopened.meshes.count == 4097 && reopened.identity == identity)
    #expect(Set(reopened.meshes.map(\.name)) == Set((1 ... 4097).map { "Building Box \($0)" }))
}

// Reuse the authored orientation fixture's red/green/blue/yellow image and
// nearest sampler on the building faces as well as the ground.
private func texturedBlock() throws -> Data
{
    var glb = try #require(precheckFixtureResources(flatNormals: false)["/v1/3dtiles/block.glb"])
    let length = Int(glb.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: 12, as: UInt32.self)) })
    let range = 20 ..< 20 + length
    var json = try #require(JSONSerialization.jsonObject(with: glb.subdata(in: range)) as? [String: Any])
    var materials = try #require(json["materials"] as? [[String: Any]])
    materials[1] = materials[0]
    json["materials"] = materials
    var encoded = try JSONSerialization.data(withJSONObject: json, options: [.sortedKeys, .withoutEscapingSlashes])
    while !encoded.count.isMultiple(of: 4) { encoded.append(32) }
    glb.replaceSubrange(range, with: encoded)
    let total = UInt32(glb.count).littleEndian
    withUnsafeBytes(of: total) { glb.replaceSubrange(8 ..< 12, with: $0) }
    withUnsafeBytes(of: UInt32(encoded.count).littleEndian) { glb.replaceSubrange(12 ..< 16, with: $0) }
    return glb
}

@Test(
    arguments: [EarthUSDZOptimizationProfile.uvMappedBuildingBoxes, .texturedBuildingBoxes, .extendedBuildingBoxes, .transparentBuildingBoxes, .transparentBuildingBoxesFillingSmallHoles, .uvMappedSteppedBuildings, .extendedSteppedBuildings, .extendedExtrudedFootprints, .transparentExtrudedFootprints]
)
func buildingBoxesReopenMappedFaces(profile: EarthUSDZOptimizationProfile) async throws
{
    let parent = try preparationParent()
    defer { try? FileManager.default.removeItem(at: parent) }
    let transform = simd_double4x4(columns: (SIMD4(0, 6, 0, 0), SIMD4(0, 0, 6, 0), SIMD4(25, 0, 0, 0), SIMD4(6378124.5, -18, -18, 1)))
    let raw = try preparationArchive(parent: parent, count: 1, sourceOverride: texturedBlock(), transformOverride: transform)
    let destination = try EarthPreparationProfile()
    let collection = try await EarthModelPreparer().prepare(archive: raw, directoryURL: parent.appendingPathComponent("prepared"), profile: destination)
    let identity = try EarthCaptureIdentity(locationName: "Mapped", request: raw.request, detailName: "Standard")
    let options = try #require(profile.buildingOptions)
    let exporter = EarthUSDZExporter()
    let plan = try await exporter.preflight(collection: collection, destination: destination, options: options, optimization: profile, identity: identity)
    let result = try await exporter.export(plan: plan, fileURL: parent.appendingPathComponent("mapped.usdz"))
    let metadata = try #require(await exporter.metadata(fileURL: result.fileURL))
    let textured = profile != .uvMappedBuildingBoxes && profile != .uvMappedSteppedBuildings
    #expect(metadata.optimization == profile && metadata.options == options)
    #expect(metadata.lowCoverageFaceCount == (textured ? 0 : nil))
    #expect(result.textureCount == (textured ? 1 : 0))
    let restored = try await EarthUSDZExportReader().read(fileURL: result.fileURL)
    let mesh = try #require(restored.meshes.first)
    #expect(restored.triangleCount == 12 && mesh.vertices.count == 24)
    if profile.usesSteppedBuildings
    {
        #expect(metadata.buildingGroupCount == 1)
        #expect(mesh.name == "Building 1 - Box 1")
    }
    else { #expect(metadata.buildingGroupCount == nil) }
    let uvs = mesh.vertices.map(\.textureCoordinate)
    #expect(Set(uvs).count == 24)
    #expect(uvs.allSatisfy { $0.x > 0 && $0.x < 1 && $0.y > 0 && $0.y < 1 })
    let material = restored.materials[mesh.materialIndex]
    let image = material.baseColorTexture
    if !textured { #expect(image == nil); return }
    let texture = try #require(image)
    let pixels = try texture.decodedRGBA8()
    let masked = profile == .transparentBuildingBoxes || profile == .transparentBuildingBoxesFillingSmallHoles || profile == .transparentExtrudedFootprints
    #expect(material.alphaMode == (masked ? .mask : .opaque))
    #expect(material.isUnlit == !masked)
    #expect(material.alphaCutoff == 0.5)
    let underside = mesh.vertices.filter { $0.normal.y < -0.99 }
    try #require(underside.count == 4)
    let bottom = underside.map(\.textureCoordinate).reduce(.zero, +) / 4
    let offset = 4 * (Int(bottom.y * Float(texture.height)) * texture.width + Int(bottom.x * Float(texture.width)))
    #expect(pixels[offset + 3] == (masked ? 0 : 255))
    let front = mesh.vertices.filter { $0.normal.z > 0.99 }
    try #require(front.count == 4)
    let middle = front.map(\.textureCoordinate).reduce(.zero, +) / 4
    for vertex in front
    {
        let uv = (middle + vertex.textureCoordinate) / 2
        let index = 4 * (Int(uv.y * Float(texture.height)) * texture.width + Int(uv.x * Float(texture.width)))
        let top = vertex.position.y > 10, left = vertex.position.x < 0
        let expected: [UInt8] = top ? (left ? [255, 0, 0] : [0, 255, 0]) : (left ? [0, 0, 255] : [255, 255, 0])
        #expect(Array(pixels[index ..< index + 4]) == expected + [255])
    }
}

@Test func buildingBoxesRecoverRoofColorsAfterEviction() throws
{
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let boxes = [Float(0), 30].map
    { EarthBuildingBoxes.Box(center: SIMD3($0, 10, 0), axis: SIMD3(1, 0, 0), halfSize: SIMD3(6, 10, 6)) }
    let bake = EarthBuildingBake(layouts: boxes.map(EarthBuildingAtlas.init), staging: root, coverage: .neutral, capacity: 1)
    let red = EarthMaterial(name: "Roof", baseColor: SIMD4(1, 0, 0, 1), baseColorTexture: nil, metallic: 0, roughness: 1, isUnlit: true, isDoubleSided: false, alphaMode: .opaque, alphaCutoff: 0.5)
    try bake.consume(surface(-8 ... 38, -8 ... 8, height: 20), material: red)
    // A farther surface arriving after eviction must lose the depth test.
    try bake.consume(surface(-8 ... 38, -8 ... 8, height: 18), material: bake.material)
    for id in boxes.indices
    {
        let atlas = EarthBuildingAtlas(boxes[id])
        let roof = atlas.faces[3]
        let image = try bake.texture(id: id).decodedRGBA8()
        let offset = ((roof.y + roof.height / 2) * atlas.width + roof.x + roof.width / 2) * 4
        #expect(Array(image[offset ..< offset + 4]) == [255, 0, 0, 255])
    }
    #expect(bake.lowCoverageFaceCount == 8)
}

@Test(arguments: [false, true])
func buildingBoxesKeepOpenSilhouettesAndRepairOnlyEnclosedPinholes(repair: Bool) throws
{
    let layout = EarthBuildingAtlas(.init(center: .zero, axis: SIMD3(1, 0, 0), halfSize: SIMD3(6, 10, 6)))
    let face = layout.faces[0]
    let wall = SIMD4<UInt8>(215, 219, 223, 255)
    let neighbor = SIMD4<UInt8>(255, 0, 0, 255)
    var colors = Array(repeating: neighbor, count: layout.width * layout.height)
    func offset(_ x: Int, _ y: Int) -> Int { (y + face.y) * layout.width + face.x + x }
    for y in 0 ..< face.height
    {
        for x in 0 ..< face.width { colors[offset(x, y)] = wall }
    }
    // A diagonal path to the border, a 3x3 pinhole and a wider gap.
    for i in 0 ... 3 { colors[offset(i, i)] = .zero }
    for y in 6 ... 8 { for x in 6 ... 8 { colors[offset(x, y)] = .zero } }
    for y in 10 ... 14 { for x in 10 ... 14 { colors[offset(x, y)] = .zero } }
    try EarthBuildingMask.apply(to: &colors, face: face, stride: layout.width, fillHoles: repair)
    let clearWall = SIMD4<UInt8>(215, 219, 223, 0)
    #expect(colors[offset(0, 0)] == clearWall && colors[offset(3, 3)] == clearWall)
    #expect(colors[offset(7, 7)] == (repair ? wall : clearWall))
    #expect(colors[offset(10, 10)] == clearWall && colors[offset(12, 12)] == .zero)
    #expect(colors[offset(0, 1)] == wall && colors[offset(-1, 0)] == neighbor)
}

@Test func buildingBoxesExtendClosestOriginalPixelWithinIsland() throws
{
    let layout = EarthBuildingAtlas(.init(center: .zero, axis: SIMD3(1, 0, 0), halfSize: SIMD3(6, 10, 6)))
    let face = layout.faces[0]
    func offset(_ x: Int, _ y: Int) -> Int { (y + face.y) * layout.width + face.x + x }
    let blank = SIMD4<UInt8>(215, 219, 223, 255)
    var colors = Array(repeating: blank, count: layout.width * layout.height)
    // Empty rows, equal distances and a gap where Manhattan distance
    // would pick a different color. The first actual sample matches gray.
    let samples = [(0, 0), (4, 0), (11, 1), (6, 4), (10, 4), (22, 6), (12, 15), (18, 23), (3, 34), (15, 38)]
    let observed = Set(samples.map { offset($0.0, $0.1) })
    for (id, point) in samples.enumerated() where id > 0
    { colors[offset(point.0, point.1)] = SIMD4(UInt8(id), 20, 50, 255) }
    let original = colors
    try EarthBuildingMask.extendNearest(to: &colors, face: face, stride: layout.width, observed: observed.contains)
    var expected = original
    for y in 0 ..< face.height
    {
        for x in 0 ..< face.width
        {
            var best = Int.max
            for (sx, sy) in samples
            {
                let dx = sx - x, dy = sy - y
                let distance = dx * dx + dy * dy
                if distance < best
                {
                    expected[offset(x, y)] = original[offset(sx, sy)]
                    best = distance
                }
            }
        }
    }
    #expect(colors == expected)
}

@Test func steppedBuildingsKeepPodiumAndSeparateTowersAcrossTiles() throws
{
    let request = try EarthDownloadRequest(center: .init(latitude: 0, longitude: 0), widthMeters: 256, depthMeters: 256)
    let field = try EarthBuildingBoxes(request: request, residentTiles: 1)
    try field.consume(surface(-50 ... 50, -50 ... 50, height: 10))
    try field.consume(surface(-30 ... 30, -15 ... 15, height: 28))
    try field.consume(surface(-26 ... -6, -10 ... 10, height: 90))
    try field.consume(surface(6 ... 22, -10 ... 10, height: 75))
    let result = try field.fit(stepped: true)
    try #require(result.boxes.count == 3)
    let podium = result.boxes[0]
    #expect(result.boxes.allSatisfy { $0.groupID == 1 })
    #expect(podium.center.y - podium.halfSize.y == 10)
    #expect(podium.center.y + podium.halfSize.y == 28)
    #expect(result.boxes.dropFirst().allSatisfy { $0.center.y - $0.halfSize.y == 28 })
    #expect(Set(result.boxes.map { $0.center.y + $0.halfSize.y }) == [28, 75, 90])
    #expect(!result.boxes[1].overlaps(result.boxes[2]))
    let original = try field.fit()
    #expect(original.boxes.count == 2 && original.boxes.allSatisfy { $0.groupID == nil })
}

@Test func steppedBuildingsFollowRotatedSetbacksAndIgnoreSpire() throws
{
    let request = try EarthDownloadRequest(center: .init(latitude: 0, longitude: 0), widthMeters: 180, depthMeters: 180, rotationDegrees: 13)
    let field = try EarthBuildingBoxes(request: request)
    try field.consume(surface(-130 ... 130, -130 ... 130, height: 0))
    let angle = Float.pi / 6
    try field.consume(surface(-25 ... 25, -20 ... 20, height: 21, angle: angle))
    try field.consume(surface(-14 ... 18, -14 ... 14, height: 50, angle: angle))
    try field.consume(surface(-7 ... 7, -8 ... 8, height: 95, angle: angle))
    try field.consume(surface(-1 ... 1, -1 ... 1, height: 170, angle: angle))
    let fit = try field.fit(stepped: true)
    try #require(fit.boxes.count == 3)
    #expect(fit.boxes.map { $0.center.y - $0.halfSize.y } == [0, 21, 50])
    #expect(fit.boxes.map { $0.center.y + $0.halfSize.y } == [21, 50, 95])
    let axis = SIMD3(cos(angle), Float(0), sin(angle))
    for (box, width) in zip(fit.boxes, [Float(50), 32, 14])
    {
        #expect(abs(simd_dot(axis, box.axis)) > 0.999)
        #expect(abs(box.halfSize.x * 2 - width) < 0.6)
    }
}

@Test func steppedBuildingsKeepStreetOpenBetweenIndependentRoofs() throws
{
    let request = try EarthDownloadRequest(center: .init(latitude: 0, longitude: 0), widthMeters: 120, depthMeters: 100)
    let field = try EarthBuildingBoxes(request: request)
    try field.consume(surface(-60 ... 60, -50 ... 50, height: 0))
    for x: ClosedRange<Float> in [-30 ... -10, 10 ... 30]
    { try field.consume(surface(x, -20 ... 20, height: 55)) }
    let fit = try field.fit(stepped: true)
    #expect(fit.boxes.map(\.groupID) == [1, 2])
    #expect(fit.boxes.allSatisfy { abs($0.center.x) - $0.halfSize.x >= 9.99 })
}

@Test func steppedBuildingsKeepCornerRecessesWithUnchangedOuterBounds() throws
{
    let request = try EarthDownloadRequest(center: .init(latitude: 0, longitude: 0), widthMeters: 100, depthMeters: 100)
    let field = try EarthBuildingBoxes(request: request)
    try field.consume(surface(-50 ... 50, -50 ... 50, height: 0))
    try field.consume(surface(-24 ... 24, -24 ... 24, height: 40))
    // Two opposite corners disappear, leaving the bounding box unchanged.
    try field.consume(surface(-8 ... 24, -24 ... -8, height: 75))
    try field.consume(surface(-24 ... 24, -8 ... 8, height: 75))
    try field.consume(surface(-24 ... 8, 8 ... 24, height: 75))
    try field.consume(surface(-6 ... 6, -6 ... 6, height: 120))
    let result = try field.fit(stepped: true)
    let middle = result.boxes.filter { $0.center.y - $0.halfSize.y == 40 }
    try #require(middle.count == 3)
    let cornerArea: Float = 16 * 16
    let expectedArea: Float = 48 * 48 - 2 * cornerArea
    #expect(middle.reduce(Float(0)) { $0 + $1.area } == expectedArea)
    for (i, box) in middle.enumerated()
    {
        #expect(box.center.y + box.halfSize.y == 75)
        #expect(middle.prefix(i).allSatisfy { !box.overlaps($0) })
    }
    let top = try #require(result.boxes.last)
    #expect(top.center.y - top.halfSize.y == 75 && top.center.y + top.halfSize.y == 120)
    #expect(result.boxes.allSatisfy { $0.groupID == 1 })
}

@Test(arguments: [false, true])
func extrudedFootprintsCloseConcaveAndCourtyardRoofs(courtyard: Bool) throws
{
    let request = try EarthDownloadRequest(center: .init(latitude: 0, longitude: 0), widthMeters: 256, depthMeters: 256)
    let field = try EarthBuildingBoxes(request: request, residentTiles: 1)
    try field.consume(surface(-130 ... 130, -130 ... 130, height: 5))
    try field.consume(surface(-20 ... -10, -20 ... 20, height: 35))
    try field.consume(surface(-10 ... 20, -20 ... -10, height: 35))
    if courtyard
    {
        try field.consume(surface(10 ... 20, -10 ... 20, height: 35))
        try field.consume(surface(-10 ... 10, 10 ... 20, height: 35))
    }
    let result = try field.fit(extruded: true)
    try #require(result.count == 1)
    let mesh = result.mesh(0, mapped: true)
    var edges: [SIMD3<Float>: [SIMD3<Float>: Int]] = [:]
    var area: Float = 0
    for i in stride(from: 0, to: mesh.triangleIndices.count, by: 3)
    {
        let tri = mesh.triangleIndices[i ..< i + 3].map { mesh.vertices[Int($0)] }
        let cross = simd_cross(tri[1].position - tri[0].position, tri[2].position - tri[0].position)
        #expect(simd_dot(simd_normalize(cross), tri[0].normal) > 0.999)
        if cross.y > 0 { area += cross.y / 2 }
        for j in 0 ..< 3 { edges[tri[j].position, default: [:]][tri[(j + 1) % 3].position, default: 0] += 1 }
    }
    #expect(area == (courtyard ? 1200 : 700))
    for (p, neighbors) in edges
    {
        for (q, count) in neighbors { #expect(count == 1 && edges[q]?[p] == 1) }
    }
    let atlas = result.layout(0)
    let mask = try #require(try atlas.roofMask())
    let roof = try #require(atlas.faces.last)
    #expect(!mask[(roof.height / 2) * roof.width + roof.width / 2])
    #expect(mask[0])
}

@Test func extrudedFootprintsReopenCourtyard() async throws
{
    let parent = try preparationParent()
    defer { try? FileManager.default.removeItem(at: parent) }
    let request = try EarthDownloadRequest(center: .init(latitude: 0, longitude: 0), widthMeters: 128, depthMeters: 128)
    let transform = simd_double4x4(columns: (SIMD4(0, 1, 0, 0), SIMD4(0, 0, 1, 0), SIMD4(1, 0, 0, 0), SIMD4(6378137, 0, 0, 1)))
    let raw = try preparationArchive(parent: parent, count: 1, sourceOverride: roofGridGLB(count: 0, courtyard: true), transformOverride: transform, requestOverride: request)
    let profile = try EarthPreparationProfile()
    let collection = try await EarthModelPreparer().prepare(archive: raw, directoryURL: parent.appendingPathComponent("prepared"), profile: profile)
    let identity = try EarthCaptureIdentity(locationName: "Grid", request: raw.request, detailName: "Standard")
    let exporter = EarthUSDZExporter()
    let plan = try await exporter.preflight(collection: collection, destination: profile, options: EarthBuildingBoxes.options, optimization: .extrudedFootprints, identity: identity)
    #expect(plan.footprintCount == 1 && plan.buildingBoxCount == nil)
    let result = try await exporter.export(plan: plan, fileURL: parent.appendingPathComponent("courtyard.usdz"))
    let info = try #require(await exporter.metadata(fileURL: result.fileURL))
    #expect(info.formatVersion == 3 && info.footprintCount == 1 && info.incompleteFootprintCount == 0)
    let reopened = try await EarthUSDZExportReader().read(fileURL: result.fileURL)
    #expect(reopened.triangleCount == 32 && reopened.meshes.first?.name == "Building Footprint 1")
}

@Test func extrudedFootprintsKeepTowersSeparateOverLowPodium() throws
{
    let request = try EarthDownloadRequest(center: .init(latitude: 0, longitude: 0), widthMeters: 120, depthMeters: 120)
    let field = try EarthBuildingBoxes(request: request)
    try field.consume(surface(-60 ... 60, -60 ... 60, height: 0))
    try field.consume(surface(-40 ... 40, -25 ... 25, height: 18))
    try field.consume(surface(-35 ... -15, -10 ... 10, height: 95))
    try field.consume(surface(15 ... 35, -10 ... 10, height: 80))
    let result = try field.fit(extruded: true)
    #expect(result.footprints.map(\.roof).sorted() == [80, 95])
    #expect(result.footprints.allSatisfy { $0.points.allSatisfy { abs($0.x) >= 15 } })
}

@Test func buildingDeliveryMergesBoxesAndPreservesTheSameCityInBothPackages() async throws
{
    let parent = try preparationParent()
    defer { try? FileManager.default.removeItem(at: parent) }
    let request = try EarthDownloadRequest(center: .init(latitude: 0, longitude: 0), widthMeters: 2048, depthMeters: 2048)
    let transform = simd_double4x4(columns: (SIMD4(0, 1, 0, 0), SIMD4(0, 0, 1, 0), SIMD4(1, 0, 0, 0), SIMD4(6378137, 0, 0, 1)))
    let raw = try preparationArchive(parent: parent, count: 1, sourceOverride: roofGridGLB(count: 3), transformOverride: transform, requestOverride: request)
    let profile = try EarthPreparationProfile()
    let collection = try await EarthModelPreparer().prepare(archive: raw, directoryURL: parent.appendingPathComponent("prepared"), profile: profile)
    let identity = try EarthCaptureIdentity(locationName: "Grid", request: raw.request, detailName: "Standard")
    let exporter = EarthUSDZExporter()
    let style = EarthUSDZOptimizationProfile.extendedSteppedBuildings
    let options = try #require(style.buildingOptions)
    let plan = try await exporter.preflight(collection: collection, destination: profile, options: options, optimization: style, identity: identity)
    let file = parent.appendingPathComponent("grid.usdz")
    _ = try await exporter.export(plan: plan, fileURL: file)
    let original = try await EarthUSDZExportReader().read(fileURL: file)
    try #require(original.meshes.count == 3)
    let output = parent.appendingPathComponent("Grid", isDirectory: true)
    let delivery = EarthBuildingDelivery()
    let count = try await delivery.write(source: file, destination: output)
    #expect(count == 1)
    let combined = output.appendingPathComponent("Grid.usdz")
    let archive = try EarthUSDZArchiveReader(combined, maximumBytes: 1024 * 1024)
    #expect(archive.members.keys.filter { $0.hasSuffix(".png") }.count == 1)
    #expect(try await exporter.metadata(fileURL: combined) == nil)
    let reference = output.appendingPathComponent("Grid.messearth")
    let compact = try checkCompactCity(output.appendingPathComponent("Grid.messearthcompact"), reference: reference)
    let catalog = compact.city
    func checkLayout(_ package: EarthCompactCatalog, ground: [Int]) throws
    {
        let fields = try #require(JSONSerialization.jsonObject(with: package.cityManifest) as? [String: Any])
        let layout = try #require(fields["buildingLayout"] as? [String: Any])
        #expect(layout["version"] as? Int == 1)
        #expect(layout["groundRegionIDs"] as? [Int] == ground)
        let regions = try #require(layout["regions"] as? [[String: Any]])
        try #require(regions.count == 1)
        #expect(regions[0]["id"] as? Int == 1)
        let sheets = try #require(regions[0]["city"] as? [[[String: Int]]])
        try #require(sheets.count == 1)
        #expect(sheets[0].compactMap { $0["box"] }.sorted() == [1, 2, 3])
        #expect(sheets[0].compactMap { $0["group"] }.sorted() == [1, 2, 3])
    }
    try checkLayout(compact, ground: [])
    #expect(catalog.bounds.minimum == original.bounds.minimum && catalog.bounds.maximum == original.bounds.maximum)
    #expect(catalog.manifest.attributions == original.attributions)
    let slice = try catalog.slice(1, level: .native)
    let pack = try Data(contentsOf: reference.appendingPathComponent(catalog.packs[slice.pack].name))
    let page = try catalog.decode(pack[slice.range], regionID: 1, refinement: .native)
    try #require(page.draws.count == 1)
    #expect(page.draws[0].indices.count == original.triangleCount * 3 * 4)
    await #expect(throws: EarthPreparationError.self) { try await delivery.write(source: file, destination: output) }

    let grounded = parent.appendingPathComponent("Streets")
    _ = try await delivery.write(
        source: file,
        destination: grounded,
        ground: .textured(prepared: collection.directoryURL, longEdge: 256, extendNearest: true)
    )
    let withGround = try checkCompactCity(grounded.appendingPathComponent("Streets.messearthcompact"), reference: grounded.appendingPathComponent("Streets.messearth"))
    #expect(withGround.city.manifest.regions.count == 2)
    try checkLayout(withGround, ground: [2])
    let floor = try withGround.city.region(2)
    #expect(floor.bounds.minimum == SIMD3<Float>(-1024, 0, -1024))
    #expect(floor.bounds.maximum == SIMD3<Float>(1024, 0, 1024))
    let originalDetail = try catalog.region(1).detail
    #expect(try withGround.city.region(1).detail.sha256 == originalDetail.sha256)
    let combinedGround = try EarthUSDZArchiveReader(grounded.appendingPathComponent("Streets.usdz"), maximumBytes: 1024 * 1024)
    let layer = try combinedGround.data("model1.usda", maximumBytes: 1024 * 1024)
    #expect(String(decoding: layer, as: UTF8.self).contains("displayName = \"Ground\""))
}

@Test(arguments: [false, true])
func groundProjectionKeepsRotatedStreetColorsAndExcludesRoofs(extend: Bool) throws
{
    let parent = try preparationParent()
    defer { try? FileManager.default.removeItem(at: parent) }
    let request = try EarthDownloadRequest(center: .init(latitude: 0, longitude: 0), widthMeters: 8, depthMeters: 4, rotationDegrees: 90)
    let face = try EarthBuildingGroundPlane.projection(request: request, elevation: -19, side: 8)
    let bake = EarthBuildingBake(layouts: [.init(ground: face)], staging: parent, coverage: extend ? .extendNearest : .neutral)
    func paint(_ x: ClosedRange<Float>, _ z: ClosedRange<Float>, _ elevation: Float, _ color: SIMD4<Float>) throws
    {
        let material = EarthMaterial(name: "Street", baseColor: color, baseColorTexture: nil, metallic: 0, roughness: 1, isUnlit: true, isDoubleSided: false, alphaMode: .opaque, alphaCutoff: 0.5)
        try bake.consume(surface(x, z, height: elevation), material: material)
    }
    // At 90 degrees, north is image left and east is image top.
    try paint(0 ... 2, -4 ... -2, -19, SIMD4(1, 0, 0, 1))
    try paint(-2 ... 0, 2 ... 4, -18, SIMD4(0, 1, 0, 1))
    try paint(-2 ... 2, -4 ... 4, -6, SIMD4(0, 0, 1, 1))
    let image = try bake.texture(id: 0)
    #expect(image.width == 8 && image.height == 4)
    #expect(bake.observedGroundPixels == 8)
    let pixels = try image.decodedRGBA8()
    func pixel(_ x: Int, _ y: Int) -> [UInt8]
    {
        let start = 4 * (y * image.width + x)
        return Array(pixels[start ..< start + 4])
    }
    #expect(pixel(0, 0) == [255, 0, 0, 255])
    #expect(pixel(7, 3) == [0, 255, 0, 255])
    #expect(pixel(3, 0) == (extend ? [255, 0, 0, 255] : [215, 219, 223, 255]))
    #expect(pixel(4, 3) == (extend ? [0, 255, 0, 255] : [215, 219, 223, 255]))
}

@Test func buildingSettingsReopenIndividualAndBatchedGround() async throws
{
    let parent = try preparationParent()
    defer { try? FileManager.default.removeItem(at: parent) }
    let request = try EarthDownloadRequest(center: .init(latitude: 0, longitude: 0), widthMeters: 2048, depthMeters: 2048)
    let transform = simd_double4x4(columns: (SIMD4(0, 1, 0, 0), SIMD4(0, 0, 1, 0), SIMD4(1, 0, 0, 0), SIMD4(6378137, 0, 0, 1)))
    let raw = try preparationArchive(parent: parent, count: 1, sourceOverride: roofGridGLB(count: 3), transformOverride: transform, requestOverride: request)
    let profile = try EarthPreparationProfile()
    let collection = try await EarthModelPreparer().prepare(archive: raw, directoryURL: parent.appendingPathComponent("prepared"), profile: profile)
    let identity = try EarthCaptureIdentity(locationName: "Grid", request: raw.request, detailName: "Standard")
    let exporter = EarthUSDZExporter()
    let cases: [(EarthUSDZOptimizationProfile, EarthUSDZBuildingSettings)] = [
        (.steppedBuildings, .init(spatialBatches: true, ground: .textured(longEdge: 256, extendNearest: true), wireframe: .init(widthCentimeters: 50, sRGB: 0xFF8800))),
        (.buildingBoxes, .init(ground: .solid(sRGB: 0xFF0000), wireframe: .init())),
        (.extendedSteppedBuildings, .init(spatialBatches: true, ground: .textured(longEdge: 256, extendNearest: true))),
        (.buildingBoxes, .init(ground: .solid(sRGB: 0xFF0000))),
        (.transparentBuildingBoxes, .init(spatialBatches: true)),
        (.buildingBoxes, .init(spatialBatches: true, ground: .textured(longEdge: 256, extendNearest: false))),
    ]
    for (index, pair) in cases.enumerated()
    {
        let (style, settings) = pair
        let options = try #require(style.buildingOptions)
        let plan = try await exporter.preflight(collection: collection, destination: profile, options: options, optimization: style, identity: identity, buildingSettings: settings)
        let file = parent.appendingPathComponent("grid-\(index).usdz")
        _ = try await exporter.export(plan: plan, fileURL: file)
        let metadata = try #require(try await exporter.metadata(fileURL: file))
        #expect(metadata.buildingSettings == settings)
        #expect(metadata.buildingBoxCount == 3)
        let result = try await EarthUSDZExportReader().read(fileURL: file)
        let boxes = result.meshes.filter { $0.name != "Ground" }
        #expect(boxes.count == (settings.spatialBatches ? 1 : 3))
        if settings.spatialBatches { #expect(metadata.buildingBatches?.first?.map(\.box).sorted() == [1, 2, 3]) }
        if settings.ground != .none
        {
            let ground = try #require(result.meshes.first { $0.name == "Ground" })
            if let wire = settings.wireframe
            {
                #expect(metadata.formatVersion == 6)
                #expect(metadata.wireframeBoxes?.count == 3 * 32)
                var invalid = metadata
                invalid.wireframeBoxes = Data(count: 3 * 32)
                #expect(throws: EarthUSDZExportError.self) { try invalid.validate() }
                #expect(result.triangleCount == 434)
                #expect(metadata.vertexCount == 868)
                for box in boxes
                {
                    let frame = result.materials[box.materialIndex]
                    #expect(!frame.isUnlit && frame.baseColor == wire.material.baseColor)
                    #expect(frame.baseColorTexture == nil && box.materialIndex != ground.materialIndex)
                }
            }
            else { #expect(result.triangleCount == 38) }
            #expect(result.materials[ground.materialIndex].isUnlit == (settings.wireframe == nil))
            let material = result.materials[ground.materialIndex]
            if case .solid = settings.ground { #expect(material.baseColor == SIMD4<Float>(1, 0, 0, 1)) }
            else { #expect(material.baseColorTexture?.width == 256) }
        }
        else
        {
            #expect(result.triangleCount == 36)
            #expect(result.materials.first?.alphaMode == .mask)
        }
    }
}

@Test func rotatedWireframeIsClosedAndOpenThroughTheCenter() throws
{
    let box = EarthBuildingBoxes.Box(center: SIMD3(-24, 20, 133), axis: SIMD3(0.6, 0, 0.8), halfSize: SIMD3(4, 10, 3))
    let mesh = try EarthBuildingWireframe.mesh(id: 0, name: "Frame", indices: [0], boxes: [box], style: .init())
    var edges: [[SIMD3<Float>]: Int] = [:]
    var volume: Float = 0
    for i in stride(from: 0, to: mesh.triangleIndices.count, by: 3)
    {
        let vertices = mesh.triangleIndices[i ..< i + 3].map { mesh.vertices[Int($0)] }
        let points = vertices.map { $0.position - box.center }
        let cross = simd_cross(points[1] - points[0], points[2] - points[0])
        #expect(simd_dot(simd_normalize(cross), vertices[0].normal) > 0.999)
        volume += simd_dot(points[0], cross) / 6
        for j in 0 ..< 3 { edges[[points[j], points[(j + 1) % 3]], default: 0] += 1 }
    }
    #expect(edges.allSatisfy { pair, count in count == 1 && edges[Array(pair.reversed())] == 1 })
    // Four beams per axis, with the eight corner cubes counted only once.
    let beamWidth: Float = 0.25
    let beamVolume = Float(4 * (8 + 20 + 6)) * beamWidth * beamWidth
    let expected = beamVolume - 16 * beamWidth * beamWidth * beamWidth
    #expect(abs(volume - expected) < 0.001)
}

@Test func voxelGridPreservesVerticalFacesAndCullsSharedWalls() throws
{
    let request = try EarthDownloadRequest(center: .init(latitude: 0, longitude: 0), widthMeters: 4, depthMeters: 2, rotationDegrees: 90)
    let grid = try EarthVoxelGrid(request: request, settings: .init(size: .two))
    let vertices = [SIMD3<Float>(0, 0, -4), SIMD3(0, 2, -4), SIMD3(0, 2, 4), SIMD3(0, 0, 4)].map
    {
        EarthVertex(position: $0, normal: SIMD3(1, 0, 0), textureCoordinate: .zero, color: SIMD4(1, 0, 0, 1))
    }
    let wall = EarthMesh(id: 0, name: "Wall", vertices: vertices, triangleIndices: [0, 1, 2, 0, 2, 3], materialIndex: 0)
    try grid.consume(wall, material: EarthBuildingBoxes.material)
    try grid.consume(wall, material: EarthBuildingBoxes.material)
    let result = try grid.finish()
    #expect(result.cells.count == 2)
    #expect(result.faces == 10)
    let (mesh, material) = try result.layer(0)
    let pixels = try #require(try material.baseColorTexture?.decodedRGBA8())
    #expect(pixels[0] > 150 && pixels[1] == 0 && pixels[2] == 0)
    for i in stride(from: 0, to: mesh.triangleIndices.count, by: 3)
    {
        let p = mesh.triangleIndices[i ... i + 2].map { mesh.vertices[Int($0)] }
        let normal = simd_cross(p[1].position - p[0].position, p[2].position - p[0].position)
        #expect(simd_dot(normal, p[0].normal) > 3.99)
        #expect(abs(p[0].position.z) <= 2.001)
    }
}

@Test func voxelAppearancePreservesExistingMetadata() throws
{
    let decoder = JSONDecoder()
    let legacy = Data(#"{"size":4,"appearance":"clay"}"#.utf8)
    let grid = try decoder.decode(EarthVoxelGridSettings.self, from: legacy)
    #expect(grid.appearance == .clay)
    #expect(grid.appearance.baseColor == SIMD4<Float>(0.78, 0.71, 0.62, 1))
    let encoded = try JSONEncoder().encode(EarthVoxelGridSettings.Appearance.solid(sRGB: 0x0080FF))
    #expect(String(decoding: encoded, as: UTF8.self) == #""solid_0080FF""#)
    for value in ["solid_FFFFF", "solid_1000000", "solid_+12345", "solid_RRGGBB"]
    {
        #expect(EarthVoxelGridSettings.Appearance(rawValue: value) == nil)
    }
}

@Test func voxelGridReopensColoredAndSolidUSDZ() async throws
{
    let parent = try preparationParent()
    defer { try? FileManager.default.removeItem(at: parent) }
    let request = try EarthDownloadRequest(center: .init(latitude: 0, longitude: 0), widthMeters: 2048, depthMeters: 2048)
    let transform = simd_double4x4(columns: (SIMD4(0, 1, 0, 0), SIMD4(0, 0, 1, 0), SIMD4(1, 0, 0, 0), SIMD4(6378137, 0, 0, 1)))
    let raw = try preparationArchive(parent: parent, count: 1, sourceOverride: roofGridGLB(count: 3), transformOverride: transform, requestOverride: request)
    let profile = try EarthPreparationProfile()
    let collection = try await EarthModelPreparer().prepare(archive: raw, directoryURL: parent.appendingPathComponent("prepared"), profile: profile)
    let identity = try EarthCaptureIdentity(locationName: "Grid", request: raw.request, detailName: "Standard")
    let exporter = EarthUSDZExporter()
    var counts = Set<Int>()
    for appearance in [EarthVoxelGridSettings.Appearance.sampledColors, .solid(sRGB: 0x0080FF), .clay]
    {
        let grid = EarthVoxelGridSettings(size: .four, appearance: appearance)
        let plan = try await exporter.preflight(collection: collection, destination: profile, options: grid.options, optimization: .init(voxelGrid: grid), identity: identity)
        let file = parent.appendingPathComponent(appearance.rawValue + ".usdz")
        _ = try await exporter.export(plan: plan, fileURL: file)
        let metadata = try #require(try await exporter.metadata(fileURL: file))
        #expect(metadata.optimization?.voxelGrid == grid && metadata.voxelCount == plan.voxelCount)
        #expect(metadata.buildingBoxCount == nil && metadata.formatVersion == 7)
        let reopened = try await EarthUSDZExportReader().read(fileURL: file)
        #expect(reopened.materials.allSatisfy { !$0.isUnlit && ($0.baseColorTexture != nil) == (appearance == .sampledColors) })
        if case .solid = appearance
        {
            let material = try #require(reopened.materials.first)
            #expect(simd_distance(material.baseColor, SIMD4(0, 0.21586, 1, 1)) < 0.001)
        }
        counts.insert(reopened.triangleCount)
        var invalid = metadata
        invalid.voxelCount = -1
        #expect(throws: EarthUSDZExportError.self) { try invalid.validate() }
    }
    #expect(counts.count == 1)
}

@Test func voxelCityLevelsMatchAcrossPackages() async throws
{
    let parent = try preparationParent()
    defer { try? FileManager.default.removeItem(at: parent) }
    let request = try EarthDownloadRequest(center: .init(latitude: 0, longitude: 0), widthMeters: 1180, depthMeters: 1170, rotationDegrees: 27)
    let transform = simd_double4x4(columns: (SIMD4(0, 1, 0, 0), SIMD4(0, 0, 1, 0), SIMD4(1, 0, 0, 0), SIMD4(6378136, 0, 0, 1)))
    let raw = try preparationArchive(parent: parent, count: 1, sourceOverride: roofGridGLB(count: 3), transformOverride: transform, requestOverride: request)
    let collection = try await EarthModelPreparer().prepare(archive: raw, directoryURL: parent.appendingPathComponent("prepared"), profile: EarthPreparationProfile())
    let exporter = EarthAssetExporter()
    let cancelled = parent.appendingPathComponent("cancelled.messearthcompact")
    let task = Task
    {
        try await exporter.exportVoxelCity(collection: collection, request: request, settings: .init(size: .sixteen), directoryURL: cancelled)
        { _ in withUnsafeCurrentTask { $0?.cancel() } }
    }
    await #expect(throws: CancellationError.self) { try await task.value }
    #expect(!FileManager.default.fileExists(atPath: cancelled.path))
    #expect(try !FileManager.default.contentsOfDirectory(atPath: parent.path).contains { $0.hasSuffix(".partial") })
    for appearance in [EarthVoxelGridSettings.Appearance.sampledColors, .solid(sRGB: 0x0080FF), .clay]
    {
        let settings = EarthVoxelGridSettings(size: .sixteen, appearance: appearance)
        let base = parent.appendingPathComponent(appearance.rawValue)
        let reference = try await exporter.exportVoxelCity(collection: collection, request: request, settings: settings, directoryURL: base.appendingPathExtension("messearth"))
        let folder = try await exporter.exportVoxelCity(collection: collection, request: request, settings: settings, directoryURL: base.appendingPathExtension("messearthcompact"))
        let catalog = try checkCompactCity(folder, reference: reference)
        #expect(catalog.city.manifest.version == 4)
        #expect(catalog.city.manifest.regions.count > 1)
        #expect(catalog.city.bounds.minimum.y < 0)
        var triangles = [Int](repeating: 0, count: 4)
        for region in catalog.city.manifest.regions
        {
            for level in EarthCompactCatalog.Level.allCases
            {
                let slice = try catalog.slice(region.id, level: level)
                let pack = try Data(contentsOf: folder.appendingPathComponent(catalog.packs[slice.pack].name))
                let page = try catalog.decode(pack[slice.range], packByteCount: pack.count, regionID: region.id, level: level)
                let draw = try #require(page.draws.first)
                #expect(page.draws.count == 1 && draw.meshID == region.id && draw.pixels.isEmpty)
                #expect(draw.baseColor == appearance.baseColor)
                if case .solid = appearance { #expect(simd_distance(draw.baseColor, SIMD4(0, 0.21586, 1, 1)) < 0.00001) }
                triangles[level.rawValue] += draw.triangleCount
            }
        }
        #expect(triangles[0] < triangles[1] && triangles[1] < triangles[2] && triangles[2] < triangles[3], "Triangle counts by level \(triangles)")
        await #expect(throws: EarthPreparationError.invalidDestination)
        {
            _ = try await exporter.exportVoxelCity(collection: collection, request: request, settings: settings, directoryURL: folder)
        }
    }
}

@Test func voxelCityAreaWeightsAndWinding() throws
{
    let request = try EarthDownloadRequest(center: .init(latitude: 0, longitude: 0), widthMeters: 2, depthMeters: 1)
    let settings = EarthVoxelGridSettings(size: .one)
    let grid = try EarthVoxelGrid(request: request, settings: settings)
    let red = EarthMaterial(name: "Red", baseColor: SIMD4(1, 0, 0, 1), baseColorTexture: nil, metallic: 0, roughness: 1, isUnlit: false, isDoubleSided: false, alphaMode: .opaque, alphaCutoff: 0.5)
    let blue = EarthMaterial(name: "Blue", baseColor: SIMD4(0, 0, 1, 1), baseColorTexture: nil, metallic: 0, roughness: 1, isUnlit: false, isDoubleSided: false, alphaMode: .opaque, alphaCutoff: 0.5)
    try grid.consume(surface(-1 ... 0, -0.5 ... 0.5, height: -0.25), material: red)
    try grid.consume(surface(0 ... 0.5, -0.5 ... 0.5, height: -0.25), material: blue)
    let region = EarthVoxelRegion(grid: grid, cells: Array(grid.accumulated.keys), settings: settings)
    let native = try region.page(id: 1, stride: 1)
    let coarse = try region.page(id: 1, stride: 8)
    #expect(native.faces == 10 && coarse.faces == 6)
    let record = EarthAssetCatalog.Region(id: 1, bounds: region.bounds, sourceSHA256: String(repeating: "0", count: 64), overviewErrorMeters: 0, overview: coarse.bytes, detail: native.bytes)
    let manifest = try EarthAssetCatalog.encode(sourceSHA256: record.sourceSHA256, coversEntireSource: true, origin: .zero, attributions: ["Test"], overviewTriangleFraction: 1, maximumErrorMeters: 0, overviewTextureDimension: 64, regions: [record])
    let page = try EarthAssetCatalog(manifestData: manifest).decode(coarse.bytes, regionID: 1, level: .overview)
    let draw = try #require(page.draws.first)
    page.bytes.withUnsafeBytes
    { (bytes: UnsafeRawBufferPointer) in
        func triple(_ i: Int, _ component: Int = 0) -> SIMD3<Float>
        {
            let offset = draw.vertices.lowerBound + i * EarthAssetPage.vertexStride + 4 * component
            return SIMD3((0 ..< 3).map { bytes.loadUnaligned(fromByteOffset: offset + $0 * 4, as: Float.self) })
        }
        for i in stride(from: 0, to: draw.vertexCount, by: 4)
        {
            let normal = simd_cross(triple(i + 1) - triple(i), triple(i + 2) - triple(i))
            #expect(simd_dot(normal, triple(i) - SIMD3(0, -0.5, 0)) > 0)
            #expect(simd_distance(triple(i, 5), SIMD3<Float>(2.0 / 3, 0, 1.0 / 3)) < 0.00001)
        }
    }
}

@Test func heightfieldKeepsRotationGapsAndTopSurfaceAcrossTiles() throws
{
    let request = try EarthDownloadRequest(center: .init(latitude: 0, longitude: 0), widthMeters: 256, depthMeters: 16, rotationDegrees: 30)
    let field = try EarthBuildingBoxes(request: request, residentTiles: 1)
    let angle = Float.pi / 6
    for range: ClosedRange<Float> in [-128 ... -56, -40 ... 0, 0 ... 128]
    { try field.consume(surface(range, -8 ... 8, height: -5, angle: angle)) }
    try field.consume(surface(-6 ... 6, -8 ... 8, height: 15, angle: angle))
    try field.consume(surface(-1 ... 1, -1 ... 1, height: 100, angle: angle))
    let mesh = try field.heightfield(.init(spacing: .eight, heightPercent: 150)).mesh()
    // Missing column at -48 removes two strips of quads. A narrow spike
    // cannot displace the median roof at the seam between the source parts.
    #expect(mesh.triangleIndices.count == 30 * 2 * 6)
    #expect(mesh.vertices.count == 32 * 3)
    let axis = SIMD3(cos(angle), Float(0), sin(angle))
    for v in mesh.vertices
    {
        let east = simd_dot(v.position, axis)
        #expect(abs(east + 48) > 4)
        #expect(v.position.y == (abs(east) < 1 ? 25 : -5))
        #expect(v.normal.y > 0 && abs(simd_length(v.normal) - 1) < 1e-5)
    }
    let flat = try field.heightfield(.init(spacing: .eight, heightPercent: 0)).mesh()
    #expect(flat.triangleIndices == mesh.triangleIndices)
    #expect(flat.vertices.allSatisfy { $0.position.y == -5 && $0.normal.y > 0.999 })
    #expect(throws: EarthUSDZExportError.self) { try field.heightfield(.init(heightPercent: 151)) }
    let empty = try EarthBuildingBoxes(request: request)
    #expect(throws: EarthUSDZExportError.self) { try empty.heightfield(.init()) }
}

@Test func heightfieldReopensAllAppearancesWithMatchingBudgets() async throws
{
    let parent = try preparationParent()
    defer { try? FileManager.default.removeItem(at: parent) }
    let request = try EarthDownloadRequest(center: .init(latitude: 0, longitude: 0), widthMeters: 128, depthMeters: 64)
    let transform = simd_double4x4(columns: (SIMD4(0, 1, 0, 0), SIMD4(0, 0, 1, 0), SIMD4(1, 0, 0, 0), SIMD4(6378137, 0, 0, 1)))
    let raw = try preparationArchive(parent: parent, count: 1, sourceOverride: roofGridGLB(count: 3), transformOverride: transform, requestOverride: request)
    let profile = try EarthPreparationProfile()
    let collection = try await EarthModelPreparer().prepare(archive: raw, directoryURL: parent.appendingPathComponent("prepared"), profile: profile)
    let identity = try EarthCaptureIdentity(locationName: "Relief", request: raw.request, detailName: "Standard")
    let exporter = EarthUSDZExporter()
    let tooSmall = try EarthPreparationProfile(maximumVerticesPerModel: 4)
    let field = EarthHeightfieldSettings()
    let refused = try await exporter.preflight(collection: collection, destination: tooSmall, options: field.options, optimization: .init(heightfield: field), identity: identity)
    #expect(!refused.canExport)
    let textured = EarthHeightfieldSettings(spacing: .eight, heightPercent: 125, texture: .init(longEdge: 256))
    let small = try EarthPreparationProfile(maximumDecodedTextureBytesPerModel: 256 * 128 * 4 - 1)
    let overBudget = try await exporter.preflight(collection: collection, destination: small, options: textured.options, optimization: .init(heightfield: textured), identity: identity)
    #expect(!overBudget.canExport)
    let wire = EarthHeightfieldSettings(spacing: .eight, heightPercent: 50, wireframe: .init(widthCentimeters: 40, sRGB: 0x0080FF))
    let sheetOnly = try EarthPreparationProfile(maximumVerticesPerModel: 17 * 9)
    let oversized = try await exporter.preflight(collection: collection, destination: sheetOnly, options: wire.options, optimization: .init(heightfield: wire), identity: identity)
    #expect(!oversized.canExport)
    let terraces = EarthHeightfieldSettings(spacing: .eight, texture: .init(longEdge: 256), terraceStepMeters: 5)
    let tooDetailed = try await exporter.preflight(collection: collection, destination: sheetOnly, options: terraces.options, optimization: .init(heightfield: terraces), identity: identity)
    #expect(!tooDetailed.canExport)
    var smoothedTerraces = terraces
    smoothedTerraces.smoothing = .medium
    var smoothedWire = wire
    smoothedWire.smoothing = .light
    for (index, field) in [EarthHeightfieldSettings(spacing: .four), .init(spacing: .sixteen, heightPercent: 0, solidSRGB: 0x0080FF), textured, wire, terraces, smoothedTerraces, smoothedWire].enumerated()
    {
        let plan = try await exporter.preflight(collection: collection, destination: profile, options: field.options, optimization: .init(heightfield: field), identity: identity)
        let file = parent.appendingPathComponent("field-\(index).usdz")
        _ = try await exporter.export(plan: plan, fileURL: file)
        let metadata = try #require(try await exporter.metadata(fileURL: file))
        #expect(metadata.optimization?.heightfield == field)
        #expect(metadata.captureIdentity == identity && metadata.voxelCount == nil && metadata.buildingBoxCount == nil)
        let result = try await EarthUSDZExportReader().read(fileURL: file)
        let material = try #require(result.materials.first)
        if field.wireframe != nil
        {
            #expect(metadata.formatVersion == (field.smoothing == nil ? 10 : 13) && metadata.heightfieldWireNodeCount == 17 * 9)
            #expect(result.triangleCount == 12 * (17 * 9) + 4 * (16 * 9 + 17 * 8))
            #expect(!material.isUnlit && material.baseColorTexture == nil && !metadata.options.includeTextureCoordinates)
            #expect(simd_distance(material.baseColor, SIMD4(0, 0.21586, 1, 1)) < 0.001)
            var invalid = metadata
            invalid.heightfieldWireNodeCount = 1
            #expect(throws: EarthUSDZExportError.self) { try invalid.validate() }
            continue
        }
        if field.terraceStepMeters != nil
        {
            #expect(metadata.formatVersion == (field.smoothing == nil ? 12 : 13) && metadata.heightfieldTerraceLayerCount == 1)
            var invalid = metadata
            invalid.heightfieldTerraceLayerCount = nil
            #expect(throws: EarthUSDZExportError.self) { try invalid.validate() }
        }
        else
        {
            #expect(metadata.formatVersion == (field.texture == nil ? 8 : 9) && metadata.heightfieldWireNodeCount == nil)
            #expect(result.triangleCount == 2 * (128 / field.spacing.rawValue) * (64 / field.spacing.rawValue))
        }
        #expect(!material.isUnlit && (material.baseColorTexture != nil) == (field.solidSRGB == nil))
        if field.texture != nil
        {
            let texture = try #require(material.baseColorTexture)
            #expect(texture.width == 256 && texture.height == 128)
            for vertex in try #require(result.meshes.first).vertices
            {
                let expected = SIMD2(vertex.position.x / 128, vertex.position.z / 64) + 0.5
                #expect(simd_distance(vertex.textureCoordinate, expected) < 1e-5)
            }
        }
        if field.solidSRGB != nil { #expect(simd_distance(material.baseColor, SIMD4(0, 0.21586, 1, 1)) < 0.001) }
    }
}

@Test(arguments: [true, false])
func heightfieldProjectsHighestVisibleTextureAcrossRotatedParts(extend: Bool) throws
{
    let parent = try preparationParent()
    defer { try? FileManager.default.removeItem(at: parent) }
    let request = try EarthDownloadRequest(center: .init(latitude: 0, longitude: 0), widthMeters: 19, depthMeters: 9, rotationDegrees: 90)
    let sampler = try EarthBuildingBoxes(request: request)
    let street = surface(-5 ... 5, -10 ... 10, height: -18)
    try sampler.consume(street)
    let roof = surface(0 ... 4, -8 ... 0, height: 150)
    try sampler.consume(roof)
    let vertices = roof.vertices.map
    { v in
        EarthVertex(position: v.position, normal: v.normal, textureCoordinate: SIMD2((v.position.z + 8) / 8, 0.5), color: v.color)
    }
    let mesh = EarthMesh(id: 1, name: "Roof", vertices: vertices, triangleIndices: roof.triangleIndices, materialIndex: 0)
    let png = try EarthTextureRaster.png(pixels: Data([255, 0, 0, 255, 0, 255, 0, 255]), outputWidth: 2, outputHeight: 1)
    let image = EarthTexture(encodedImage: png, mimeType: "image/png", width: 2, height: 1, wrapS: .clampToEdge, wrapT: .clampToEdge, usesNearestMagnification: true, usesNearestMinification: true, mipmapFilter: .none)
    let painted = EarthMaterial(name: "Roof", baseColor: SIMD4(repeating: 1), baseColorTexture: image, metallic: 0, roughness: 1, isUnlit: true, isDoubleSided: false, alphaMode: .opaque, alphaCutoff: 0.5)
    let blue = EarthMaterial(name: "Street", baseColor: SIMD4(0, 0, 1, 1), baseColorTexture: nil, metallic: 0, roughness: 1, isUnlit: true, isDoubleSided: false, alphaMode: .opaque, alphaCutoff: 0.5)
    let invisible = EarthMaterial(name: "Cutout", baseColor: .zero, baseColorTexture: nil, metallic: 0, roughness: 1, isUnlit: true, isDoubleSided: false, alphaMode: .mask, alphaCutoff: 0.5)
    var settings = EarthHeightfieldSettings(spacing: .four, heightPercent: 0, texture: .init(longEdge: 256, extendNearest: extend))
    let field = try sampler.heightfield(settings)
    let bake = try #require(field.makeBake(staging: parent))
    try bake.consume(mesh, material: painted)
    try bake.consume(surface(-5 ... 5, -10 ... 0, height: -18), material: blue)
    try bake.consume(surface(-5 ... 5, -10 ... 10, height: 180), material: invisible)
    let texture = try #require(try field.material(bake: bake).baseColorTexture)
    let pixels = try texture.decodedRGBA8()
    func pixel(_ x: Int, _ y: Int) -> [UInt8]
    {
        let i = 4 * (y * texture.width + x)
        return Array(pixels[i ..< i + 4])
    }
    // North is left, east is top. The texture spans 16 by 8 m of complete intervals.
    #expect(pixel(12, 8) == [255, 0, 0, 255])
    #expect(pixel(68, 8) == [0, 255, 0, 255])
    #expect(pixel(12, 70) == [0, 0, 255, 255])
    #expect(pixel(192, 8) == (extend ? [0, 255, 0, 255] : [215, 219, 223, 255]))
    settings.heightPercent = 150
    let raised = try sampler.heightfield(settings)
    let flatMesh = try field.mesh(), raisedMesh = try raised.mesh()
    #expect(raisedMesh.vertices.map(\.textureCoordinate) == flatMesh.vertices.map(\.textureCoordinate))
    for v in flatMesh.vertices
    {
        let expected = SIMD2(v.position.z / 16, -v.position.x / 8) + 0.5
        #expect(simd_distance(v.textureCoordinate, expected) < 1e-5)
    }
    let empty = try #require(raised.makeBake(staging: parent))
    #expect(throws: EarthUSDZExportError.self) { try raised.material(bake: empty) }
    #expect(throws: EarthUSDZExportError.self) { try EarthHeightfieldSettings(solidSRGB: 0, texture: .init()).validate() }
    #expect(throws: EarthUSDZExportError.self) { try EarthHeightfieldSettings(texture: .init(longEdge: -1)).validate() }
}

@Test(arguments: [5, 50, 200])
func heightfieldWiresJoinOnceAndKeepCellCentersAndGapsOpen(width: Int) throws
{
    // Two strips of 2 and 4 complete cells, separated by one missing column.
    let request = try EarthDownloadRequest(center: .init(latitude: 0, longitude: 0), widthMeters: 32, depthMeters: 4, rotationDegrees: 30)
    let sampler = try EarthBuildingBoxes(request: request)
    let angle = Float.pi / 6
    for x: ClosedRange<Float> in [-16 ... -8, 0 ... 16]
    { try sampler.consume(surface(x, -2 ... 2, height: -5, angle: angle)) }
    try sampler.consume(surface(-14 ... -10, -2 ... 2, height: 15, angle: angle))
    let grid = try sampler.heightfield(.init(spacing: .four, heightPercent: 150, wireframe: .init(widthCentimeters: width)))
    let mesh = try grid.mesh()
    #expect(grid.wireNodeCount == 16)
    #expect(try grid.estimate().vertexCount == mesh.vertices.count)
    #expect(try grid.estimate().indexCount == mesh.triangleIndices.count)
    let radius = Float(width) / 200
    #expect(mesh.vertices.map(\.position.y).min() == -5 - radius)
    #expect(mesh.vertices.map(\.position.y).max() == 25 + radius)
    let east = SIMD3(cos(angle), Float(0), sin(angle))
    let south = SIMD3(-east.z, Float(0), east.x)
    var edges: [[SIMD3<Float>]: Int] = [:]
    var volume: Double = 0
    for i in stride(from: 0, to: mesh.triangleIndices.count, by: 3)
    {
        let vertices = mesh.triangleIndices[i ..< i + 3].map { mesh.vertices[Int($0)] }
        let points = vertices.map(\.position)
        let cross = simd_cross(points[1] - points[0], points[2] - points[0])
        #expect(simd_dot(simd_normalize(cross), vertices[0].normal) > 0.999)
        volume += Double(simd_dot(points[0], cross)) / 6
        for j in 0 ..< 3 { edges[[points[j], points[(j + 1) % 3]], default: 0] += 1 }
        let x = points.map { simd_dot($0, east) }, z = points.map { simd_dot($0, south) }
        #expect(x.allSatisfy { $0 < -6 } || x.allSatisfy { $0 > -2 })
        // Each triangle must fit entirely inside a row or column band.
        let center = (x[0] / 4).rounded() * 4
        #expect(x.allSatisfy { abs($0 - center) <= radius + 0.0001 } || z.allSatisfy { abs($0 - 2) <= radius + 0.0001 } || z.allSatisfy { abs($0 + 2) <= radius + 0.0001 })
    }
    #expect(edges.allSatisfy { pair, count in count == 1 && edges[Array(pair.reversed())] == 1 })
    let w = Double(width) / 100
    // 16 cubic joints plus 20 distinct runs with a vertical cross section.
    #expect(abs(volume - (16 * w + 20 * (4 - w)) * w * w) < 0.002)
    #expect(throws: EarthUSDZExportError.self) { try EarthHeightfieldSettings(texture: .init(), wireframe: .init()).validate() }
    #expect(throws: EarthUSDZExportError.self) { try EarthHeightfieldSettings(solidSRGB: 0, wireframe: .init()).validate() }
    #expect(throws: EarthUSDZExportError.self) { try EarthHeightfieldSettings(wireframe: .init(widthCentimeters: 201)).validate() }
}

@Test func heightfieldContoursJoinLoopsAndPreserveOutlinesWhenFlattened() throws
{
    // Four sloping triangles form a pyramid spanning negative and positive elevations.
    let p: [SIMD3<Float>] = [SIMD3(-6, -15, -6), SIMD3(6, -15, -6), SIMD3(6, -15, 6), SIMD3(-6, -15, 6), SIMD3(0, 15, 0)]
    let indices: [UInt32] = [0, 4, 1, 1, 4, 2, 2, 4, 3, 3, 4, 0]
    func trace(_ percent: Int) throws -> EarthHeightfieldContours
    {
        try EarthHeightfieldContours(positions: p, indices: indices, minimum: -15, heightPercent: percent, style: .init(intervalMeters: 10, line: .init(widthCentimeters: 50)))
    }
    let contours = try trace(100)
    let mesh = try contours.mesh(), flat = try trace(0).mesh()
    #expect(contours.count == 12)
    #expect(mesh.triangleIndices.count == 12 * 8 * 3)
    #expect(try contours.estimate().vertexCount == mesh.vertices.count)
    #expect(try contours.estimate().indexCount == mesh.triangleIndices.count)
    #expect(Set(mesh.vertices.map(\.position.y)) == [-10.25, -9.75, -0.25, 0.25, 9.75, 10.25])
    #expect(Set(flat.vertices.map(\.position.y)) == [-15.25, -14.75])
    #expect(mesh.triangleIndices == flat.triangleIndices)
    for (a, b) in zip(mesh.vertices, flat.vertices)
    {
        #expect(a.position.x == b.position.x && a.position.z == b.position.z)
        let half = a.position.y < -5 ? Float(5) : a.position.y > 5 ? 1 : 3
        #expect(abs(abs(abs(a.position.x) - half) - 0.25) < 0.0001)
    }
    var edges: [[SIMD3<Float>]: Int] = [:]
    for i in stride(from: 0, to: mesh.triangleIndices.count, by: 3)
    {
        let vertices = mesh.triangleIndices[i ..< i + 3].map { mesh.vertices[Int($0)] }
        let points = vertices.map(\.position)
        let cross = simd_cross(points[1] - points[0], points[2] - points[0])
        #expect(simd_dot(simd_normalize(cross), vertices[0].normal) > 0.999)
        for j in 0 ..< 3 { edges[[points[j], points[(j + 1) % 3]], default: 0] += 1 }
    }
    #expect(edges.allSatisfy { pair, count in count == 1 && edges[Array(pair.reversed())] == 1 })
}

@Test func heightfieldContoursCapOpenRunsAndDeduplicateRidges() throws
{
    let ridge: [SIMD3<Float>] = [SIMD3(0, 10, 0), SIMD3(8, 10, 0), SIMD3(4, 4, -4), SIMD3(4, 3, 4)]
    let lines = try EarthHeightfieldContours(positions: ridge, indices: [0, 1, 2, 1, 0, 3], minimum: 3, heightPercent: 150, style: .init())
    #expect(lines.count == 1)
    let beam = try lines.mesh()
    #expect(beam.triangleIndices.count == 36)
    #expect(Set(beam.vertices.map(\.position.y)) == [13.375, 13.625])
    let request = try EarthDownloadRequest(center: .init(latitude: 0, longitude: 0), widthMeters: 32, depthMeters: 8, rotationDegrees: 30)
    let sampler = try EarthBuildingBoxes(request: request)
    let angle = Float.pi / 6
    try sampler.consume(surface(-16 ... -6, -4 ... 4, height: -5, angle: angle))
    try sampler.consume(surface(6 ... 16, -4 ... 4, height: 15, angle: angle))
    let style = EarthHeightfieldSettings(spacing: .four, contours: .init())
    // The two flat patches straddle zero, but there is no slope connecting them.
    #expect(throws: EarthUSDZExportError.self) { try sampler.heightfield(style) }
    try sampler.consume(surface(10 ... 16, -4 ... 4, height: 25, angle: angle))
    let mesh = try sampler.heightfield(style).mesh()
    let east = SIMD3(cos(angle), Float(0), sin(angle))
    #expect(mesh.vertices.allSatisfy { abs(simd_dot($0.position, east) - 10) <= 0.126 })
    #expect(throws: EarthUSDZExportError.self) { try EarthHeightfieldSettings(contours: .init(intervalMeters: 0)).validate() }
    #expect(throws: EarthUSDZExportError.self) { try EarthHeightfieldSettings(wireframe: .init(), contours: .init()).validate() }
    #expect(throws: EarthUSDZExportError.self) { try EarthHeightfieldSettings(contours: .init(line: .init(sRGB: 0xFFFFFFF))).validate() }
}

@Test(arguments: [false, true])
func heightfieldContoursSampleWallAtOriginalLevelsAndKeepGapsLocal(extend: Bool) throws
{
    let vertices = [SIMD3<Float>(0, 5, -1), SIMD3(0, 25, -1), SIMD3(0, 25, 0), SIMD3(0, 5, 0)].map
    {
        EarthVertex(position: $0, normal: SIMD3(1, 0, 0), textureCoordinate: SIMD2(($0.y - 5) / 20, 0.5), color: SIMD4(repeating: 1))
    }
    let wall = EarthMesh(id: 0, name: "Wall", vertices: vertices, triangleIndices: [0, 1, 2, 0, 2, 3], materialIndex: 0)
    let png = try EarthTextureRaster.png(pixels: Data([255, 0, 0, 255, 0, 255, 0, 255]), outputWidth: 2, outputHeight: 1)
    let image = EarthTexture(encodedImage: png, mimeType: "image/png", width: 2, height: 1, wrapS: .clampToEdge, wrapT: .clampToEdge, usesNearestMagnification: false, usesNearestMinification: false, mipmapFilter: .none)
    let paint = EarthMaterial(name: "Wall", baseColor: SIMD4(repeating: 1), baseColorTexture: image, metallic: 0, roughness: 1, isUnlit: true, isDoubleSided: false, alphaMode: .opaque, alphaCutoff: 0.5)
    let style = EarthHeightfieldSettings.Contours(line: .init(sRGB: 0x0000FF), surfaceColors: .init(extendNearest: extend))
    let positions: [SIMD3<Float>] = [SIMD3(0, 0, 0), SIMD3(0, 20, 0), SIMD3(0, 20, 10), SIMD3(0, 0, 11), SIMD3(0, 20, 11), SIMD3(0, 20, 12)]
    let red: [UInt8] = [255, 0, 0, 255], green: [UInt8] = [0, 255, 0, 255], blue: [UInt8] = [0, 0, 255, 255]
    for scale in [0, 100]
    {
        let lines = try EarthHeightfieldContours(positions: positions, indices: [0, 1, 2, 3, 4, 5], minimum: 0, heightPercent: scale, style: style)
        let sampler = try #require(try lines.sampler(spacing: 4, style: style))
        try sampler.consume(wall, material: paint)
        try sampler.finish()
        let texture = try #require(try sampler.material(layer: 0).baseColorTexture)
        let pixels = try texture.decodedRGBA8()
        let mesh = try lines.mesh()
        for v in mesh.vertices
        {
            let pixel = Int(v.textureCoordinate.x * Float(texture.width))
            let color = Array(pixels[(pixel * 4) ..< (pixel * 4 + 4)])
            let covered = v.position.z < 1 || (extend && v.position.z < 10.5)
            let expected = pixel < 2 ? red : green
            #expect(color == (covered ? expected : blue))
        }
    }
}

@Test func heightfieldContoursReopenAndChargeActualGeometry() async throws
{
    let parent = try preparationParent()
    defer { try? FileManager.default.removeItem(at: parent) }
    let request = try EarthDownloadRequest(center: .init(latitude: 0, longitude: 0), widthMeters: 64, depthMeters: 64)
    let transform = simd_double4x4(columns: (SIMD4(0, 1, 0, 0), SIMD4(0, 0, 1, 0), SIMD4(1, 0, 0, 0), SIMD4(6378137, 0, 0, 1)))
    let raw = try preparationArchive(parent: parent, count: 1, sourceOverride: roofGridGLB(count: 0, courtyard: true), transformOverride: transform, requestOverride: request)
    let profile = try EarthPreparationProfile()
    let collection = try await EarthModelPreparer().prepare(archive: raw, directoryURL: parent.appendingPathComponent("prepared"), profile: profile)
    let identity = try EarthCaptureIdentity(locationName: "Relief", request: raw.request, detailName: "Standard")
    let exporter = EarthUSDZExporter()
    let field = EarthHeightfieldSettings(spacing: .four, heightPercent: 50, contours: .init(intervalMeters: 5, line: .init(widthCentimeters: 75, sRGB: 0x0080FF)))
    let tooSmall = try EarthPreparationProfile(maximumVerticesPerModel: 289)
    let small = try await exporter.preflight(collection: collection, destination: tooSmall, options: field.options, optimization: .init(heightfield: field), identity: identity)
    #expect(!small.canExport)
    let plan = try await exporter.preflight(collection: collection, destination: profile, options: field.options, optimization: .init(heightfield: field), identity: identity)
    let file = parent.appendingPathComponent("contours.usdz")
    let result = try await exporter.export(plan: plan, fileURL: file)
    var metadata = try #require(try await exporter.metadata(fileURL: file))
    #expect(metadata.formatVersion == 11 && metadata.optimization?.heightfield == field)
    #expect(metadata.heightfieldContourSegmentCount != nil && metadata.heightfieldWireNodeCount == nil)
    #expect(!metadata.options.includeTextures && !metadata.options.includeTextureCoordinates)
    let capture = try await EarthUSDZExportReader().read(fileURL: file)
    #expect(capture.identity == identity && capture.triangleCount == result.triangleCount)
    let material = try #require(capture.materials.first)
    #expect(!material.isUnlit && material.baseColorTexture == nil)
    #expect(simd_distance(material.baseColor, SIMD4(0, 0.21586, 1, 1)) < 0.001)
    metadata.heightfieldContourSegmentCount = 1
    #expect(throws: EarthUSDZExportError.self) { try metadata.validate() }

    var sampled = field
    sampled.contours?.surfaceColors = .init()
    sampled.smoothing = .light
    let colored = try await exporter.preflight(collection: collection, destination: profile, options: sampled.options, optimization: .init(heightfield: sampled), identity: identity)
    let newFile = parent.appendingPathComponent("sampled.usdz")
    _ = try await exporter.export(plan: colored, fileURL: newFile)
    let info = try #require(try await exporter.metadata(fileURL: newFile))
    #expect(info.formatVersion == 15 && info.optimization?.heightfield == sampled)
    #expect(info.options.includeTextures && info.options.includeTextureCoordinates)
    let opened = try await EarthUSDZExportReader().read(fileURL: newFile)
    let lit = try #require(opened.materials.first)
    #expect(!lit.isUnlit && lit.baseColor == SIMD4(repeating: 1) && lit.baseColorTexture?.width == 256)
}

@Test func heightfieldContoursKeepWindingAtTightBends() throws
{
    // One turn is shorter than the width of the beam, making one lid concave.
    let p: [SIMD3<Float>] = [SIMD3(0, 10, 0), SIMD3(0.1, 10, 0), SIMD3(0.1, 10, -2), SIMD3(-1, 8, -3)]
    let style = EarthHeightfieldSettings.Contours(line: .init(widthCentimeters: 100))
    let lines = try EarthHeightfieldContours(positions: p, indices: [0, 1, 3, 1, 2, 3], minimum: 8, heightPercent: 100, style: style)
    let mesh = try lines.mesh()
    #expect(lines.count == 2 && mesh.triangleIndices.count == 60)
    for i in stride(from: 0, to: mesh.triangleIndices.count, by: 3)
    {
        let v = mesh.triangleIndices[i ..< i + 3].map { mesh.vertices[Int($0)] }
        let n = simd_cross(v[1].position - v[0].position, v[2].position - v[0].position)
        #expect(simd_dot(n, v[0].normal) > 0)
    }
}

@Test func heightfieldTerracesPreserveRotatedCoverageAndVerticalRisers() throws
{
    let request = try EarthDownloadRequest(center: .init(latitude: 0, longitude: 0), widthMeters: 32, depthMeters: 4, rotationDegrees: 30)
    let sampler = try EarthBuildingBoxes(request: request)
    let angle = Float.pi / 6
    for x: ClosedRange<Float> in [-16 ... -8, 0 ... 16]
    { try sampler.consume(surface(x, -2 ... 2, height: -5, angle: angle)) }
    try sampler.consume(surface(-14 ... -10, -2 ... 2, height: 15, angle: angle))
    let east = SIMD3(cos(angle), Float(0), sin(angle))
    let south = SIMD3(-east.z, Float(0), east.x)
    let field = try sampler.heightfield(.init(spacing: .four, heightPercent: 150, texture: .init(longEdge: 256), terraceStepMeters: 10))
    let mesh = try field.mesh()
    let estimate = try field.estimate()
    #expect(estimate.vertexCount == mesh.vertices.count && estimate.indexCount == mesh.triangleIndices.count)
    #expect(estimate.decodedTextureBytes == 256 * 32 * 4)
    #expect(Set(mesh.vertices.map(\.position.y)) == [-5, 10, 25])
    var horizontal: Float = 0, vertical: Float = 0
    for i in stride(from: 0, to: mesh.triangleIndices.count, by: 3)
    {
        let vertices = mesh.triangleIndices[i ..< i + 3].map { mesh.vertices[Int($0)] }
        let points = vertices.map(\.position)
        let cross = simd_cross(points[1] - points[0], points[2] - points[0])
        let normal = vertices[0].normal
        #expect(simd_dot(simd_normalize(cross), normal) > 0.999)
        let x = points.map { simd_dot($0, east) }
        #expect(x.allSatisfy { $0 < -6 } || x.allSatisfy { $0 > -2 })
        if normal.y == 1 { horizontal += simd_length(cross) / 2 }
        else
        {
            #expect(normal.y == 0 && simd_dot(normal, east) * (x[0] + 12) > 0)
            vertical += simd_length(cross) / 2
        }
        for v in vertices
        {
            let uv = SIMD2(simd_dot(v.position, east) / 32, simd_dot(v.position, south) / 4) + 0.5
            #expect(simd_distance(v.textureCoordinate, uv) < 0.00001)
        }
    }
    #expect(abs(horizontal - 24 * 4) < 0.001)
    #expect(abs(vertical - 2 * 30 * 4) < 0.001)
    let flat = try sampler.heightfield(.init(spacing: .four, heightPercent: 0, terraceStepMeters: 10)).mesh()
    #expect(flat.vertices.allSatisfy { $0.position.y == -5 && $0.normal.y == 1 })
    #expect(Set(flat.vertices.map(\.textureCoordinate)).count == 3)
    #expect(flat.vertices.map(\.position) == mesh.vertices.filter { $0.normal.y == 1 }.map { SIMD3($0.position.x, -5, $0.position.z) })
}

@Test func heightfieldTerracesHandleLevelEdgesAndRejectConflictingStyles() throws
{
    // The shared edge is exactly on the half-step cut. A plateau requires
    // one riser, while a ridge or open boundary requires none.
    func cut(_ far: Float, neighbor: Bool = true) throws -> EarthMesh
    {
        let points: [SIMD3<Float>] = [SIMD3(0, 5, 0), SIMD3(0, 5, 4), SIMD3(4, 0, 0), SIMD3(-4, far, 0)]
        return try EarthHeightfieldTerraces(
            positions: points,
            indices: neighbor ? [0, 1, 2, 1, 0, 3] : [0, 1, 2],
            coordinates: [],
            minimum: 0,
            maximum: 10,
            step: 10,
            heightPercent: 100
        ).mesh(layer: 0)
    }
    #expect(try cut(5).vertices.filter { $0.normal.x == 1 }.count == 4)
    #expect(try cut(10).triangleIndices.count == 12)
    #expect(try cut(0).triangleIndices.count == 6)
    #expect(try cut(0, neighbor: false).triangleIndices.count == 3)
    #expect(throws: EarthUSDZExportError.self) { try EarthHeightfieldSettings(terraceStepMeters: 0).validate() }
    #expect(throws: EarthUSDZExportError.self) { try EarthHeightfieldSettings(contours: .init(), terraceStepMeters: 5).validate() }
    #expect(throws: EarthUSDZExportError.self) { try EarthHeightfieldSettings(wireframe: .init(), terraceStepMeters: 10).validate() }
}

@Test func heightfieldSmoothingKeepsHolesAndProjectionOnRotatedStrips() throws
{
    let request = try EarthDownloadRequest(center: .init(latitude: 0, longitude: 0), widthMeters: 32, depthMeters: 4, rotationDegrees: 30)
    let sampler = try EarthBuildingBoxes(request: request)
    let angle = Float.pi / 6
    // A thin ridge on a low strip, then one missing column and a high, flat strip.
    try sampler.consume(surface(-16 ... -8, -2 ... 2, height: -5, angle: angle))
    try sampler.consume(surface(-14 ... -10, -2 ... 2, height: 15, angle: angle))
    try sampler.consume(surface(0 ... 16, -2 ... 2, height: 80, angle: angle))
    let east = SIMD3(cos(angle), Float(0), sin(angle))
    var settings = EarthHeightfieldSettings(spacing: .four, texture: .init(longEdge: 256))
    let original = try sampler.heightfield(settings).mesh()
    let left = original.vertices.indices.filter { simd_dot(original.vertices[$0].position, east) < -6 }
    #expect(left.count == 6 && original.vertices.count == 16)
    var peak: Float = 15
    for strength in [EarthHeightfieldSettings.Smoothing.light, .medium, .strong]
    {
        settings.smoothing = strength
        let mesh = try sampler.heightfield(settings).mesh()
        #expect(mesh.triangleIndices == original.triangleIndices)
        #expect(mesh.vertices.map(\.textureCoordinate) == original.vertices.map(\.textureCoordinate))
        let heights = left.map { mesh.vertices[$0].position.y }
        let maximum = try #require(heights.max())
        #expect(maximum < peak && maximum > 0)
        #expect(abs(heights.reduce(0, +) - 10) < 0.0001)
        peak = maximum
        for (vertex, baseline) in zip(mesh.vertices, original.vertices)
        {
            #expect(vertex.position.x == baseline.position.x && vertex.position.z == baseline.position.z)
            #expect(vertex.normal.y > 0 && abs(simd_length(vertex.normal) - 1) < 0.00001)
            if baseline.position.y == 80 { #expect(vertex.position.y == 80) }
        }
    }
    let flat = try sampler.heightfield(.init(spacing: .four, heightPercent: 0, smoothing: .medium)).mesh()
    let raised = try sampler.heightfield(.init(spacing: .four, heightPercent: 150, smoothing: .medium)).mesh()
    #expect(flat.vertices.allSatisfy { $0.position.y == -5 && $0.normal.y > 0.999 })
    #expect(raised.vertices.map(\.textureCoordinate) == flat.vertices.map(\.textureCoordinate))
    #expect(raised.vertices.map(\.position.y).max() == 122.5)
    #expect(try sampler.heightfield(.init(spacing: .four, contours: .init(intervalMeters: 10))).contourSegmentCount != nil)
    // Once the low ridge is smoothed below 10 m, neither strip reaches a crossing.
    let filtered = EarthHeightfieldSettings(spacing: .four, contours: .init(intervalMeters: 10), smoothing: .strong)
    #expect(throws: EarthUSDZExportError.self) { try sampler.heightfield(filtered) }
}

@Test func pointCloudClipsRotatedWallsHonorsMasksAndKeepsCentersOnSurface() throws
{
    let request = try EarthDownloadRequest(center: .init(latitude: 0, longitude: 0), widthMeters: 5, depthMeters: 1, rotationDegrees: 90)
    let vertices = [SIMD3<Float>(0.25, -2, -4), SIMD3(0.25, 2, -4), SIMD3(0.25, 2, 4), SIMD3(0.25, -2, 4)].map
    {
        EarthVertex(position: $0, normal: SIMD3(1, 0, 0), textureCoordinate: .zero, color: SIMD4(1, 0, 0, 1))
    }
    let wall = EarthMesh(id: 0, name: "Wall", vertices: vertices, triangleIndices: [0, 1, 2, 0, 2, 3], materialIndex: 0)
    let mask = EarthMaterial(name: "Cutout", baseColor: .zero, baseColorTexture: nil, metallic: 0, roughness: 1, isUnlit: false, isDoubleSided: false, alphaMode: .mask, alphaCutoff: 0.5)
    for shape in EarthPointCloudSettings.Shape.allCases
    {
        let cloud = try EarthPointCloud(request: request, settings: .init(spacing: .two, sizeCentimeters: 50, shape: shape))
        try cloud.consume(wall, material: mask)
        #expect(throws: EarthUSDZExportError.self) { try cloud.finish() }
        try cloud.consume(wall, material: EarthBuildingBoxes.material)
        let original = try cloud.finish()
        try cloud.consume(wall, material: EarthBuildingBoxes.material)
        let result = try cloud.finish()
        #expect(result.points.count == 6)
        #expect(result.points.map(\.center) == original.points.map(\.center))
        #expect(result.points.allSatisfy { abs($0.center.x - 0.25) < 0.0001 && abs($0.center.z) < 2.5 })
        let (mesh, material) = try result.layer(0)
        let pixels = try #require(try material.baseColorTexture?.decodedRGBA8())
        #expect(pixels[0] > 150 && pixels[1] == 0 && pixels[2] == 0)
        for i in stride(from: 0, to: mesh.triangleIndices.count, by: 3)
        {
            let p = mesh.triangleIndices[i ... i + 2].map { mesh.vertices[Int($0)] }
            let n = simd_cross(p[1].position - p[0].position, p[2].position - p[0].position)
            let center = result.points[i / 3 / shape.triangles].center
            #expect(simd_dot(n, p[0].normal) > 0 && simd_dot(n, p[0].position - center) > 0)
        }
    }
}

@Test func pointCloudRoundTripsAndRejectsInconsistentCounts() async throws
{
    let parent = try preparationParent()
    defer { try? FileManager.default.removeItem(at: parent) }
    let request = try EarthDownloadRequest(center: .init(latitude: 0, longitude: 0), widthMeters: 2048, depthMeters: 2048)
    let transform = simd_double4x4(columns: (SIMD4(0, 1, 0, 0), SIMD4(0, 0, 1, 0), SIMD4(1, 0, 0, 0), SIMD4(6378137, 0, 0, 1)))
    let raw = try preparationArchive(parent: parent, count: 1, sourceOverride: roofGridGLB(count: 3), transformOverride: transform, requestOverride: request)
    let profile = try EarthPreparationProfile()
    let collection = try await EarthModelPreparer().prepare(archive: raw, directoryURL: parent.appendingPathComponent("prepared"), profile: profile)
    let identity = try EarthCaptureIdentity(locationName: "Grid", request: raw.request, detailName: "Standard")
    let exporter = EarthUSDZExporter()
    var counts = Set<Int>()
    for shape in EarthPointCloudSettings.Shape.allCases
    {
        let cloud = EarthPointCloudSettings(spacing: .four, sizeCentimeters: 50, shape: shape, solidSRGB: shape == .cube ? 0x0080FF : nil)
        let plan = try await exporter.preflight(collection: collection, destination: profile, options: cloud.options, optimization: .init(pointCloud: cloud), identity: identity)
        let file = parent.appendingPathComponent(shape.rawValue + ".usdz")
        _ = try await exporter.export(plan: plan, fileURL: file)
        let metadata = try #require(try await exporter.metadata(fileURL: file))
        let count = try #require(metadata.pointCount)
        #expect(metadata.optimization?.pointCloud == cloud && count == plan.pointCount && metadata.formatVersion == 14)
        let reopened = try await EarthUSDZExportReader().read(fileURL: file)
        #expect(reopened.identity == identity && reopened.triangleCount == count * shape.triangles)
        #expect(reopened.materials.allSatisfy { !$0.isUnlit && ($0.baseColorTexture != nil) == (cloud.solidSRGB == nil) })
        counts.insert(count)
        var invalid = metadata
        invalid.pointCount = Int.max
        #expect(throws: EarthUSDZExportError.self) { try invalid.validate() }
    }
    #expect(counts.count == 1)
    #expect(throws: EarthUSDZExportError.self) { try EarthPointCloudSettings(sizeCentimeters: 0).validate() }
    #expect(throws: EarthUSDZExportError.self) { try EarthPointCloudSettings(solidSRGB: 0x01000000).validate() }
}

@Test func compactGeneratedUSDZPreservesOrderedCornersAndRejectsUnsupportedStyles() async throws
{
    let parent = try preparationParent()
    defer { try? FileManager.default.removeItem(at: parent) }
    let request = try EarthDownloadRequest(center: .init(latitude: 0, longitude: 0), widthMeters: 64, depthMeters: 64)
    let transform = simd_double4x4(columns: (SIMD4(0, 1, 0, 0), SIMD4(0, 0, 1, 0), SIMD4(1, 0, 0, 0), SIMD4(6378137, 0, 0, 1)))
    let raw = try preparationArchive(parent: parent, count: 1, sourceOverride: roofGridGLB(count: 0, courtyard: true), transformOverride: transform, requestOverride: request)
    let destination = try EarthPreparationProfile()
    let collection = try await EarthModelPreparer().prepare(archive: raw, directoryURL: parent.appendingPathComponent("prepared"), profile: destination)
    let identity = try EarthCaptureIdentity(locationName: "Courtyard", request: raw.request, detailName: "Standard")
    let exporter = EarthUSDZExporter()
    let cases: [(EarthUSDZOptimizationProfile, EarthUSDZBuildingSettings?)] = [
        (.init(heightfield: .init(spacing: .four, texture: .init(longEdge: 256), terraceStepMeters: 5, smoothing: .light)), nil),
        (.init(heightfield: .init(spacing: .four, solidSRGB: 0xFAB123, terraceStepMeters: 50)), nil),
        (.init(heightfield: .init(spacing: .four, contours: .init(intervalMeters: 5))), nil),
        (.init(voxelGrid: .init(size: .two, appearance: .solid(sRGB: 0x0080FF))), nil),
        (.buildingBoxes, .init(wireframe: .init())),
        (.steppedBuildings, .init(spatialBatches: true, ground: .textured(longEdge: 256, extendNearest: true), wireframe: .init())),
    ]
    for (i, pair) in cases.enumerated()
    {
        let (style, buildings) = pair
        let options = try #require(style.heightfield?.options ?? style.voxelGrid?.options ?? style.buildingOptions)
        func deliver(_ compact: Bool) async throws -> (EarthUSDZExportMetadata, EarthCapture)
        {
            let plan = try await exporter.preflight(collection: collection, destination: destination, options: options, optimization: style, identity: identity, buildingSettings: buildings, compactGeometry: compact)
            let file = parent.appendingPathComponent("surface-\(i)-\(compact).usdz")
            let result = try await exporter.export(plan: plan, fileURL: file)
            let info = try #require(try await exporter.metadata(fileURL: file))
            #expect(info.compactGeometry == compact && result.compactGeometry == compact && (info.formatVersion == 16) == compact)
            #expect(info.optimization == style && info.captureIdentity == identity && info.buildingSettings == buildings)
            return try await (info, EarthUSDZExportReader().read(fileURL: file))
        }
        let (original, a) = try await deliver(false)
        let (compact, b) = try await deliver(true)
        #expect(compact.unsharedVertexCount == original.vertexCount && compact.vertexCount < original.vertexCount)
        #expect(compact.triangleCount == original.triangleCount && compact.sourceVertexCount == original.sourceVertexCount)
        #expect(compact.voxelCount == original.voxelCount && compact.heightfieldContourSegmentCount == original.heightfieldContourSegmentCount)
        #expect(compact.wireframeBoxes == original.wireframeBoxes && compact.buildingBoxCount == original.buildingBoxCount)
        #expect(compact.buildingBatches?.map { $0.map(\.box) } == original.buildingBatches?.map { $0.map(\.box) })
        #expect(b.attributions == a.attributions && b.identity == a.identity && b.geographicOrigin == a.geographicOrigin)
        try #require(a.meshes.count == b.meshes.count)
        for (left, right) in zip(a.meshes, b.meshes)
        {
            let first = a.materials[left.materialIndex], second = b.materials[right.materialIndex]
            #expect(first.baseColor == second.baseColor && first.baseColorTexture?.encodedImage == second.baseColorTexture?.encodedImage)
            #expect(left.name == right.name && left.triangleIndices.count == right.triangleIndices.count)
            let unchanged = zip(left.triangleIndices, right.triangleIndices).allSatisfy
            { u, v in
                let x = left.vertices[Int(u)], y = right.vertices[Int(v)]
                return x.position == y.position && x.normal == y.normal && x.textureCoordinate == y.textureCoordinate
            }
            #expect(unchanged)
        }
        var invalid = compact
        invalid.unsharedVertexCount = nil
        #expect(throws: EarthUSDZExportError.self) { try invalid.validate() }
        invalid.unsharedVertexCount = compact.vertexCount - 1
        #expect(throws: EarthUSDZExportError.self) { try invalid.validate() }
    }
    let excluded: [EarthUSDZOptimizationProfile] = [
        .init(heightfield: .init()), .init(heightfield: .init(wireframe: .init())),
        .init(heightfield: .init(contours: .init(surfaceColors: .init()))),
        .init(voxelGrid: .init()), .init(voxelGrid: .init(appearance: .clay)),
        .init(pointCloud: .init()), .buildingBoxes, .extrudedFootprints, try .init(),
    ]
    for style in excluded
    {
        let options = style.heightfield?.options ?? style.voxelGrid?.options ?? style.pointCloud?.options ?? style.buildingOptions ?? .full
        await #expect(throws: EarthUSDZExportError.invalidOptions)
        { _ = try await exporter.preflight(collection: collection, destination: destination, options: options, optimization: style, identity: identity, compactGeometry: true) }
    }
}
