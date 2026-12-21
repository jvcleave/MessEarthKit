import Foundation
import MessUSDZArchiveKit

public struct EarthUSDZExportPlan: Sendable
{
    public var selectedModelCount: Int { source.selectedModelCount }
    public var estimate: EarthCaptureGeometryEstimate { source.estimate }
    public var coversEntireSource: Bool { source.coversEntireSource }
    public var canExport: Bool { source.canExport }
    public var issues: [String] { source.issues }
    public var options: EarthExportOptions { source.options }
    public let optimization: EarthUSDZOptimizationProfile?
    public var buildingBoxCount: Int? { optimization?.usesBuildingBoxes == true ? buildings?.count : nil }
    public var footprintCount: Int? { optimization?.usesExtrudedFootprints == true ? buildings?.count : nil }
    let buildings: EarthBuildingBoxes.Result?
    let identity: EarthCaptureIdentity?
    let source: EarthUSDZExportSelection
}

struct EarthUSDZExportSelection: Sendable
{
    let selectedModelCount: Int
    let estimate: EarthCaptureGeometryEstimate
    let coversEntireSource: Bool
    let options: EarthExportOptions
    let issues: [String]
    let collection: EarthPreparedCollection
    let models: [EarthGLBExportModel]
    var canExport: Bool { issues.isEmpty && models.count == selectedModelCount }
}

/// Embedded in the root USD layer as a bounded Base64 JSON customLayerData value.
/// UUIDs/fingerprints identify sources; no filesystem paths or credentials occur.
public struct EarthUSDZExportMetadata: Codable, Sendable
{
    public let formatVersion: Int
    public let sourceIdentifier: String
    public let geographicOrigin: EarthGeographicOrigin
    public let captureIdentity: EarthCaptureIdentity?
    public let sourceProfile: EarthPreparationProfile
    /// Export budget recorded by the delivered combined GLB, when it is the source.
    public let glbDestinationProfile: EarthPreparationProfile?
    public let selectedModels: [Int]
    public let coversEntireSource: Bool
    public let preparationComplete: Bool
    public let attributions: [String]
    public let options: EarthExportOptions
    public let optimization: EarthUSDZOptimizationProfile?
    public let sourceVertexCount: Int
    public let sourceTriangleCount: Int
    public let vertexCount: Int
    public let triangleCount: Int
    public let maximumErrorMeters: Float

    public let buildingGroundMeters: Float?
    /// Number of independently supported stacks. Mesh display names carry their one-based group ID.
    public let buildingGroupCount: Int?
    public let footprintCount: Int?
    public let incompleteFootprintCount: Int?
    public let incompleteBoxCount: Int?
    /// Number of roof or wall faces with less than half their texels observed.
    public let lowCoverageFaceCount: Int?
    var buildingMeshCount: Int?
    { optimization?.usesBuildingBoxes == true ? triangleCount / 12 : footprintCount }

    // A building layer is a batch of output meshes, independent of source model IDs.
    var layerIDs: [Int]
    {
        guard let buildingMeshCount else { return selectedModels }
        return Array(1 ... (1 + (buildingMeshCount - 1) / EarthBuildingBoxes.boxesPerLayer))
    }

