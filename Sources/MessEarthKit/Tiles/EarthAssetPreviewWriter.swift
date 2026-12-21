internal import MessEarthAssetKit
import CoreGraphics
import Foundation
import ImageIO
import simd
import UniformTypeIdentifiers

/// Stream verified overview pages through a small orthographic depth buffer.
/// This also works in command-line exports without a window or a GPU.
final class EarthAssetPreviewWriter
{
    private static let width = EarthAssetPreview.width
    private static let height = EarthAssetPreview.height
    private let center: SIMD3<Float>
    private let axes: simd_float3x3
    private let scale: Float
    private var pixels = [SIMD4<UInt8>](repeating: .zero, count: width * height)
    private var depth = [Float](repeating: -.infinity, count: width * height)

    init(bounds: EarthAssetBounds)
    {
        let extent = bounds.maximum - bounds.minimum
        center = bounds.minimum + extent * 0.5
        let eye = simd_normalize(extent.x >= extent.z ? SIMD3<Float>(0.28, 1.15, 1) : SIMD3<Float>(1, 1.15, -0.28))
        let right = simd_normalize(simd_cross(SIMD3<Float>(0, 1, 0), eye))
        let down = simd_cross(right, eye)
        axes = simd_float3x3(rows: [right, down, eye])
        scale = 0.92 * min(
            Float(Self.width) / max(simd_dot(abs(right), extent), 0.001),
            Float(Self.height) / max(simd_dot(abs(down), extent), 0.001)
        )
    }

    private struct Vertex
    {
        let point: SIMD3<Float>
        let uv: SIMD2<Float>
        let color: SIMD3<Float>
    }

    func draw(_ page: EarthAssetPage) throws
    {
        try page.bytes.withUnsafeBytes
        { (bytes: UnsafeRawBufferPointer) in
            guard let base = bytes.baseAddress else { throw EarthAssetExportError.invalidDelivery }
            let offset = SIMD3<Float>(Float(Self.width) * 0.5, Float(Self.height) * 0.5, 0)
            for draw in page.draws
            {
                try Task.checkCancellation()
                let source = base.advanced(by: draw.vertices.lowerBound).assumingMemoryBound(to: Float.self)
                let indices = base.advanced(by: draw.indices.lowerBound).assumingMemoryBound(to: UInt32.self)
                let image = base.advanced(by: draw.pixels.lowerBound).assumingMemoryBound(to: UInt8.self)
                let factor = SIMD3(draw.baseColor.x, draw.baseColor.y, draw.baseColor.z)
                var vertices: [Vertex] = []
                vertices.reserveCapacity(draw.vertexCount)
                for i in 0 ..< draw.vertexCount
                {
                    let v = source.advanced(by: i * 9)
                    let projected = axes * (SIMD3(v[0], v[1], v[2]) - center) * scale + offset
                    guard projected.x.isFinite, projected.y.isFinite, projected.z.isFinite
                    else { throw EarthAssetExportError.invalidDelivery }
                    vertices.append(Vertex(point: projected, uv: SIMD2(v[3], v[4]), color: factor * SIMD3(v[5], v[6], v[7])))
                }
                for i in 0 ..< draw.triangleCount
                {
                    if i.isMultiple(of: 4096) { try Task.checkCancellation() }
                    let index = indices.advanced(by: i * 3)
                    rasterize(vertices[Int(index[0])], vertices[Int(index[1])], vertices[Int(index[2])], draw: draw, image: image)
                }
            }
        }
    }

