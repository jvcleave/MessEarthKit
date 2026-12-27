import Foundation
import simd

/// Worker-local orthographic baking. Source models arrive once, as their
/// fingerprints are checked. Only recently used depth/color buffers stay live.
final class EarthBuildingBake
{
    private let coverage: EarthUSDZOptimizationProfile.BuildingCoverage
    var material: EarthMaterial
    {
        // Quick Look reads the mask reliably when color and opacity share
        // the diffuse texture. Preserve the unlit path for solid deliveries.
        EarthMaterial(name: "Baked building", baseColor: SIMD4(repeating: 1), baseColorTexture: nil, metallic: 0, roughness: 1, isUnlit: !coverage.usesMask, isDoubleSided: false, alphaMode: coverage.usesMask ? .mask : .opaque, alphaCutoff: 0.5)
    }

    private static let neutral = SIMD4<UInt8>(215, 219, 223, 255)

    private struct Sample
    {
        var distance = Float.infinity
        var color = neutral
    }

    private final class Canvas
    {
        var samples: [Sample]
        var access = 0
        var dirty = false
        init(_ count: Int) { samples = Array(repeating: Sample(), count: count) }
    }

    private let layouts: [EarthBuildingAtlas]
    private let staging: URL
    private let capacity: Int
    private var live: [Int: Canvas] = [:]
    private var spilled = Set<Int>()
    private var clock = 0
    private(set) var lowCoverageFaceCount = 0
    private(set) var hasSamples = false
    private(set) var observedGroundPixels = 0

    init(layouts: [EarthBuildingAtlas], staging: URL, coverage: EarthUSDZOptimizationProfile.BuildingCoverage, capacity: Int = 32)
    {
        self.layouts = layouts
        self.staging = staging
        self.coverage = coverage
        self.capacity = max(capacity, 1)
    }

    private func url(_ id: Int) -> URL { staging.appendingPathComponent("bake-\(id).bin") }

    private func canvas(_ id: Int) throws -> Canvas
    {
        clock += 1
        if let cached = live[id]
        {
            cached.access = clock
            return cached
        }
        if live.count >= capacity, let (key, victim) = live.min(by: { $0.value.access < $1.value.access })
        {
            if victim.dirty
            {
                try victim.samples.withUnsafeBytes { try Data($0).write(to: url(key)) }
                spilled.insert(key)
            }
            live[key] = nil
        }
        let result = Canvas(layouts[id].width * layouts[id].height)
        if spilled.contains(id)
        {
            let bytes = try Data(contentsOf: url(id))
            try result.samples.withUnsafeMutableBytes
            { buffer in
                guard bytes.count == buffer.count else { throw EarthUSDZExportError.storage }
                bytes.copyBytes(to: buffer)
            }
        }
        result.access = clock
        live[id] = result
        return result
    }

    func consume(_ mesh: EarthMesh, material: EarthMaterial) throws
    {
        var low = SIMD3<Float>(repeating: .infinity), high = -low
        for vertex in mesh.vertices
        {
            low = simd_min(low, vertex.position)
            high = simd_max(high, vertex.position)
        }
        let candidates = layouts.indices.filter { !any(layouts[$0].maximum .< low) && !any(layouts[$0].minimum .> high) }
        guard !candidates.isEmpty else { return }
        guard material.alphaMode != .blend
        else
        { throw EarthUSDZExportError.unsupportedAppearance("Texture baking requires opaque or alpha-masked source surfaces.") }
        let texture = material.baseColorTexture
        let data = try texture?.decodedRGBA8() ?? Data()
        try data.withUnsafeBytes
        { bytes in
            let pixels = bytes.bindMemory(to: UInt8.self)
            for id in candidates
            {
                try Task.checkCancellation()
                let layout = layouts[id]
                var target: Canvas?
                let indices = mesh.triangleIndices
                for i in stride(from: 0, to: indices.count, by: 3)
                {
                    if i.isMultiple(of: 3072) { try Task.checkCancellation() }
                    let a = mesh.vertices[Int(indices[i])], b = mesh.vertices[Int(indices[i + 1])], c = mesh.vertices[Int(indices[i + 2])]
                    let minimum = simd_min(a.position, simd_min(b.position, c.position))
                    let maximum = simd_max(a.position, simd_max(b.position, c.position))
                    guard !any(maximum .< layout.minimum), !any(minimum .> layout.maximum) else { continue }
                    let normal = simd_cross(b.position - a.position, c.position - a.position)
                    let length = simd_length(normal)
                    guard length > 0, length.isFinite else { continue }
                    if target == nil { target = try canvas(id) }
                    guard let target else { throw EarthUSDZExportError.storage }
                    for face in layout.faces where face.normal.y >= 0
                    {
                        let facing = simd_dot(normal, face.normal)
                        guard (material.isDoubleSided ? abs(facing) : facing) >= layout.minimumFacing * length else { continue }
                        try project(a, b, c, face: face, layout: layout, target: target, pixels: pixels, material: material)
                    }
                }
            }
        }
    }

