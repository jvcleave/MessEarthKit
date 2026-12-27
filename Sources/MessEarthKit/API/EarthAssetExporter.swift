internal import MessEarthAssetKit
import Darwin
import Foundation

public enum EarthAssetExportError: Error, Equatable, Sendable
{
    case unsupportedMaterial(modelID: Int, meshID: Int)
    case invalidOverview
    case invalidSpatialProfile
    case missingGeometryGenerator
    case capacityExceeded
    case invalidDelivery
    case invalidMaximumJobs
    case unsupportedCompactSplit
}

/// Export one complete package or a set of spatially partitioned areas.
/// Ordinary exports preserve detail. A separate opt-in call reduces both levels.
public actor EarthAssetExporter
{
    public struct Progress: Sendable
    {
        public enum Phase: Sendable { case checking, writing }
        public let phase: Phase
        public let completedModels: Int
        public let totalModels: Int
    }

    private var isWorking = false

    private let geometry: (any EarthGeometryGenerator)?

    public init(geometry: (any EarthGeometryGenerator)? = nil)
    {
        self.geometry = geometry
    }

    public func preflight(
        collection: EarthPreparedCollection,
        selection: EarthModelSelection = .all(),
        overview: EarthMeshOptimizationProfile,
        overviewTextureDimension: Int,
        spatial: EarthAssetSpatialProfile? = nil,
        progress: @Sendable (Progress) -> Void = { _ in }
    ) async throws -> EarthAssetExportPlan
    {
        try await makePlan(
            collection: collection,
            selection: selection,
            overview: overview,
            textureDimension: overviewTextureDimension,
            spatial: spatial,
            optimizedOverview: nil,
            progress: progress
        )
    }

    /// Select the source explicitly. No automatic substitution of nearby or lower resolution captures.
    public func preflightOverview(
        collection: EarthPreparedCollection,
        profile: EarthAssetOverviewProfile,
        progress: @Sendable (Progress) -> Void = { _ in }
    ) async throws -> EarthAssetExportPlan
    {
        guard collection.coversEntireSource else { throw EarthPreparationError.incompleteSource }
        return try await makePlan(
            collection: collection,
            selection: .all(),
            overview: profile.geometry,
            textureDimension: profile.overviewTextureDimension,
            spatial: nil,
            optimizedOverview: profile,
            progress: progress
        )
    }

    /// Export a complete optimized overview with one explicitly selected
    /// higher-resolution column. Coordinates are local X and Z in meters.
    public func exportNeighborhood(
        overview: EarthAssetExportPlan,
        detail: EarthPreparedCollection,
        point: SIMD2<Double>,
        directoryURL: URL
    ) async throws -> URL
    {
        guard !isWorking else { throw EarthCaptureError.alreadyCapturing }
        isWorking = true
        defer { isWorking = false }
        do
        {
            return try await EarthAssetNeighborhood(overview: overview, detail: detail, point: point)
                .export(directoryURL: directoryURL)
        }
        catch EarthAssetError.capacityExceeded { throw EarthAssetExportError.capacityExceeded }
        catch is EarthAssetError { throw EarthAssetExportError.invalidDelivery }
    }

    /// Does not import models or generate temporary pages.
    public func assessCity(collection: EarthPreparedCollection) throws -> EarthCityAssessment
    {
        try EarthCityAssessment.estimate(collection)
    }

    /// Export one complete prepared collection with three independently
    /// simplified copies and the original full-resolution spatial pages.
    /// Each job owns one prepared model through all four levels. The limit
    /// must be in 1 ... 4. Available memory can reduce concurrency further.
    public func exportCity(
        collection: EarthPreparedCollection,
        directoryURL: URL,
        delivery: EarthCityDelivery? = nil,
        maximumJobs: Int = 1,
        chooseLargeCity: (@Sendable (EarthCityAssessment) async throws -> EarthCityDelivery)? = nil,
        progress: @Sendable (Progress) -> Void = { _ in }
    ) async throws -> URL
    {
        guard !isWorking else { throw EarthCaptureError.alreadyCapturing }
        guard (1 ... 4).contains(maximumJobs) else { throw EarthAssetExportError.invalidMaximumJobs }
        isWorking = true
        defer { isWorking = false }
        do
        {
            return try await EarthAssetCity(collection: collection, maximumJobs: maximumJobs).export(
                directoryURL: directoryURL,
                delivery: delivery,
                chooseLargeCity: chooseLargeCity,
                progress: progress
            )
        }
        catch EarthAssetError.capacityExceeded { throw EarthAssetExportError.capacityExceeded }
        catch is EarthAssetError { throw EarthAssetExportError.invalidDelivery }
    }

    /// Write a single lossless Compact v1 package directly from a complete
    /// preparation. Use .unrestricted for the expanded v4 city limits.
    public func exportCompactCity(
        collection: EarthPreparedCollection,
        directoryURL: URL,
        delivery: EarthCityDelivery? = nil,
        maximumJobs: Int = 1,
        progress: @Sendable (Progress) -> Void = { _ in }
    ) async throws -> URL
    {
        guard !isWorking else { throw EarthCaptureError.alreadyCapturing }
        guard (1 ... 4).contains(maximumJobs) else { throw EarthAssetExportError.invalidMaximumJobs }
        guard delivery != .multiplePackages else { throw EarthAssetExportError.unsupportedCompactSplit }
        isWorking = true
        defer { isWorking = false }
        do
        {
            let city = EarthAssetCity(collection: collection, maximumJobs: maximumJobs)
            return try await EarthCompactCity(city: city).export(
                directoryURL: directoryURL,
                expanded: delivery == .unrestricted,
                progress: progress
            )
        }
        catch EarthAssetError.capacityExceeded { throw EarthAssetExportError.capacityExceeded }
        catch is EarthAssetError, is EarthCompactError { throw EarthAssetExportError.invalidDelivery }
        catch is CocoaError, is EarthAcquisitionError { throw EarthPreparationError.storage }
    }

    /// Sample one complete selection into four spatial voxel levels. The
    /// destination extension selects an expanded .messearth or .messearthcompact.
    public func exportVoxelCity(
        collection: EarthPreparedCollection,
        request: EarthDownloadRequest,
        settings: EarthVoxelGridSettings,
        directoryURL: URL,
        progress: @Sendable (Progress) -> Void = { _ in }
    ) async throws -> URL
    {
        guard !isWorking else { throw EarthCaptureError.alreadyCapturing }
        guard let geometry else { throw EarthAssetExportError.missingGeometryGenerator }
        guard request.center == collection.geographicOrigin else { throw EarthPreparationError.invalidCollection }
        let size = Double(settings.size.rawValue)
        guard request.widthMeters >= size, request.depthMeters >= size else { throw EarthAssetExportError.invalidSpatialProfile }
        isWorking = true
        defer { isWorking = false }
        let voxels = EarthVoxelCity(request: request, settings: settings, geometry: geometry)
        let city = EarthAssetCity(collection: collection, maximumJobs: 1, voxels: voxels)
        do
        {
            if directoryURL.pathExtension == EarthCompactCatalog.pathExtension
            {
                return try await EarthCompactCity(city: city).export(directoryURL: directoryURL, expanded: true, progress: progress)
            }
            return try await city.export(directoryURL: directoryURL, delivery: .unrestricted, chooseLargeCity: nil, progress: progress)
        }
        catch EarthAssetError.capacityExceeded { throw EarthAssetExportError.capacityExceeded }
        catch is EarthAssetError, is EarthCompactError { throw EarthAssetExportError.invalidDelivery }
        catch is CocoaError, is EarthAcquisitionError { throw EarthPreparationError.storage }
        catch EarthUSDZExportError.sourceChanged { throw EarthPreparationError.sourceChanged }
        catch EarthUSDZExportError.requirements { throw EarthAssetExportError.capacityExceeded }
    }

    private func makePlan(
        collection: EarthPreparedCollection,
        selection: EarthModelSelection,
        overview: EarthMeshOptimizationProfile,
        textureDimension overviewTextureDimension: Int,
        spatial: EarthAssetSpatialProfile?,
        optimizedOverview: EarthAssetOverviewProfile?,
        progress: @Sendable (Progress) -> Void
    ) async throws -> EarthAssetExportPlan
    {
        guard !isWorking else { throw EarthCaptureError.alreadyCapturing }
        isWorking = true
        defer { isWorking = false }
        try Task.checkCancellation()
        guard (1 ... 1024).contains(overviewTextureDimension) else { throw EarthAssetExportError.invalidOverview }
        let index = try Self.checkedIndex(collection)
        let count = try index.validate(selection)
        guard count > 0 else { throw EarthPreparationError.invalidCollection }
        guard count <= EarthAssetCatalog.maximumRegions else { throw EarthAssetExportError.capacityExceeded }
        let partition = spatial ?? optimizedOverview?.pages
        var remaining = EarthAssetCatalog.maximumOverviewBytes
        var sourceTriangles = 0
        var deliveredTriangles = 0
        var payloadBytes = 0
        var offset = 0
        var models: [EarthAssetExportPlan.Model] = []
        var regionCount = 0
        do
        {
            while offset < collection.modelCount
            {
                try Task.checkCancellation()
                let batch = try await collection.models(offset: offset, limit: 256)
                guard !batch.isEmpty else { throw EarthPreparationError.sourceChanged }
                offset += batch.count
                for model in batch where selection.includes(model.id)
                {
                    try Task.checkCancellation()
                    try Self.checkBudget(model, partitioned: partition != nil)
                    let capture = try await collection.importModel(id: model.id)
                    guard capture.incompleteReason == nil, capture.geographicOrigin == collection.geographicOrigin,
                          let root = capture.sourceFiles.first(where: { $0.relativePath == capture.rootSourcePath })
                    else { throw EarthPreparationError.invalidCollection }
                    let fingerprint = EarthGLBExporter.fingerprint(capture)
                    sourceTriangles += capture.triangleCount
                    let (meshes, errors) = try Self.meshes(capture, modelID: model.id, spatial: spatial, optimized: optimizedOverview)
                    let pieces: [EarthAssetPartition]
                    if let partition
                    {
                        pieces = try EarthAssetPartition.regions(
                            meshes: meshes,
                            materials: capture.materials,
                            profile: partition,
                            textureLimit: optimizedOverview?.detailTextureDimension
                        )
                    }
                    else
                    {
                        let bounds = EarthAssetBounds(minimum: capture.bounds.minimum, maximum: capture.bounds.maximum)
                        pieces = [EarthAssetPartition(indices: Array(meshes.indices), bounds: bounds)]
                    }
                    regionCount += pieces.count
                    guard regionCount <= (optimizedOverview?.maximumRegions ?? EarthAssetCatalog.maximumRegions) else { throw EarthAssetExportError.capacityExceeded }
                    var regions: [EarthAssetPlannedRegion] = []
                    for (ordinal, piece) in pieces.enumerated()
                    {
                        // Retain stable region identity across sparse source selections.
                        let id = try Self.regionID(model.id, ordinal: ordinal, partitioned: partition != nil)
                        let region = try autoreleasepool
                        {
                            let pages = try EarthAssetRegion(
                                meshes: meshes,
                                materials: capture.materials,
                                indices: piece.indices,
                                modelID: model.id,
                                id: id,
                                profile: overview,
                                textureDimension: overviewTextureDimension,
                                overviewBudget: partition?.maximumPageBytes ?? remaining,
                                detailBudget: partition?.maximumPageBytes ?? EarthAssetCatalog.maximumPageBytes,
                                optimizedOverview: optimizedOverview,
                                meshErrors: errors
                            )
                            let record = EarthAssetCatalog.Region(
                                id: id,
                                bounds: piece.bounds,
                                sourceSHA256: fingerprint,
                                overviewErrorMeters: pages.errorMeters,
                                overview: pages.overview,
                                detail: pages.detail
                            )
                            return EarthAssetPlannedRegion(
                                modelID: model.id,
                                meshIndices: piece.indices,
                                inputVertices: piece.indices.reduce(0) { $0 + capture.meshes[$1].vertices.count },
                                record: record,
                                detailCounts: pages.detailCounts,
                                overviewCounts: pages.overviewCounts
                            )
                        }
                        if let optimizedOverview
                        {
                            deliveredTriangles += region.detailCounts.triangles
                            payloadBytes += region.record.overview.byteCount + region.record.detail.byteCount
                            guard deliveredTriangles <= optimizedOverview.maximumTriangles,
                                  payloadBytes <= optimizedOverview.maximumBytes else { throw EarthAssetExportError.capacityExceeded }
                        }
                        if partition == nil { remaining -= region.record.overview.byteCount }
                        regions.append(region)
                    }
                    models.append(.init(
                        id: model.id,
                        rootHash: EarthSourceAccess.digest(root.data),
                        fingerprint: fingerprint,
                        regions: regions,
                        attributions: capture.attributions
                    ))
                    progress(Progress(phase: .checking, completedModels: models.count, totalModels: count))
                }
            }
            try Task.checkCancellation()
            guard models.count == count else { throw EarthPreparationError.sourceChanged }
            return try EarthAssetExportPlan(
                collection: collection,
                profile: overview,
                textureDimension: overviewTextureDimension,
                spatial: spatial,
                models: models,
                optimizedOverview: optimizedOverview,
                sourceTriangleCount: sourceTriangles
            )
        }
        catch EarthAssetError.capacityExceeded { throw EarthAssetExportError.capacityExceeded }
        catch is EarthAssetError { throw EarthAssetExportError.invalidDelivery }
    }

    /// Regenerate one region at a time. Publish only after all hashes, sources,
    /// and the independent page decoder agree with the preflight plan.
    public func export(
        plan: EarthAssetExportPlan,
        directoryURL: URL,
        progress: @Sendable (Progress) -> Void = { _ in }
    ) async throws -> URL
    {
        guard !isWorking else { throw EarthCaptureError.alreadyCapturing }
        isWorking = true
        defer { isWorking = false }
        try Task.checkCancellation()
        let destination = try Self.destination(directoryURL, source: plan.collection.directoryURL, partitioned: plan.spatial != nil)
        let index = try Self.checkedIndex(plan.collection)
        let staging = destination.deletingLastPathComponent().appendingPathComponent(".earth-\(UUID().uuidString).partial")
        let manager = FileManager.default
        try manager.createDirectory(at: staging, withIntermediateDirectories: false)
        var published = false
        defer { if !published { try? manager.removeItem(at: staging) } }
        do
        {
            let files = try plan.packages.map
            { package in
                let folder = package.folder.isEmpty ? staging : staging.appendingPathComponent(package.folder, isDirectory: true)
                if !package.folder.isEmpty { try manager.createDirectory(at: folder, withIntermediateDirectories: false) }
                return EarthAcquisitionFiles(directoryURL: folder)
            }
            for (ordinal, model) in plan.models.enumerated()
            {
                try Task.checkCancellation()
                try Self.checkBudget(index.model(id: model.id), partitioned: plan.spatial != nil || plan.optimizedOverview != nil)
                let capture = try await plan.collection.importModel(id: model.id)
                guard EarthGLBExporter.fingerprint(capture) == model.fingerprint else { throw EarthPreparationError.sourceChanged }
                let (meshes, errors) = try Self.meshes(
                    capture,
                    modelID: model.id,
                    spatial: plan.spatial,
                    optimized: plan.optimizedOverview
                )
                for piece in model.regions
                {
                    try Task.checkCancellation()
                    let region = piece.record
                    guard let slot = plan.packageByRegion[region.id] else { throw EarthAssetExportError.invalidDelivery }
                    let catalog = plan.packages[slot].catalog
                    try autoreleasepool
                    {
                        let pages = try EarthAssetRegion(
                            meshes: meshes,
                            materials: capture.materials,
                            indices: piece.meshIndices,
                            modelID: model.id,
                            id: region.id,
                            profile: plan.profile,
                            textureDimension: catalog.manifest.overviewTextureDimension,
                            overviewBudget: region.overview.byteCount,
                            detailBudget: region.detail.byteCount,
                            optimizedOverview: plan.optimizedOverview,
                            meshErrors: errors
                        )
                        guard pages.errorMeters == region.overviewErrorMeters else { throw EarthAssetExportError.invalidDelivery }
                        for level in [EarthAssetCatalog.Level.overview, .detail]
                        {
                            let data = level == .overview ? pages.overview : pages.detail
                            _ = try catalog.decode(data, regionID: region.id, level: level)
                            try data.write(to: files[slot].checked(region.file(level).name), options: .withoutOverwriting)
                        }
                    }
                }
                progress(Progress(phase: .writing, completedModels: ordinal + 1, totalModels: plan.models.count))
            }
            try Task.checkCancellation()
            for (package, target) in zip(plan.packages, files)
            {
                try package.manifest.write(to: target.checked(EarthAssetCatalog.manifestName), options: .withoutOverwriting)
                let packageURL = package.folder.isEmpty ? destination : target.directoryURL
                try Self.verifyAndPreview(package, files: target, name: packageURL.deletingPathExtension().lastPathComponent)
            }
            if let inventory = plan.inventory
            {
                let root = EarthAcquisitionFiles(directoryURL: staging)
                try inventory.write(to: root.checked("areas.json"), options: .withoutOverwriting)
                let hash = try root.integrity(root.checked("areas.json", regularFile: true)).hash
                guard hash == plan.manifestSHA256 else { throw EarthAssetExportError.invalidDelivery }
            }
            try Self.verifySources(plan)
            try Task.checkCancellation()
            guard renamex_np(staging.path, destination.path, UInt32(RENAME_EXCL)) == 0
            else { throw errno == EEXIST ? EarthPreparationError.invalidDestination : EarthPreparationError.storage }
            published = true
            return destination
        }
        catch is EarthAssetError { throw EarthAssetExportError.invalidDelivery }
    }

    static func checkedIndex(_ collection: EarthPreparedCollection) throws -> EarthPreparationIndex
    {
        guard collection.state == .ready else { throw EarthPreparationError.incompleteSource }
        let index = try EarthPreparationIndex(directoryURL: collection.directoryURL)
        let current = try index.snapshot()
        guard current.state == .ready, current.sourceIdentifier == collection.sourceIdentifier,
              current.profile == collection.profile, current.geographicOrigin == collection.geographicOrigin,
              current.modelCount == collection.modelCount, current.coversEntireSource == collection.coversEntireSource
        else { throw EarthPreparationError.sourceChanged }
        return index
    }

    static func regionID(_ modelID: Int, ordinal: Int, partitioned: Bool) throws -> Int
    {
        guard modelID > 0, UInt32(exactly: modelID) != nil else { throw EarthAssetExportError.capacityExceeded }
        guard partitioned else { return modelID }
        let id = (modelID - 1) * EarthAssetCatalog.maximumRegions + ordinal + 1
        guard UInt32(exactly: id) != nil else { throw EarthAssetExportError.capacityExceeded }
        return id
    }

    static func meshes(
        _ capture: EarthCapture,
        modelID: Int,
        spatial: EarthAssetSpatialProfile?,
        optimized: EarthAssetOverviewProfile?
    ) throws -> ([EarthMesh], [Float])
    {
        guard let optimized
        else
        {
            if spatial != nil { return (try capture.meshes.map(EarthAssetPartition.compact), []) }
            return (capture.meshes, [])
        }
        var meshes: [EarthMesh] = []
        var errors: [Float] = []
        for mesh in capture.meshes
        {
            guard capture.materials.indices.contains(mesh.materialIndex) else { throw EarthPreparationError.invalidCollection }
            let material = capture.materials[mesh.materialIndex]
            guard material.isUnlit, material.alphaMode == .opaque
            else { throw EarthAssetExportError.unsupportedMaterial(modelID: modelID, meshID: mesh.id) }
            let reduced = try EarthMeshOptimization.optimize(
                mesh,
                material: material,
                options: EarthExportOptions(includeNormals: false),
                profile: optimized.geometry,
                overviewCopy: true
            )
            meshes.append(reduced.mesh)
            errors.append(reduced.error)
        }
        return (meshes, errors)
    }

    static func checkBudget(_ model: EarthPreparedModel, partitioned: Bool) throws
    {
        let estimate = model.estimate
        let limit = EarthAssetCatalog.maximumPageBytes
        guard model.sourceByteCount <= limit, estimate.vertexCount <= limit / EarthAssetPage.vertexStride,
              estimate.indexCount <= limit / 4, estimate.decodedTextureBytes <= limit,
              estimate.largestTextureDimension <= 16384 else { throw EarthAssetExportError.capacityExceeded }
        if !partitioned, estimate.vertexCount * EarthAssetPage.vertexStride + estimate.indexCount * 4 + estimate.decodedTextureBytes > limit
        { throw EarthAssetExportError.capacityExceeded }
    }

    static func destination(_ url: URL, source: URL, partitioned: Bool) throws -> URL
    {
        guard url.isFileURL, partitioned ? url.pathExtension.isEmpty : url.pathExtension.lowercased() == "messearth"
        else { throw EarthPreparationError.invalidDestination }
        return try checkedDestination(url, source: source)
    }

    static func checkedDestination(_ url: URL, source: URL) throws -> URL
    {
        var parent = url.deletingLastPathComponent().standardizedFileURL.resolvingSymlinksInPath()
        let destination = parent.appendingPathComponent(url.lastPathComponent, isDirectory: true)
        try EarthPreparedCollectionFiles.validateDestination(destination, outside: source)
        let manager = FileManager.default
        guard !manager.fileExists(atPath: destination.path) else { throw EarthPreparationError.invalidDestination }
        while parent.path != "/"
        {
            guard !manager.fileExists(atPath: parent.appendingPathComponent("preparation.sqlite").path),
                  !manager.fileExists(atPath: parent.appendingPathComponent("acquisition.sqlite").path),
                  !["messearth", "messearthcompact"].contains(parent.pathExtension.lowercased()) else { throw EarthPreparationError.invalidDestination }
            parent.deleteLastPathComponent()
        }
        return destination
    }

    static func verifyAndPreview(_ package: EarthAssetPackagePlan, files: EarthAcquisitionFiles, name: String) throws
    {
        let manifest = try files.integrity(files.checked(EarthAssetCatalog.manifestName, regularFile: true))
        guard manifest.hash == package.catalog.sha256 else { throw EarthAssetExportError.invalidDelivery }
        let catalog = package.catalog
        let preview = EarthAssetPreviewWriter(bounds: catalog.bounds)
        var draws = 0
        for region in catalog.manifest.regions
        {
            try Task.checkCancellation()
            for level in [EarthAssetCatalog.Level.overview, .detail]
            {
                let file = region.file(level)
                let url = try files.checked(file.name, regularFile: true)
                if level == .detail, catalog.manifest.neighborhood == nil
                {
                    let actual = try files.integrity(url)
                    guard actual.bytes == file.byteCount, actual.hash == file.sha256 else { throw EarthAssetExportError.invalidDelivery }
                    continue
                }
                let input = try FileHandle(forReadingFrom: url)
                defer { try? input.close() }
                let bytes = try input.read(upToCount: file.byteCount + 1) ?? Data()
                let page = try catalog.decode(bytes, regionID: region.id, level: level)
                if level == .overview { try preview.draw(page) }
                draws += page.draws.count
                if catalog.manifest.neighborhood != nil, draws > 8192 { throw EarthAssetExportError.capacityExceeded }
            }
        }
        try preview.write(name: name, catalog: catalog, files: files)
    }

    static func verifySources(_ plan: EarthAssetExportPlan) throws
    {
        let index = try checkedIndex(plan.collection)
        for model in plan.models
        {
            try Task.checkCancellation()
            try verifyModel(index, id: model.id, rootHash: model.rootHash)
        }
    }

    static func verifyModel(_ index: EarthPreparationIndex, id: Int, rootHash: String) throws
    {
        let root = try index.model(id: id).rootSourceURL
        guard try index.files.integrity(root).hash == rootHash else { throw EarthPreparationError.sourceChanged }
        try index.forEachAsset(modelID: id)
        { asset in
            let path = "models/model-\(id)/tiles/\(asset.id).glb"
            let actual = try index.files.integrity(index.files.checked(path, regularFile: true))
            guard actual.bytes == asset.bytes, actual.hash == asset.hash else { throw EarthPreparationError.sourceChanged }
        }
    }
}
