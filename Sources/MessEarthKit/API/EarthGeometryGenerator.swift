import Foundation

/// Optional generation for exports derived from a prepared capture. Exporters
/// create a fresh worker for each operation. Readers need only the file format.
public protocol EarthGeometryGenerator: Sendable
{
    func sampler(request: EarthDownloadRequest, profile: EarthUSDZOptimizationProfile) throws -> EarthGeometrySampler
    func ground(request: EarthDownloadRequest, elevation: Float, longEdge: Int) throws -> any EarthGroundProjection
    func voxelGrid(request: EarthDownloadRequest, settings: EarthVoxelGridSettings) throws -> any EarthCityVoxelGrid
}

/// The exporter owns this worker. It streams one validated mesh at a time
/// and finishes sampling before transferring the immutable plan.
public struct EarthGeometrySampler
{
    public enum Result: Sendable
    {
        case surface(EarthGeneratedSurface)
        case buildings(any EarthGeneratedBuildings)
    }

    let consume: (EarthMesh, EarthMaterial) throws -> Void
    let finish: () throws -> Result

    public init(consume: @escaping (EarthMesh, EarthMaterial) throws -> Void, finish: @escaping () throws -> Result)
    {
        self.consume = consume
        self.finish = finish
    }
}

/// Geometry and budget for one generated USDZ. Each write creates its own
/// renderer so plans can be reused without sharing mutable projection buffers.
public struct EarthGeneratedSurface: Sendable
{
    public enum Kind: Sendable
    {
        case points(Int)
        case voxels(Int)
        case heightfield(wireNodes: Int?, contourSegments: Int?)
    }

    public struct Renderer
    {
        let consume: ((EarthMesh, EarthMaterial) throws -> Void)?
        let finish: () throws -> Void
        let layer: (Int) throws -> (EarthMesh, EarthMaterial)

        public init(
            consume: ((EarthMesh, EarthMaterial) throws -> Void)? = nil,
            finish: @escaping () throws -> Void = {},
            layer: @escaping (Int) throws -> (EarthMesh, EarthMaterial)
        )
        {
            self.consume = consume
            self.finish = finish
            self.layer = layer
        }
    }

    let kind: Kind
    let layerCount: Int
    let estimate: EarthCaptureGeometryEstimate
    let renderer: @Sendable (URL) throws -> Renderer

    public init(kind: Kind, layerCount: Int, estimate: EarthCaptureGeometryEstimate, renderer: @escaping @Sendable (URL) throws -> Renderer)
    {
        self.kind = kind
        self.layerCount = layerCount
        self.estimate = estimate
        self.renderer = renderer
    }
}

/// A fitted selection. Mesh indices are zero-based, metadata IDs are one-based.
public protocol EarthGeneratedBuildings: Sendable
{
    var count: Int { get }
    var vertexCount: Int { get }
    var triangleCount: Int { get }
    var ground: Float { get }
    var incomplete: Int { get }
    var material: EarthMaterial { get }
    var wireframeRecords: Data { get }
    func groupID(_ index: Int) -> Int?
    func dimensions(_ index: Int) -> (width: Int, height: Int)
    func mesh(_ index: Int, mapped: Bool) -> EarthMesh
    func wireframe(id: Int, members: [Int], individual: Bool, style: EarthUSDZWireframeSettings) throws -> EarthMesh
    func bake(staging: URL, coverage: EarthUSDZOptimizationProfile.BuildingCoverage) -> any EarthProjectionBake
}

/// Projection tiles are in top-left pixel coordinates. The crop is x, y,
/// width and height before the filtering border is added to the image.
public protocol EarthGroundProjection: Sendable
{
    var width: Int { get }
    var height: Int { get }
    func mesh(id: Int, crop: SIMD4<Int>?, border: Int) -> EarthMesh
    func bake(staging: URL, extendNearest: Bool) -> any EarthProjectionBake
}

/// Synchronous, worker-confined projection of a second pass over the source.
/// Temporary files must stay in the supplied staging directory.
public protocol EarthProjectionBake: AnyObject
{
    var material: EarthMaterial { get }
    var hasSamples: Bool { get }
    var observedGroundPixels: Int { get }
    var lowCoverageFaceCount: Int { get }
    func consume(_ mesh: EarthMesh, material: EarthMaterial) throws
    func pixels(id: Int) throws -> Data
    func texture(id: Int) throws -> EarthTexture
}

/// A single city export owns the grid and requests one region at a time.
/// Page encoding, validation and publication stay with the asset exporter.
public protocol EarthCityVoxelGrid: AnyObject
{
    func consume(_ mesh: EarthMesh, material: EarthMaterial) throws
    func forEachCell(_ visit: (SIMD3<Int32>) throws -> Void) throws
    func region(cells: [SIMD3<Int32>]) throws -> any EarthCityVoxelRegion
}

public protocol EarthCityVoxelRegion
{
    var minimum: SIMD3<Float> { get }
    var maximum: SIMD3<Float> { get }
    func mesh(stride: Int32, sampled: Bool) throws -> (vertices: [(SIMD3<Float>, SIMD4<Float>)], indices: [UInt32])
}