    private func project(_ a: EarthVertex, _ b: EarthVertex, _ c: EarthVertex, face: EarthBuildingAtlas.Face, layout: EarthBuildingAtlas, target: Canvas, pixels: UnsafeBufferPointer<UInt8>, material: EarthMaterial) throws
    {
        let width = layout.width, outwardReach = layout.outwardReach
        let topmost = layout.overhead == .heightfield
        let p = face.project(a.position), q = face.project(b.position), r = face.project(c.position)
        let low = simd_min(p, simd_min(q, r)), high = simd_max(p, simd_max(q, r))
        guard high.z >= -face.reach, low.z <= outwardReach else { return }
        let left = max(0, ceil(low.x - 0.5)), right = min(Float(face.width - 1), floor(high.x - 0.5))
        let top = max(0, ceil(low.y - 0.5)), bottom = min(Float(face.height - 1), floor(high.y - 0.5))
        let ab = q - p, ac = r - p
        let area = ab.x * ac.y - ab.y * ac.x
        guard left <= right, top <= bottom, abs(area) > 1e-8, area.isFinite else { return }
        for y in Int(top) ... Int(bottom)
        {
            if y.isMultiple(of: 32) { try Task.checkCancellation() }
            let dy = Float(y) + 0.5 - p.y
            for x in Int(left) ... Int(right)
            {
                let dx = Float(x) + 0.5 - p.x
                let v = (dx * ac.y - dy * ac.x) / area
                let w = (ab.x * dy - ab.y * dx) / area
                let u = 1 - v - w
                guard u >= -1e-5, v >= -1e-5, w >= -1e-5 else { continue }
                let distance = p.z + v * ab.z + w * ac.z
                let index = (face.y + y) * width + face.x + x
                // For a heightfield, higher source elevations win even below local zero.
                // Fitted box and street faces still prefer the closest surface.
                let depth = topmost ? -distance : abs(distance)
                guard distance >= -face.reach, distance <= outwardReach, depth < target.samples[index].distance else { continue }
                var color = material.baseColor * (a.color * u + b.color * v + c.color * w)
                if let texture = material.baseColorTexture
                {
                    let uv = a.textureCoordinate * u + b.textureCoordinate * v + c.textureCoordinate * w
                    guard uv.x.isFinite, uv.y.isFinite else { throw EarthUSDZExportError.sourceChanged }
                    color *= Self.sample(texture, uv: uv, pixels: pixels)
                }
                if material.alphaMode == .mask, color.w < material.alphaCutoff { continue }
                target.samples[index] = Sample(distance: depth, color: SIMD4(Self.encode(color.x), Self.encode(color.y), Self.encode(color.z), 255))
                target.dirty = true
            }
        }
    }