    private func rasterize(_ a: Vertex, _ b: Vertex, _ c: Vertex, draw: EarthAssetPage.Draw, image: UnsafePointer<UInt8>)
    {
        let ab = b.point - a.point
        let ac = c.point - a.point
        let area = ab.x * ac.y - ab.y * ac.x
        guard abs(area) > 0.000001, area < 0 || draw.isDoubleSided else { return }
        let lo = simd_min(a.point, simd_min(b.point, c.point))
        let hi = simd_max(a.point, simd_max(b.point, c.point))
        let left = max(0, Int(ceil(lo.x - 0.5)))
        let right = min(Self.width - 1, Int(floor(hi.x - 0.5)))
        let top = max(0, Int(ceil(lo.y - 0.5)))
        let bottom = min(Self.height - 1, Int(floor(hi.y - 0.5)))
        guard left <= right, top <= bottom else { return }
        for y in top ... bottom
        {
            let dy = Float(y) + 0.5 - a.point.y
            for x in left ... right
            {
                let dx = Float(x) + 0.5 - a.point.x
                let v = (dx * ac.y - dy * ac.x) / area
                let w = (ab.x * dy - ab.y * dx) / area
                let u = 1 - v - w
                guard u >= 0, v >= 0, w >= 0 else { continue }
                let index = y * Self.width + x
                let z = a.point.z + ab.z * v + ac.z * w
                guard z > depth[index] else { continue }
                depth[index] = z
                var color = a.color * u + b.color * v + c.color * w
                if let sampler = draw.sampler
                {
                    let uv = a.uv * u + b.uv * v + c.uv * w
                    let tx = Self.texel(uv.x, size: draw.width, wrap: sampler.wrapS)
                    let ty = Self.texel(uv.y, size: draw.height, wrap: sampler.wrapT)
                    let texel = image.advanced(by: 4 * (ty * draw.width + tx))
                    color *= SIMD3(Self.linear[Int(texel[0])], Self.linear[Int(texel[1])], Self.linear[Int(texel[2])])
                }
                pixels[index] = SIMD4(Self.sRGB(color.x), Self.sRGB(color.y), Self.sRGB(color.z), 255)
            }
        }
    }

    private static func texel(_ value: Float, size: Int, wrap: EarthAssetPage.Sampler.Wrap) -> Int
    {
        guard value.isFinite else { return 0 }
        let coordinate: Float
        switch wrap
        {
            case .clamp: coordinate = min(1, max(0, value))
            case .repeatTexture: coordinate = value - floor(value)
            case .mirroredRepeat: coordinate = 1 - abs(abs(value.truncatingRemainder(dividingBy: 2)) - 1)
        }
        return min(size - 1, Int(coordinate * Float(size)))
    }

    private static let linear: [Float] = (0 ... 255).map
    { byte in
        let x = Float(byte) / 255
        return x <= 0.04045 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4)
    }

    private static func sRGB(_ value: Float) -> UInt8
    {
        let x = min(1, max(0, value))
        let encoded = x <= 0.0031308 ? 12.92 * x : 1.055 * pow(x, 1 / 2.4) - 0.055
        return UInt8(clamping: Int((encoded * 255).rounded()))
    }

    func write(name: String, catalog: EarthAssetCatalog, files: EarthAcquisitionFiles) throws
    {
        let pair = try encode(name: name, catalog: catalog)
        try files.write(pair.thumbnail, to: EarthAssetPreview.thumbnailName)
        try files.write(pair.metadata, to: EarthAssetPreview.metadataName)
    }

    func encode(name: String, catalog: EarthAssetCatalog) throws -> (metadata: Data, thumbnail: Data)
    {
        try Task.checkCancellation()
        let data = pixels.withUnsafeBytes { Data($0) }
        let png = NSMutableData()
        guard let provider = CGDataProvider(data: data as CFData),
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let image = CGImage(
                  width: Self.width,
                  height: Self.height,
                  bitsPerComponent: 8,
                  bitsPerPixel: 32,
                  bytesPerRow: Self.width * 4,
                  space: space,
                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
                  provider: provider,
                  decode: nil,
                  shouldInterpolate: true,
                  intent: .defaultIntent
              ),
              let destination = CGImageDestinationCreateWithData(png, UTType.png.identifier as CFString, 1, nil)
        else { throw EarthAssetExportError.invalidDelivery }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw EarthAssetExportError.invalidDelivery }
        let preview = try EarthAssetPreview(name: name, catalog: catalog, thumbnail: png as Data)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let metadata = try encoder.encode(preview)
        guard metadata.count <= EarthAssetPreview.maximumMetadataBytes else { throw EarthAssetExportError.capacityExceeded }
        return (metadata, png as Data)
    }
}
