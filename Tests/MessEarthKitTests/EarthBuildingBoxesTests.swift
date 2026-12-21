import Foundation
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
    var field = try EarthBuildingBoxes(request: request)
    try field.consume(surface(-60 ... 60, -60 ... 60, height: 150))
    #expect(throws: EarthUSDZExportError.self) { try field.fit() }
    let angle = Float.pi / 6
    for x: ClosedRange<Float> in [-14 ... 0, 0 ... 14]
    { try field.consume(surface(x, -6 ... 6, height: 210, angle: angle)) }
    try field.consume(surface(-1 ... 1, -1 ... 1, height: 270))
    let fit = try field.fit()
    #expect(fit.meshes.count == 1 && fit.incomplete == 0)
    let mesh = try #require(fit.meshes.first)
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
    var field = try EarthBuildingBoxes(request: request)
    try field.consume(surface(-30 ... 30, -30 ... 30, height: 0))
    try field.consume(surface(-30 ... 22, -12 ... 12, height: 18))
    try field.consume(surface(-35 ... -15, -6 ... 6, height: 80))
    try field.consume(surface(5 ... 18, -6 ... 6, height: 65))
    let fit = try field.fit()
    #expect(fit.meshes.count == 2 && fit.incomplete == 1)
    #expect(fit.meshes.allSatisfy { $0.vertices.map(\.position.y).min() == 0 })
}

@Test func buildingBoxesFitLargeAndLongSelectionsInMeters() throws
{
    // Both requests need 1 m spacing, one for total area and one for length.
    for (width, depth) in [(4000.0, 3000.0), (16384.0, 80.0)]
    {
        let request = try EarthDownloadRequest(center: .init(latitude: 0, longitude: 0), widthMeters: width, depthMeters: depth, rotationDegrees: 30)
        var field = try EarthBuildingBoxes(request: request)
        let angle = Float.pi / 6
        try field.consume(surface(870 ... 950, -35 ... 35, height: 120, angle: angle))
        try field.consume(surface(890 ... 910, -5 ... 5, height: 155, angle: angle))
        try field.consume(surface(920 ... 930, -4 ... 4, height: 155, angle: angle))
        let fit = try field.fit()
        #expect(fit.meshes.count == 1 && fit.incomplete == 0)
        let mesh = try #require(fit.meshes.first)
        let long = SIMD3(cos(angle), Float(0), sin(angle))
        let short = SIMD3(-sin(angle), Float(0), cos(angle))
        for vertex in mesh.vertices
        {
            #expect(abs(abs(simd_dot(vertex.position, long) - 900) - 10) < 0.01)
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