    func validate() throws
    {
        if optimization?.usesBuildingGeometry == true
        {
            guard captureIdentity != nil, preparationComplete, coversEntireSource, maximumErrorMeters == 0, glbDestinationProfile == nil,
                  options == optimization?.buildingOptions, buildingGroundMeters?.isFinite == true
            else { throw EarthUSDZExportError.sourceChanged }
        }
        if optimization?.usesExtrudedFootprints == true
        {
            // Six split-normal vertices per corner. Two wall triangles
            // per edge and n - 2 + 2h triangles per cap for h courtyards.
            guard formatVersion == 3, let footprintCount, (1 ... EarthBuildingBoxes.archiveCapacity).contains(footprintCount),
                  let incompleteFootprintCount, (0 ... footprintCount).contains(incompleteFootprintCount), incompleteBoxCount == nil,
                  vertexCount.isMultiple(of: 6), vertexCount / 6 >= footprintCount * 3,
                  triangleCount.isMultiple(of: 4), triangleCount / 4 >= vertexCount / 6 - footprintCount,
                  triangleCount / 4 <= vertexCount / 6 + vertexCount / 18 - 2 * footprintCount
            else { throw EarthUSDZExportError.sourceChanged }
        }
        else if footprintCount != nil || incompleteFootprintCount != nil { throw EarthUSDZExportError.sourceChanged }
        else if optimization?.usesBuildingBoxes == true
        {
            guard formatVersion == 2, triangleCount > 0,
                  let incompleteBoxCount, (0 ... triangleCount / 12).contains(incompleteBoxCount),
                  triangleCount.isMultiple(of: 12),
                  triangleCount / 12 <= EarthBuildingBoxes.archiveCapacity,
                  vertexCount == triangleCount * 2
            else { throw EarthUSDZExportError.sourceChanged }
        }
        else if formatVersion != 1 || buildingGroundMeters != nil || incompleteBoxCount != nil
        { throw EarthUSDZExportError.sourceChanged }
        if optimization?.usesSteppedBuildings == true
        {
            guard let buildingGroupCount, buildingGroupCount > 0, buildingGroupCount <= triangleCount / 12
            else { throw EarthUSDZExportError.sourceChanged }
        }
        else if buildingGroupCount != nil { throw EarthUSDZExportError.sourceChanged }
        if optimization?.buildingCoverage != nil
        {
            let faces = footprintCount.map { vertexCount / 6 + $0 } ?? (triangleCount / 12 * 5)
            guard let lowCoverageFaceCount, (0 ... faces).contains(lowCoverageFaceCount)
            else { throw EarthUSDZExportError.sourceChanged }
        }
        else if lowCoverageFaceCount != nil { throw EarthUSDZExportError.sourceChanged }
        guard sourceIdentifier.count == 64,
              sourceIdentifier.allSatisfy({ $0.isASCII && ($0.isNumber || ("a" ... "f").contains(String($0))) }),
              !selectedModels.isEmpty, selectedModels.count <= 100000,
              Set(selectedModels).count == selectedModels.count, selectedModels.allSatisfy({ $0 > 0 }),
              attributions.count <= 100000, attributions.allSatisfy({ $0.utf8.count <= 65536 }),
              sourceVertexCount > 0, sourceTriangleCount > 0, vertexCount > 0, triangleCount > 0,
              maximumErrorMeters.isFinite, maximumErrorMeters >= 0
        else { throw EarthUSDZExportError.sourceChanged }
        try options.validate()
        if let captureIdentity
        {
            try captureIdentity.validate()
            guard captureIdentity.request.center == geographicOrigin else { throw EarthUSDZExportError.sourceChanged }
        }
    }
}

