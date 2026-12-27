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
    public let buildingSettings: EarthUSDZBuildingSettings?
    public let compactGeometry: Bool
    public var pointCount: Int?
    {
        if case let .points(cloud) = surface { return cloud.points.count }
        return nil
    }

    public var voxelCount: Int?
    {
        if case let .voxels(voxels) = surface { return voxels.cells.count }
        return nil
    }

    enum Surface: Sendable
    {
        case points(EarthPointSurface)
        case voxels(EarthVoxelSurface)
        case heightfield(EarthHeightfieldSurface)

        var layerCount: Int
        {
            switch self
            {
                case let .points(cloud): cloud.layerCount
                case let .voxels(grid): grid.layerCount
                case let .heightfield(field): field.layerCount
            }
        }
    }

    let surface: Surface?
    let sheets: [EarthBuildingPacking.Sheet]?
    let groundFace: EarthBuildingAtlas.Face?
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
    /// Number of stacks. Group IDs are carried by individual mesh names or batch references.
    public let buildingGroupCount: Int?
    public let footprintCount: Int?
    public let incompleteFootprintCount: Int?
    public let incompleteBoxCount: Int?
    /// Number of roof or wall faces with less than half their texels observed.
    public let lowCoverageFaceCount: Int?
    /// Version 16 records the generated vertex count before sharing identical corners.
    /// The source count still describes the prepared capture.
    public internal(set) var unsharedVertexCount: Int?
    public var compactGeometry: Bool { unsharedVertexCount != nil }

    /// Version 14 counts the samples before expanding their marker geometry.
    public internal(set) var pointCount: Int?
    /// Number of cells with at least one exposed face.
    public internal(set) var voxelCount: Int?
    /// Version 10 counts unique grid intersections across all wireframe layers.
    public internal(set) var heightfieldWireNodeCount: Int?
    /// Version 11 counts horizontal contour segments before sweeping the beams.
    public internal(set) var heightfieldContourSegmentCount: Int?
    /// Version 12 splits the terraced surface into bounded geometry layers.
    public internal(set) var heightfieldTerraceLayerCount: Int?
    public internal(set) var buildingSettings: EarthUSDZBuildingSettings?
    public internal(set) var buildingBatches: [[EarthUSDZBoxReference]]?

    /// Version 6, in one-based box ID order. Each record is eight little-endian Float32s
    /// for center XYZ, half-size XYZ and horizontal unit axis XZ.
    public internal(set) var wireframeBoxes: Data?

    var trianglesPerBox: Int { buildingSettings?.wireframe == nil ? 12 : EarthBuildingWireframe.trianglesPerBox }
    public var buildingBoxCount: Int? { optimization?.usesBuildingBoxes == true ? triangleCount / trianglesPerBox : nil }
    var buildingMeshCount: Int? { buildingBatches?.count ?? buildingBoxCount ?? footprintCount }
    var layerSize: Int { buildingBatches == nil ? EarthBuildingBoxes.boxesPerLayer : EarthBuildingPacking.sheetsPerLayer }
    var groundLayer: Int?
    {
        guard let buildingSettings, buildingSettings.ground != .none, let buildingMeshCount else { return nil }
        return 2 + (buildingMeshCount - 1) / layerSize
    }

    var layerIDs: [Int]
    {
        if let pointCount { return Array(1 ... (1 + (pointCount - 1) / EarthPointSurface.batch)) }
        if let count = heightfieldTerraceLayerCount { return Array(1 ... count) }
        if let count = heightfieldContourSegmentCount { return Array(1 ... (1 + (count - 1) / EarthHeightfieldContours.batch)) }
        if let count = heightfieldWireNodeCount { return Array(1 ... (1 + (count - 1) / EarthHeightfieldWireframe.batch)) }
        if optimization?.heightfield != nil { return [1] }
        if let voxelCount { return Array(1 ... (1 + (voxelCount - 1) / EarthVoxelSurface.batch)) }
        guard let buildingMeshCount else { return selectedModels }
        return Array(1 ... (groundLayer ?? (1 + (buildingMeshCount - 1) / layerSize)))
    }

    func options(for layer: Int) -> EarthExportOptions
    {
        if let buildingSettings, layer == groundLayer { return buildingSettings.groundOptions }
        return options
    }

    private func validateBatches() throws
    {
        guard let buildingBatches else { return }
        var boxes = Set<Int>()
        var groups: [Int: Int] = [:]
        let count = triangleCount / trianglesPerBox
        for (batch, references) in buildingBatches.enumerated()
        {
            guard !references.isEmpty else { throw EarthUSDZExportError.sourceChanged }
            for reference in references
            {
                guard reference.box > 0, reference.box <= count, boxes.insert(reference.box).inserted,
                      reference.group > 0, reference.group <= (buildingGroupCount ?? count),
                      buildingGroupCount != nil || reference.group == reference.box,
                      (groups.updateValue(batch, forKey: reference.group) ?? batch) == batch
                else { throw EarthUSDZExportError.sourceChanged }
            }
        }
        guard boxes.count == count, groups.count == (buildingGroupCount ?? count) else { throw EarthUSDZExportError.sourceChanged }
    }

    func validate() throws
    {
        guard (formatVersion == 16) == compactGeometry else { throw EarthUSDZExportError.sourceChanged }
        let generatedVertices = unsharedVertexCount ?? vertexCount
        if compactGeometry
        {
            guard optimization?.supportsCompactGeometry(buildingSettings: buildingSettings) == true,
                  vertexCount >= 3, vertexCount <= generatedVertices,
                  buildingSettings == nil || wireframeBoxes != nil else { throw EarthUSDZExportError.sourceChanged }
        }
        if let buildingSettings
        {
            try buildingSettings.validate()
            guard buildingSettings.supports(optimization), buildingSettings != .init(),
                  buildingSettings.spatialBatches == (buildingBatches != nil) else { throw EarthUSDZExportError.sourceChanged }
        }
        else if buildingBatches != nil { throw EarthUSDZExportError.sourceChanged }
        guard (pointCount != nil) == (optimization?.pointCloud != nil) else { throw EarthUSDZExportError.sourceChanged }
        guard (heightfieldTerraceLayerCount != nil) == (optimization?.heightfield?.terraceStepMeters != nil) else { throw EarthUSDZExportError.sourceChanged }
        guard (heightfieldContourSegmentCount != nil) == (optimization?.heightfield?.contours != nil) else { throw EarthUSDZExportError.sourceChanged }
        guard (heightfieldWireNodeCount != nil) == (optimization?.heightfield?.wireframe != nil) else { throw EarthUSDZExportError.sourceChanged }
        if let wireframeBoxes
        {
            guard compactGeometry || formatVersion == 6, buildingSettings?.wireframe != nil,
                  wireframeBoxes.count.isMultiple(of: 32), wireframeBoxes.count / 32 == buildingBoxCount
            else { throw EarthUSDZExportError.sourceChanged }
            try EarthBuildingWireframe.validate(wireframeBoxes)
        }
        else if formatVersion == 6 { throw EarthUSDZExportError.sourceChanged }
        try validateBatches()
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
            guard compactGeometry || formatVersion == (wireframeBoxes != nil ? 6 : buildingSettings?.wireframe != nil ? 5 : buildingSettings == nil ? 2 : 4), triangleCount >= trianglesPerBox,
                  let incompleteBoxCount, (0 ... triangleCount / trianglesPerBox).contains(incompleteBoxCount),
                  triangleCount % trianglesPerBox == (groundLayer == nil ? 0 : 2),
                  triangleCount / trianglesPerBox <= EarthBuildingBoxes.archiveCapacity,
                  generatedVertices == triangleCount * 2
            else { throw EarthUSDZExportError.sourceChanged }
        }
        else if let cloud = optimization?.pointCloud
        {
            try cloud.validate()
            guard formatVersion == 14, captureIdentity != nil, preparationComplete, coversEntireSource, maximumErrorMeters == 0,
                  glbDestinationProfile == nil, buildingGroundMeters == nil, incompleteBoxCount == nil,
                  options == cloud.options, let pointCount, pointCount > 0,
                  (pointCount - 1) / EarthPointSurface.batch < (Int(UInt16.max) - 2) / (options.includeTextures ? 3 : 2),
                  vertexCount == pointCount * cloud.shape.vertices, triangleCount == pointCount * cloud.shape.triangles
            else { throw EarthUSDZExportError.sourceChanged }
        }
        else if let field = optimization?.heightfield
        {
            try field.validate()
            guard compactGeometry || formatVersion == field.formatVersion, let captureIdentity, preparationComplete, coversEntireSource, maximumErrorMeters == 0,
                  glbDestinationProfile == nil, buildingGroundMeters == nil, incompleteBoxCount == nil,
                  options == field.options, triangleCount >= 2, generatedVertices >= 4,
                  field.terraceStepMeters != nil || triangleCount.isMultiple(of: 2)
            else { throw EarthUSDZExportError.sourceChanged }
            let spacing = Double(field.spacing.rawValue)
            let columns = Int(captureIdentity.request.widthMeters / spacing)
            let rows = Int(captureIdentity.request.depthMeters / spacing)
            let capacity = (columns + 1) * (rows + 1)
            if let layers = heightfieldTerraceLayerCount
            {
                guard columns > 0, rows > 0, layers > 0, layers <= columns * rows * 2,
                      layers <= (Int(UInt16.max) - 3) / 2,
                      generatedVertices <= layers * EarthHeightfieldTerraces.maximumLayerVertices,
                      vertexCount >= layers * 3, triangleCount <= generatedVertices, generatedVertices <= triangleCount * 3
                else { throw EarthUSDZExportError.sourceChanged }
            }
            else if let segments = heightfieldContourSegmentCount
            {
                guard columns > 0, rows > 0, segments > 0,
                      (segments - 1) / EarthHeightfieldContours.batch < (Int(UInt16.max) - 2) / (options.includeTextures ? 3 : 2),
                      generatedVertices.isMultiple(of: 4), generatedVertices / 2 == triangleCount, triangleCount.isMultiple(of: 4),
                      (segments * 8 ... segments * 12).contains(triangleCount)
                else { throw EarthUSDZExportError.sourceChanged }
            }
            else if let nodes = heightfieldWireNodeCount
            {
                // Every joint belongs to at least one complete quad, so its degree is 2...4.
                guard nodes >= 4, nodes <= capacity, (nodes - 1) / EarthHeightfieldWireframe.batch < (Int(UInt16.max) - 2) / 2,
                      vertexCount.isMultiple(of: 4), vertexCount / 2 == triangleCount, triangleCount.isMultiple(of: 4)
                else { throw EarthUSDZExportError.sourceChanged }
                let edges = triangleCount / 4 - nodes * 3
                guard edges >= nodes, edges <= nodes * 2, edges <= columns * (rows + 1) + rows * (columns + 1)
                else { throw EarthUSDZExportError.sourceChanged }
            }
            else
            {
                guard vertexCount > triangleCount / 2, (vertexCount - 1) / 2 < triangleCount,
                      triangleCount / 2 <= columns * rows, vertexCount <= capacity else { throw EarthUSDZExportError.sourceChanged }
            }
        }
        else if let grid = optimization?.voxelGrid
        {
            guard compactGeometry || formatVersion == 7, captureIdentity != nil, preparationComplete, coversEntireSource, maximumErrorMeters == 0,
                  glbDestinationProfile == nil, buildingGroundMeters == nil, incompleteBoxCount == nil,
                  options == grid.options, let voxelCount, voxelCount > 0, (voxelCount - 1) / EarthVoxelSurface.batch < (Int(UInt16.max) - 2) / (options.includeTextures ? 3 : 2),
                  triangleCount.isMultiple(of: 2), (voxelCount ... voxelCount * 6).contains(triangleCount / 2),
                  generatedVertices.isMultiple(of: 4), generatedVertices / 2 == triangleCount else { throw EarthUSDZExportError.sourceChanged }
        }
        else if formatVersion != 1 || buildingGroundMeters != nil || incompleteBoxCount != nil
        { throw EarthUSDZExportError.sourceChanged }
        guard (voxelCount != nil) == (optimization?.voxelGrid != nil) else { throw EarthUSDZExportError.sourceChanged }
        if optimization?.usesSteppedBuildings == true
        {
            guard let buildingGroupCount, buildingGroupCount > 0, buildingGroupCount <= triangleCount / trianglesPerBox
            else { throw EarthUSDZExportError.sourceChanged }
        }
        else if buildingGroupCount != nil { throw EarthUSDZExportError.sourceChanged }
        if optimization?.buildingCoverage != nil
        {
            let faces = footprintCount.map { vertexCount / 6 + $0 } ?? (triangleCount / trianglesPerBox * 5)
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
        buildingSettings settings: EarthUSDZBuildingSettings? = nil,
        compactGeometry: Bool = false,
        progress: @escaping @Sendable (EarthGLBExportProgress) -> Void = { _ in }
    ) async throws -> EarthUSDZExportPlan
    {
        guard !isWorking else { throw EarthCaptureError.alreadyCapturing }
        isWorking = true
        defer { isWorking = false }
        try options.validate()
        let buildingSettings = settings == .init() ? nil : settings
        try buildingSettings?.validate()
        guard buildingSettings?.supports(optimization) != false,
              !compactGeometry || optimization?.supportsCompactGeometry(buildingSettings: buildingSettings) == true else { throw EarthUSDZExportError.invalidOptions }
        // Generated surfaces charge the output projection, ramp or palettes below.
        let generated = optimization?.heightfield != nil || optimization?.pointCloud != nil
        let sourceTextures = (options.includeTextures && !generated) || buildingSettings?.textureSize != nil
        let (snapshot, count, estimate) = try EarthGLBExporter.inspect(collection: collection, selection: selection, includeTextures: sourceTextures)
        if let identity
        {
            try identity.validate()
            guard identity.request.center == snapshot.geographicOrigin else { throw EarthUSDZExportError.sourceChanged }
        }
        var issues = generated ? [] : EarthGLBExporter.requirementIssues(estimate, profile: destination)
        var pointCloud: EarthPointCloud?
        if let cloud = optimization?.pointCloud
        {
            guard options == cloud.options, let identity else { throw EarthUSDZExportError.invalidOptions }
            guard count == snapshot.modelCount, snapshot.state == .ready, snapshot.coversEntireSource
            else { throw EarthUSDZExportError.requirements(["Point Cloud requires all models from a complete preparation."]) }
            pointCloud = try EarthPointCloud(request: identity.request, settings: cloud)
        }
        var voxelGrid: EarthVoxelGrid?
        if let grid = optimization?.voxelGrid
        {
            guard options == grid.options, let identity else { throw EarthUSDZExportError.invalidOptions }
            guard count == snapshot.modelCount, snapshot.state == .ready, snapshot.coversEntireSource
            else
            { throw EarthUSDZExportError.requirements(["Voxel Grid requires all models from a complete preparation."]) }
            if issues.isEmpty { voxelGrid = try EarthVoxelGrid(request: identity.request, settings: grid) }
        }
        var sampler: EarthBuildingBoxes?
        if let field = optimization?.heightfield
        {
            try field.validate()
            guard options == field.options, let identity else { throw EarthUSDZExportError.invalidOptions }
            guard count == snapshot.modelCount, snapshot.state == .ready, snapshot.coversEntireSource
            else { throw EarthUSDZExportError.requirements(["Heightfield requires all models from a complete preparation."]) }
            guard min(identity.request.widthMeters, identity.request.depthMeters) >= Double(field.spacing.rawValue)
            else { throw EarthUSDZExportError.requirements(["Choose a Heightfield spacing that fits both sides of the selection."]) }
            if issues.isEmpty { sampler = try EarthBuildingBoxes(request: identity.request) }
        }
        else if optimization?.usesBuildingGeometry == true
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
                    if voxelGrid != nil || pointCloud != nil
                    {
                        for mesh in capture.meshes
                        {
                            guard capture.materials.indices.contains(mesh.materialIndex) else { throw EarthUSDZExportError.sourceChanged }
                            let material = capture.materials[mesh.materialIndex]
                            try voxelGrid?.consume(mesh, material: material)
                            try pointCloud?.consume(mesh, material: material)
                        }
                    }
                    if options.includeTextures, sampler == nil, voxelGrid == nil, pointCloud == nil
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
        var surface: EarthUSDZExportPlan.Surface?
        if let settings = optimization?.heightfield, let sampler
        {
            let field = try sampler.heightfield(settings)
            let images = settings.contours?.surfaceColors != nil ? field.layerCount : (options.includeTextures ? 1 : 0)
            let members = 1 + field.layerCount * 2 + images
            guard members < Int(UInt16.max) else { throw EarthUSDZExportError.requirements(["Choose a coarser grid, larger step height or larger contour interval for this many Heightfield layers."]) }
            issues += try EarthGLBExporter.requirementIssues(field.estimate(), profile: destination)
            surface = .heightfield(field)
        }
        if let cloud = try pointCloud?.finish()
        {
            let members = 1 + cloud.layerCount * (options.includeTextures ? 3 : 2)
            guard members < Int(UInt16.max) else { throw EarthUSDZExportError.requirements(["Too many point layers for USDZ. Increase sample spacing."]) }
            issues += try EarthGLBExporter.requirementIssues(cloud.estimate(), profile: destination)
            surface = .points(cloud)
        }
        if let voxels = try voxelGrid?.finish()
        {
            surface = .voxels(voxels)
            let members = 1 + voxels.layerCount * (options.includeTextures ? 3 : 2)
            guard members < Int(UInt16.max) else { throw EarthUSDZExportError.requirements(["Too many voxel layers for USDZ. Choose larger voxels."]) }
            issues += try EarthGLBExporter.requirementIssues(voxels.estimate(), profile: destination)
        }
        let buildings = optimization?.heightfield != nil ? nil : try sampler?.fit(stepped: optimization?.usesSteppedBuildings == true, extruded: optimization?.usesExtrudedFootprints == true)
        var sheets: [EarthBuildingPacking.Sheet]?
        var groundFace: EarthBuildingAtlas.Face?
        if let buildings
        {
            guard buildings.count <= EarthBuildingBoxes.archiveCapacity
            else
            { throw EarthUSDZExportError.requirements(["Building geometry exceeds the ZIP32 member limit."]) }
            var bytes = 0, dimension = 0
            if let buildingSettings, buildingSettings.ground != .none, let identity
            {
                let face = try EarthBuildingGroundPlane.projection(request: identity.request, elevation: buildings.ground, side: buildingSettings.textureSize ?? 1)
                groundFace = face
                if let side = buildingSettings.textureSize
                {
                    bytes = face.width * face.height * 4
                    dimension = side
                }
            }
            if buildingSettings?.spatialBatches == true
            {
                let boxes = buildings.boxes.enumerated().map { EarthBuildingPacking.Box(index: $0.offset, box: $0.element, mapped: options.includeTextureCoordinates) }
                let packed = try EarthBuildingPacking.regions(boxes: boxes, cityPages: false).map(\.atlas)
                sheets = packed
                for sheet in packed where options.includeTextures
                {
                    bytes = try EarthCaptureGeometryEstimate.sum(bytes, sheet.width * sheet.height * 4)
                    dimension = max(dimension, sheet.width, sheet.height)
                }
            }
            else if options.includeTextures
            {
                for id in 0 ..< buildings.count
                {
                    try Task.checkCancellation()
                    let layout = buildings.layout(id)
                    bytes = try EarthCaptureGeometryEstimate.sum(bytes, layout.width * layout.height * 4)
                    dimension = max(dimension, layout.width, layout.height)
                }
            }
            let wire = buildingSettings?.wireframe != nil
            let triangles = wire ? buildings.count * EarthBuildingWireframe.trianglesPerBox : buildings.triangleCount
            let vertices = wire ? triangles * 2 : buildings.vertexCount
            let output = try EarthCaptureGeometryEstimate(vertices: vertices + (groundFace == nil ? 0 : 4), indices: triangles * 3 + (groundFace == nil ? 0 : 6), textureBytes: bytes, textureDimension: dimension)
            issues += EarthGLBExporter.requirementIssues(output, profile: destination)
        }
        let source = EarthUSDZExportSelection(selectedModelCount: count, estimate: estimate, coversEntireSource: snapshot.coversEntireSource && count == snapshot.modelCount, options: options, issues: Array(Set(issues)).sorted(), collection: snapshot, models: models)
        return EarthUSDZExportPlan(optimization: optimization, buildingSettings: buildingSettings, compactGeometry: compactGeometry, surface: surface, sheets: sheets, groundFace: groundFace, buildings: buildings, identity: identity, source: source)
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
            else if case let .heightfield(field) = plan.surface { bake = field.makeBake(staging: staging) }
            else { bake = nil }
            let contourColors: EarthContourColors?
            if case let .heightfield(field) = plan.surface { contourColors = try field.contourSampler() }
            else { contourColors = nil }
            var groundBake: EarthBuildingBake?
            var groundColor: UInt32?
            if let face = plan.groundFace, let settings = plan.buildingSettings
            {
                switch settings.ground
                {
                    case .none: throw EarthUSDZExportError.invalidOptions
                    case let .solid(rgb): groundColor = rgb
                    case let .textured(_, extend):
                        groundBake = EarthBuildingBake(layouts: [.init(ground: face)], staging: staging, coverage: extend ? .extendNearest : .neutral)
                }
            }
            var textures: [String: URL] = [:]
            var payloads: [(name: String, url: URL)] = []
            var sourceVertices = 0, sourceTriangles = 0, vertices = 0, triangles = 0
            var unsharedVertices = 0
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
                        if plan.surface != nil || plan.buildings != nil
                        {
                            if bake != nil || groundBake != nil || contourColors != nil
                            {
                                guard capture.materials.indices.contains(mesh.materialIndex) else { throw EarthUSDZExportError.sourceChanged }
                                try bake?.consume(mesh, material: capture.materials[mesh.materialIndex])
                                try groundBake?.consume(mesh, material: capture.materials[mesh.materialIndex])
                                try contourColors?.consume(mesh, material: capture.materials[mesh.materialIndex])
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
                    if plan.buildings != nil || plan.surface != nil { return }
                    let count = try EarthUSDZGeometry.write(meshes, options: plan.options, fileURL: geometry)
                    vertices = try EarthCaptureGeometryEstimate.sum(vertices, count)
                    for mesh in meshes { triangles = try EarthCaptureGeometryEstimate.sum(triangles, mesh.triangleIndices.count / 3) }
                    try EarthUSDZShading.write(meshes: meshes, materials: capture.materials, geometryName: geometry.lastPathComponent, options: plan.options, optimization: plan.optimization, fileURL: appearance, staging: staging, textures: &textures)
                }
                attributions.formUnion(capture.attributions)
                if plan.buildings == nil, plan.surface == nil
                {
                    payloads.append((geometry.lastPathComponent, geometry))
                    payloads.append((appearance.lastPathComponent, appearance))
                }
                progress(EarthGLBExportProgress(phase: .writing, completedModels: ordinal + 1, totalModels: plan.selectedModelCount))
            }
            if let surface = plan.surface
            {
                try contourColors?.finish()
                // Only sampled contours require a different palette per layer.
                let fieldMaterial: EarthMaterial?
                if case let .heightfield(field) = surface { fieldMaterial = try field.material(bake: bake) }
                else { fieldMaterial = nil }
                for layer in 0 ..< surface.layerCount
                {
                    try Task.checkCancellation()
                    let stem = "model" + String(layer + 1)
                    let geometry = staging.appendingPathComponent(stem + ".usdc")
                    let appearance = staging.appendingPathComponent(stem + ".usda")
                    try autoreleasepool
                    {
                        let mesh: EarthMesh, material: EarthMaterial
                        switch surface
                        {
                            case let .heightfield(field):
                                guard let fieldMaterial else { throw EarthUSDZExportError.sourceChanged }
                                mesh = try field.mesh(layer: layer)
                                material = try contourColors?.material(layer: layer) ?? fieldMaterial
                            case let .points(cloud):
                                (mesh, material) = try cloud.layer(layer)
                            case let .voxels(grid):
                                (mesh, material) = try grid.layer(layer)
                        }
                        unsharedVertices = try EarthCaptureGeometryEstimate.sum(unsharedVertices, mesh.vertices.count)
                        let stored = plan.compactGeometry ? try EarthUSDZGeometry.compact(mesh, options: plan.options) : mesh
                        let count = try EarthUSDZGeometry.write([stored], options: plan.options, fileURL: geometry)
                        vertices = try EarthCaptureGeometryEstimate.sum(vertices, count)
                        triangles += mesh.triangleIndices.count / 3
                        try EarthUSDZShading.write(meshes: [stored], materials: [material], geometryName: geometry.lastPathComponent, preserveGLBAttributes: true, options: plan.options, optimization: nil, fileURL: appearance, staging: staging, textures: &textures)
                    }
                    payloads.append((geometry.lastPathComponent, geometry))
                    payloads.append((appearance.lastPathComponent, appearance))
                }
            }
            if let buildings = plan.buildings
            {
                let batchSize = plan.sheets == nil ? EarthBuildingBoxes.boxesPerLayer : EarthBuildingPacking.sheetsPerLayer
                let meshCount = plan.sheets?.count ?? buildings.count
                let layers = 1 + (meshCount - 1) / batchSize
                for layer in 0 ..< layers + (plan.groundFace == nil ? 0 : 1)
                {
                    try Task.checkCancellation()
                    let stem = "model" + String(layer + 1)
                    let geometry = staging.appendingPathComponent(stem + ".usdc")
                    let appearance = staging.appendingPathComponent(stem + ".usda")
                    let start = layer * batchSize
                    let end = min(start + batchSize, meshCount)
                    try autoreleasepool
                    {
                        var meshes: [EarthMesh] = []
                        var materials: [EarthMaterial] = []
                        var options = plan.options
                        let individual = layer < layers && plan.sheets == nil
                        if layer == layers, let face = plan.groundFace, let settings = plan.buildingSettings
                        {
                            let texture = try groundBake?.texture(id: 0)
                            if let groundBake, !groundBake.hasSamples
                            { throw EarthUSDZExportError.requirements(["No colors projected near street level. Choose Solid Color or None for Ground."]) }
                            let surface = EarthBuildingGroundPlane.surface(face: face, rgb: groundColor, texture: texture, lit: settings.wireframe != nil)
                            meshes = [surface.mesh]
                            materials = [surface.material]
                            options = settings.groundOptions
                        }
                        else if let wireframe = plan.buildingSettings?.wireframe
                        {
                            materials = [wireframe.material]
                            for index in start ..< end
                            {
                                let members = plan.sheets?[index].tiles.map { $0.box.id - 1 } ?? [index]
                                let name = individual ? buildings.boxes[index].name(id: index) : "Building Batch \(index + 1)"
                                let frame = try EarthBuildingWireframe.mesh(id: index, name: name, indices: members, boxes: buildings.boxes, style: wireframe)
                                meshes.append(plan.compactGeometry ? try EarthUSDZGeometry.compact(frame, options: options) : frame)
                            }
                        }
                        else if let sheets = plan.sheets
                        {
                            for index in start ..< end
                            {
                                let batch = try sheets[index].surface(id: index + 1, materialIndex: index - start, bake: bake)
                                meshes.append(batch.mesh)
                                materials.append(batch.material)
                            }
                        }
                        else
                        {
                            meshes = (start ..< end).map { buildings.mesh($0, mapped: options.includeTextureCoordinates) }
                            materials = [bake?.material ?? EarthBuildingBoxes.material]
                        }
                        let count = try EarthUSDZGeometry.write(meshes, options: options, fileURL: geometry)
                        vertices = try EarthCaptureGeometryEstimate.sum(vertices, count)
                        try EarthUSDZShading.write(
                            meshes: meshes,
                            materials: materials,
                            geometryName: geometry.lastPathComponent,
                            preserveGLBAttributes: true,
                            options: options,
                            optimization: individual || (layer < layers && plan.buildingSettings?.wireframe != nil) ? plan.optimization : nil,
                            fileURL: appearance,
                            staging: staging,
                            textures: &textures,
                            buildingBake: individual ? bake : nil
                        )
                    }
                    payloads.append((geometry.lastPathComponent, geometry))
                    payloads.append((appearance.lastPathComponent, appearance))
                }
                if let bake, !bake.hasSamples
                { throw EarthUSDZExportError.requirements(["No source colors projected onto the buildings. Choose UV Mapped or Untextured."]) }
                triangles = (plan.buildingSettings?.wireframe == nil ? buildings.triangleCount : buildings.count * EarthBuildingWireframe.trianglesPerBox) + (plan.groundFace == nil ? 0 : 2)
                // Each frame quad and the optional ground use four corners for two triangles.
                if plan.compactGeometry { unsharedVertices = triangles * 2 }
            }
            let version: Int
            if plan.compactGeometry { version = 16 }
            else if let field = plan.optimization?.heightfield { version = field.formatVersion }
            else if plan.pointCount != nil { version = 14 }
            else if plan.voxelCount != nil { version = 7 }
            else if let settings = plan.buildingSettings { version = settings.wireframe == nil ? 4 : 6 }
            else if plan.buildings != nil { version = plan.footprintCount == nil ? 2 : 3 }
            else { version = 1 }
            var metadata = EarthUSDZExportMetadata(
                formatVersion: version,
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
                lowCoverageFaceCount: plan.buildings == nil ? nil : bake?.lowCoverageFaceCount
            )
            if plan.compactGeometry { metadata.unsharedVertexCount = unsharedVertices }
            metadata.pointCount = plan.pointCount
            metadata.voxelCount = plan.voxelCount
            if case let .heightfield(field) = plan.surface
            {
                if plan.optimization?.heightfield?.terraceStepMeters != nil { metadata.heightfieldTerraceLayerCount = field.layerCount }
                metadata.heightfieldWireNodeCount = field.wireNodeCount
                metadata.heightfieldContourSegmentCount = field.contourSegmentCount
            }
            metadata.buildingSettings = plan.buildingSettings
            if plan.buildingSettings?.wireframe != nil, let buildings = plan.buildings
            {
                metadata.wireframeBoxes = EarthBuildingWireframe.records(buildings.boxes)
            }
            metadata.buildingBatches = plan.sheets?.map
            { sheet in
                sheet.tiles.map { EarthUSDZBoxReference(box: $0.box.id, group: $0.box.group) }
            }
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
            return EarthUSDZExportResult(
                fileURL: fileURL,
                byteCount: bytes,
                sourceVertexCount: sourceVertices,
                sourceTriangleCount: sourceTriangles,
                vertexCount: vertices,
                triangleCount: triangles,
                textureCount: textures.count,
                compactGeometry: plan.compactGeometry,
                maximumErrorMeters: error,
                optimization: plan.optimization
            )
        }
        catch is CancellationError { throw CancellationError() }
        catch let error as EarthUSDZExportError { throw error }
        catch USDZArchiveWriter.Failure.sourceChanged { throw EarthUSDZExportError.sourceChanged }
        catch let error as USDZArchiveWriter.Failure { throw EarthUSDZExportError.requirements([error.localizedDescription]) }
        catch { throw EarthUSDZExportError.storage }
    }
}