    private static let linear: [Float] = (0 ... 255).map
    { byte in
        let x = Float(byte) / 255
        return x <= 0.04045 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4)
    }

    static func encode(_ value: Float) -> UInt8
    {
        let x = min(1, max(0, value))
        let encoded = x <= 0.0031308 ? 12.92 * x : 1.055 * pow(x, 1 / 2.4) - 0.055
        return UInt8(clamping: Int((encoded * 255).rounded()))
    }

    static func surfaceColor(_ u: EarthVertex, _ v: EarthVertex, _ w: EarthVertex, weights t: SIMD3<Float>, material: EarthMaterial, texture: EarthTexture?, pixels: UnsafeBufferPointer<UInt8>) throws -> SIMD3<Float>?
    {
        let tint = u.color * t.x + v.color * t.y + w.color * t.z
        var color = material.baseColor * tint
        if let texture
        {
            let uv = u.textureCoordinate * t.x + v.textureCoordinate * t.y + w.textureCoordinate * t.z
            guard uv.x.isFinite, uv.y.isFinite else { throw EarthUSDZExportError.sourceChanged }
            color *= EarthBuildingBake.sample(texture, uv: uv, pixels: pixels)
        }
        if material.alphaMode == .mask && color.w < material.alphaCutoff { return nil }
        guard color.x.isFinite, color.y.isFinite, color.z.isFinite else { throw EarthUSDZExportError.sourceChanged }
        return SIMD3(color.x, color.y, color.z)
    }

    static func sample(_ image: EarthTexture, uv: SIMD2<Float>, pixels: UnsafeBufferPointer<UInt8>) -> SIMD4<Float>
    {
        func coordinate(_ t: Float, _ extent: Int, _ wrap: EarthTextureWrap) -> Float
        {
            let value: Float
            switch wrap
            {
                case .clampToEdge: value = min(1, max(0, t))
                case .repeatTexture: value = t - floor(t)
                case .mirroredRepeat: value = 1 - abs(abs(t.truncatingRemainder(dividingBy: 2)) - 1)
            }
            return value * Float(extent) - 0.5
        }
        func address(_ i: Int, _ extent: Int, _ wrap: EarthTextureWrap) -> Int
        { wrap == .repeatTexture ? (i + extent) % extent : min(extent - 1, max(0, i)) }
        func pixel(_ x: Int, _ y: Int) -> SIMD4<Float>
        {
            let index = 4 * (address(y, image.height, image.wrapT) * image.width + address(x, image.width, image.wrapS))
            return SIMD4(linear[Int(pixels[index])], linear[Int(pixels[index + 1])], linear[Int(pixels[index + 2])], Float(pixels[index + 3]) / 255)
        }
        let s = coordinate(uv.x, image.width, image.wrapS), t = coordinate(uv.y, image.height, image.wrapT)
        if image.usesNearestMagnification { return pixel(Int(floor(s + 0.5)), Int(floor(t + 0.5))) }
        let x = Int(floor(s)), y = Int(floor(t))
        let fx = s - Float(x), fy = t - Float(y)
        let top = pixel(x, y) * (1 - fx) + pixel(x + 1, y) * fx
        let bottom = pixel(x, y + 1) * (1 - fx) + pixel(x + 1, y + 1) * fx
        return top * (1 - fy) + bottom * fy
    }

    func pixels(id: Int) throws -> Data
    {
        try Task.checkCancellation()
        let layout = layouts[id]
        let canvas = try canvas(id)
        defer { live[id] = nil }
        let pad = layout.overhead != nil ? 0 : EarthBuildingAtlas.gutter
        var colors = canvas.samples.map { $0.distance.isFinite || !coverage.usesMask ? $0.color : .zero }
        for face in layout.faces where face.normal.y >= 0
        {
            let mask = face.normal.y > 0 ? try layout.roofMask() : nil
            var observed = 0, eligible = 0
            let start = face.y * layout.width + face.x
            for y in 0 ..< face.height
            {
                try Task.checkCancellation()
                let row = start + y * layout.width
                for x in 0 ..< face.width
                {
                    if mask?[y * face.width + x] == false
                    {
                        canvas.samples[row + x] = Sample()
                        colors[row + x] = coverage.usesMask ? .zero : Self.neutral
                        continue
                    }
                    eligible += 1
                    if canvas.samples[row + x].distance.isFinite { observed += 1 }
                }
            }
            if layout.overhead == .street { observedGroundPixels = observed }
            if observed > 0 { hasSamples = true }
            if observed * 2 < eligible { lowCoverageFaceCount += 1 }
            if coverage != .neutral, observed > 0, observed < face.width * face.height
            {
                if coverage == .extendNearest
                {
                    try EarthBuildingMask.extendNearest(to: &colors, face: face, stride: layout.width)
                    { canvas.samples[$0].distance.isFinite }
                }
                else
                { try EarthBuildingMask.apply(to: &colors, face: face, stride: layout.width, fillHoles: coverage == .fillSmallHoles) }
            }
            if pad == 0 { continue }
            // Extend the finished color and alpha into the island's own gutter.
            for y in -pad ..< face.height + pad
            {
                let sy = min(max(y, 0), face.height - 1)
                for x in -pad ..< face.width + pad where y != sy || x < 0 || x >= face.width
                {
                    let sx = min(max(x, 0), face.width - 1)
                    colors[start + y * layout.width + x] = colors[start + sy * layout.width + sx]
                }
            }
        }
        return colors.withUnsafeBytes { Data($0) }
    }

    func texture(id: Int) throws -> EarthTexture
    {
        let layout = layouts[id]
        let bytes = try pixels(id: id)
        let png = try EarthTextureRaster.png(pixels: bytes, outputWidth: layout.width, outputHeight: layout.height)
        return EarthTexture(encodedImage: png, mimeType: "image/png", width: layout.width, height: layout.height, wrapS: .clampToEdge, wrapT: .clampToEdge, usesNearestMagnification: false, usesNearestMinification: false, mipmapFilter: .none)
    }
}