/// File-backed standard USDZ output. One decoded prepared model and its native
/// geometry conversion are resident at a time, with small archive I/O buffers.
public actor EarthUSDZExporter
{
    private var isWorking = false

    public init() {}

    public func preflight(
        collection: EarthPreparedCollection,
        selection: EarthModelSelection = .all(),
        destination: EarthPreparationProfile,
        options: EarthExportOptions = .full,
        optimization: EarthUSDZOptimizationProfile? = nil,
        identity: EarthCaptureIdentity? = nil,
        progress: @escaping @Sendable (EarthGLBExportProgress) -> Void = { _ in }
    ) async throws -> EarthUSDZExportPlan
    {
        guard !isWorking else { throw EarthCaptureError.alreadyCapturing }
        isWorking = true
        defer { isWorking = false }
        try options.validate()
        let (snapshot, count, estimate) = try EarthGLBExporter.inspect(collection: collection, selection: selection, includeTextures: options.includeTextures)
        if let identity
        {
            try identity.validate()
            guard identity.request.center == snapshot.geographicOrigin else { throw EarthUSDZExportError.sourceChanged }
        }
        var issues = EarthGLBExporter.requirementIssues(estimate, profile: destination)
        var sampler: EarthBuildingBoxes?
        if optimization?.usesBuildingGeometry == true
        {
            guard options == optimization?.buildingOptions, let identity else { throw EarthUSDZExportError.invalidOptions }
            guard count == snapshot.modelCount, snapshot.state == .ready, snapshot.coversEntireSource
            else
            { throw EarthUSDZExportError.requirements(["Building export requires all models from a complete preparation."]) }
            if issues.isEmpty { sampler = try EarthBuildingBoxes(request: identity.request) }
        }
        var models: [EarthGLBExportModel] = []
        if issues.isEmpty
        {
            var offset = 0
            while offset < snapshot.modelCount
            {
                try Task.checkCancellation()
                let page = try await snapshot.models(offset: offset)
                guard !page.isEmpty else { throw EarthUSDZExportError.sourceChanged }
                for model in page where selection.includes(model.id)
                {
                    let capture = try await snapshot.importModel(id: model.id)
                    if sampler != nil
                    {
                        for mesh in capture.meshes { try sampler?.consume(mesh) }
                    }
                    if options.includeTextures, sampler == nil
                    {
                        for image in capture.materials.compactMap(\.baseColorTexture)
                            where image.usesNearestMagnification || image.usesNearestMinification || image.mipmapFilter == .nearest
                        { _ = image; issues.append("Nearest texture filtering requires GLB; standard USD Preview Surface does not express it.") }
                    }
                    if options.includeTextures && options.includeVertexColors
                    {
                        for mesh in capture.meshes where capture.materials[mesh.materialIndex].baseColorTexture != nil
                        {
                            do { _ = try EarthUSDZShading.uniformTextureTint(mesh, material: capture.materials[mesh.materialIndex]) }
                            catch let EarthUSDZExportError.unsupportedAppearance(reason) { issues.append(reason) }
                        }
                    }
                    models.append(EarthGLBExportModel(id: model.id, fingerprint: EarthGLBExporter.fingerprint(capture)))
                    progress(EarthGLBExportProgress(phase: .checking, completedModels: models.count, totalModels: count))
                }
                offset += page.count
            }
            guard models.count == count else { throw EarthUSDZExportError.sourceChanged }
        }
        let buildings = try sampler?.fit(stepped: optimization?.usesSteppedBuildings == true, extruded: optimization?.usesExtrudedFootprints == true)
        if let buildings
        {
            guard buildings.count <= EarthBuildingBoxes.archiveCapacity
            else
            { throw EarthUSDZExportError.requirements(["Building geometry exceeds the ZIP32 member limit."]) }
            var bytes = 0, dimension = 0
            if options.includeTextures
            {
                for id in 0 ..< buildings.count
                {
                    try Task.checkCancellation()
                    let layout = buildings.layout(id)
                    bytes = try EarthCaptureGeometryEstimate.sum(bytes, layout.width * layout.height * 4)
                    dimension = max(dimension, layout.width, layout.height)
                }
            }
            let output = try EarthCaptureGeometryEstimate(vertices: buildings.vertexCount, indices: buildings.triangleCount * 3, textureBytes: bytes, textureDimension: dimension)
            issues += EarthGLBExporter.requirementIssues(output, profile: destination)
        }
        let source = EarthUSDZExportSelection(selectedModelCount: count, estimate: estimate, coversEntireSource: snapshot.coversEntireSource && count == snapshot.modelCount, options: options, issues: Array(Set(issues)).sorted(), collection: snapshot, models: models)
        return EarthUSDZExportPlan(optimization: optimization, buildings: buildings, identity: identity, source: source)
    }

    /// Metadata inspection only. Caller owns file authorization; geometry/images
    /// are never loaded. Returns nil for a USDZ without this exporter marker.
    public func metadata(fileURL: URL) throws -> EarthUSDZExportMetadata?
    {
        do
        {
            guard let text = try EarthUSDZArchiveReader.rootText(fileURL) else { return nil }
            let marker = "string messEarthKitExport = \""
            guard let start = text.range(of: marker), let end = text[start.upperBound...].firstIndex(of: "\"") else { return nil }
            guard let data = Data(base64Encoded: String(text[start.upperBound ..< end])), data.count <= 1024 * 1024 else { throw EarthUSDZExportError.sourceChanged }
            let info = try JSONDecoder().decode(EarthUSDZExportMetadata.self, from: data)
            try info.validate()
            return info
        }
        catch let error as EarthUSDZExportError { throw error }
        catch { throw EarthUSDZExportError.storage }
    }

    public func export(
        plan: EarthUSDZExportPlan,
        fileURL: URL,
        progress: @escaping @Sendable (EarthGLBExportProgress) -> Void = { _ in }
    ) async throws -> EarthUSDZExportResult
    {
        guard !isWorking else { throw EarthCaptureError.alreadyCapturing }
        isWorking = true
        defer { isWorking = false }
        try Task.checkCancellation()
        guard plan.canExport else { throw EarthUSDZExportError.requirements(plan.issues) }
        let sourceRoot = plan.source.collection.directoryURL.standardizedFileURL.resolvingSymlinksInPath().path
        let destination = fileURL.standardizedFileURL.resolvingSymlinksInPath().path
        guard fileURL.isFileURL, fileURL.pathExtension.lowercased() == "usdz", destination != sourceRoot,
              !destination.hasPrefix(sourceRoot + "/"), !FileManager.default.fileExists(atPath: fileURL.path)
        else { throw EarthUSDZExportError.invalidDestination }
        var ancestor = fileURL.deletingLastPathComponent().standardizedFileURL.resolvingSymlinksInPath()
        while ancestor.path != "/"
        {
            guard !FileManager.default.fileExists(atPath: ancestor.appendingPathComponent("preparation.sqlite").path) else { throw EarthUSDZExportError.invalidDestination }
            ancestor.deleteLastPathComponent()
        }
        let current = try await EarthPreparedCollection.open(directoryURL: plan.source.collection.directoryURL)
        guard current.sourceIdentifier == plan.source.collection.sourceIdentifier,
              current.profile == plan.source.collection.profile,
              current.modelCount == plan.source.collection.modelCount,
              current.state == plan.source.collection.state,
              current.coversEntireSource == plan.source.collection.coversEntireSource
        else { throw EarthUSDZExportError.sourceChanged }
        let staging = fileURL.deletingLastPathComponent().appendingPathComponent(".earth-usdz-" + UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: staging) }
        do
        {
            try FileManager.default.createDirectory(at: staging.appendingPathComponent("textures"), withIntermediateDirectories: true)
            let bake: EarthBuildingBake?
            if let buildings = plan.buildings, let coverage = plan.optimization?.buildingCoverage
            { bake = EarthBuildingBake(layouts: (0 ..< buildings.count).map(buildings.layout), staging: staging, coverage: coverage) }
            else { bake = nil }
            var textures: [String: URL] = [:]
            var payloads: [(name: String, url: URL)] = []
            var sourceVertices = 0, sourceTriangles = 0, vertices = 0, triangles = 0
            var error: Float = 0
            var attributions = Set<String>()
            for (ordinal, selected) in plan.source.models.enumerated()
            {
                try Task.checkCancellation()
                let capture = try await current.importModel(id: selected.id)
                guard EarthGLBExporter.fingerprint(capture) == selected.fingerprint else { throw EarthUSDZExportError.sourceChanged }
                let stem = "model\(selected.id)"
                let geometry = staging.appendingPathComponent(stem + ".usdc")
                let appearance = staging.appendingPathComponent(stem + ".usda")
                try autoreleasepool
                {
                    var meshes: [EarthMesh] = []
                    for mesh in capture.meshes
                    {
                        sourceVertices = try EarthCaptureGeometryEstimate.sum(sourceVertices, mesh.vertices.count)
                        sourceTriangles = try EarthCaptureGeometryEstimate.sum(sourceTriangles, mesh.triangleIndices.count / 3)
                        if plan.buildings != nil
                        {
                            if let bake
                            {
                                guard capture.materials.indices.contains(mesh.materialIndex) else { throw EarthUSDZExportError.sourceChanged }
                                try bake.consume(mesh, material: capture.materials[mesh.materialIndex])
                            }
                            continue
                        }
                        if let optimization = plan.optimization
                        {
                            do
                            {
                                let profile = try EarthMeshOptimizationProfile(triangleFraction: optimization.triangleFraction, maximumErrorMeters: optimization.maximumErrorMeters)
                                let reduced = try EarthMeshOptimization.optimize(mesh, material: capture.materials[mesh.materialIndex], options: plan.options, profile: profile)
                                meshes.append(reduced.mesh); error = max(error, reduced.error)
                            }
                            catch is EarthMeshOptimizationError { throw EarthUSDZExportError.optimization }
                        }
                        else { meshes.append(mesh) }
                    }
                    if plan.buildings != nil { return }
                    let count = try EarthUSDZGeometry.write(meshes, options: plan.options, fileURL: geometry)
                    vertices = try EarthCaptureGeometryEstimate.sum(vertices, count)
                    for mesh in meshes { triangles = try EarthCaptureGeometryEstimate.sum(triangles, mesh.triangleIndices.count / 3) }
                    try EarthUSDZShading.write(meshes: meshes, materials: capture.materials, geometryName: geometry.lastPathComponent, options: plan.options, optimization: plan.optimization, fileURL: appearance, staging: staging, textures: &textures)
                }
                attributions.formUnion(capture.attributions)
                if plan.buildings == nil
                {
                    payloads.append((geometry.lastPathComponent, geometry))
                    payloads.append((appearance.lastPathComponent, appearance))
                }
                progress(EarthGLBExportProgress(phase: .writing, completedModels: ordinal + 1, totalModels: plan.selectedModelCount))
            }
            if let buildings = plan.buildings
            {
                let batchSize = EarthBuildingBoxes.boxesPerLayer
                for start in stride(from: 0, to: buildings.count, by: batchSize)
                {
                    try Task.checkCancellation()
                    let stem = "model" + String(start / batchSize + 1)
                    let geometry = staging.appendingPathComponent(stem + ".usdc")
                    let appearance = staging.appendingPathComponent(stem + ".usda")
                    let end = min(start + batchSize, buildings.count)
                    try autoreleasepool
                    {
                        let meshes = (start ..< end).map
                        { id in
                            buildings.mesh(id, mapped: plan.options.includeTextureCoordinates)
                        }
                        let count = try EarthUSDZGeometry.write(meshes, options: plan.options, fileURL: geometry)
                        vertices = try EarthCaptureGeometryEstimate.sum(vertices, count)
                        try EarthUSDZShading.write(
                            meshes: meshes,
                            materials: [bake?.material ?? EarthBuildingBoxes.material],
                            geometryName: geometry.lastPathComponent,
                            preserveGLBAttributes: true,
                            options: plan.options,
                            optimization: plan.optimization,
                            fileURL: appearance,
                            staging: staging,
                            textures: &textures,
                            buildingBake: bake
                        )
                    }
                    payloads.append((geometry.lastPathComponent, geometry))
                    payloads.append((appearance.lastPathComponent, appearance))
                }
                if let bake, !bake.hasSamples
                { throw EarthUSDZExportError.requirements(["No source colors projected onto the buildings. Choose UV Mapped or Untextured."]) }
                triangles = buildings.triangleCount
            }
            let metadata = EarthUSDZExportMetadata(
                formatVersion: plan.buildings == nil ? 1 : (plan.footprintCount == nil ? 2 : 3),
                sourceIdentifier: current.sourceIdentifier,
                geographicOrigin: current.geographicOrigin,
                captureIdentity: plan.identity,
                sourceProfile: current.profile,
                glbDestinationProfile: nil,
                selectedModels: plan.source.models.map(\.id),
                coversEntireSource: plan.coversEntireSource,
                preparationComplete: current.state == .ready,
                attributions: attributions.sorted(),
                options: plan.options,
                optimization: plan.optimization,
                sourceVertexCount: sourceVertices,
                sourceTriangleCount: sourceTriangles,
                vertexCount: vertices,
                triangleCount: triangles,
                maximumErrorMeters: error,
                buildingGroundMeters: plan.buildings?.ground,
                buildingGroupCount: plan.buildings?.boxes.last?.groupID,
                footprintCount: plan.footprintCount,
                incompleteFootprintCount: plan.footprintCount == nil ? nil : plan.buildings?.incomplete,
                incompleteBoxCount: plan.footprintCount == nil ? plan.buildings?.incomplete : nil,
                lowCoverageFaceCount: bake?.lowCoverageFaceCount
            )
            try metadata.validate()
            let info = try JSONEncoder().encode(metadata)
            guard info.count <= 1024 * 1024 else { throw EarthUSDZExportError.requirements(["Export metadata exceeds 1 MiB."]) }
            let root = staging.appendingPathComponent("scene.usda")
            let text = try EarthUSDTextWriter(root)
            let title = plan.identity.map { $0.locationName + " - " + $0.detailName } ?? "Earth Models"
            try text.write(
                "#usda 1.0\n(\n defaultPrim = \"World\"\n metersPerUnit = 1\n upAxis = \"Y\"\n customLayerData = {\n  string title = \(try EarthUSDZShading.quoted(title))\n  string author = \(try EarthUSDZShading.quoted(attributions.sorted().joined(separator: " | ")))\n  string messEarthKitExport = \"\(info.base64EncodedString())\"\n }\n)\ndef Xform \"World\"\n{\n"
            )
            for id in metadata.layerIDs
            { try text.write(" def Xform \"Model\(id)\" (\n  prepend references = @model\(id).usda@\n )\n {\n }\n") }
            try text.write("}\n"); try text.finish()
            let packed = staging.appendingPathComponent("delivery.usdz")
            let members = [USDZArchiveWriter.Member(name: root.lastPathComponent, fileURL: root)]
                + payloads.map { .init(name: $0.name, fileURL: $0.url) }
                + textures.sorted { $0.key < $1.key }.map { .init(name: $0.key, fileURL: $0.value) }
            let bytes = try USDZArchiveWriter.write(members, to: packed)
            try Task.checkCancellation()
            try FileManager.default.linkItem(at: packed, to: fileURL)
            return EarthUSDZExportResult(fileURL: fileURL, byteCount: bytes, sourceVertexCount: sourceVertices, sourceTriangleCount: sourceTriangles, vertexCount: vertices, triangleCount: triangles, textureCount: textures.count, maximumErrorMeters: error, optimization: plan.optimization)
        }
        catch is CancellationError { throw CancellationError() }
        catch let error as EarthUSDZExportError { throw error }
        catch USDZArchiveWriter.Failure.sourceChanged { throw EarthUSDZExportError.sourceChanged }
        catch let error as USDZArchiveWriter.Failure { throw EarthUSDZExportError.requirements([error.localizedDescription]) }
        catch { throw EarthUSDZExportError.storage }
    }
}
