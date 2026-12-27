import Foundation

/// Cardinal grid edges shared by elevation smoothing and wireframe generation.
/// Only complete cells contribute links. A missing corner stays a hole.
struct EarthHeightfieldConnections: Sendable
{
    // Neighbor indices in north, east, south, west order.
    private(set) var links = [SIMD4<UInt32>]()
    private(set) var edges = 0

    mutating func addNode()
    {
        links.append(SIMD4(repeating: .max))
    }

    mutating func addCell(_ a: UInt32, _ b: UInt32, _ c: UInt32, _ d: UInt32)
    {
        connect(a, b, side: 1)
        connect(c, d, side: 1)
        connect(a, c, side: 2)
        connect(b, d, side: 2)
    }

    private mutating func connect(_ start: UInt32, _ end: UInt32, side: Int)
    {
        guard links[Int(start)][side] == .max else { return }
        links[Int(start)][side] = end
        links[Int(end)][(side + 2) % 4] = start
        edges += 1
    }

    /// A simultaneous update keeps each edge's contribution symmetric.
    /// Missing neighbors keep their weight at the center, preserving flat
    /// surfaces and the mean elevation of each connected component.
    func smooth(_ positions: inout [SIMD3<Float>], strength: EarthHeightfieldSettings.Smoothing) throws
    {
        var current = [Double]()
        current.reserveCapacity(positions.count)
        for i in positions.indices
        {
            if i.isMultiple(of: 4096) { try Task.checkCancellation() }
            current.append(Double(positions[i].y))
        }
        var next = [Double](repeating: 0, count: current.count)
        for _ in 0 ..< strength.passes
        {
            for i in links.indices
            {
                if i.isMultiple(of: 4096) { try Task.checkCancellation() }
                let center = current[i]
                let neighbors = links[i]
                var change = 0.0
                for side in 0 ..< 4 where neighbors[side] != .max
                {
                    change += current[Int(neighbors[side])] - center
                }
                next[i] = center + change / 8
            }
            swap(&current, &next)
        }
        for i in positions.indices
        {
            if i.isMultiple(of: 4096) { try Task.checkCancellation() }
            positions[i].y = Float(current[i])
        }
    }
}
