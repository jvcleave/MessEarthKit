import Foundation
import simd

/// Format constants shared by the writer and reader. Existing archives
/// can be opened without installing a geometry generator.
enum EarthGeneratedFormat
{
    static let boxesPerLayer = 4096
    static let archiveCapacity = (Int(UInt16.max) - 2) / 2 * boxesPerLayer
    static let frameTriangles = 144
    static let paletteSide = 128
    static let batch = paletteSide * paletteSide
    static let gridPaletteSide = 512
    static let contourWidth = paletteSide * 2
    static let terraceVertices = 1048576

    static func terraceName(layer: Int) -> String { "Terraced Heightfield \(layer + 1)" }
    static func contourName(layer: Int) -> String { "Contour Lines \(layer + 1)" }
    static func gridName(layer: Int) -> String { "Heightfield Grid \(layer + 1)" }
    static func pointName(layer: Int) -> String { "Point Cloud \(layer + 1)" }

    static func validateFrames(_ records: Data) throws
    {
        try records.withUnsafeBytes
        { bytes in
            for offset in stride(from: 0, to: records.count, by: 32)
            {
                func value(_ i: Int) -> Float
                { Float(bitPattern: UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: offset + i * 4, as: UInt32.self))) }
                let axis = SIMD2(value(6), value(7))
                guard (0 ..< 8).allSatisfy({ value($0).isFinite }),
                      min(value(3), value(4), value(5)) > 0, abs(simd_length_squared(axis) - 1) < 0.00001
                else { throw EarthUSDZExportError.sourceChanged }
            }
        }
    }
}
