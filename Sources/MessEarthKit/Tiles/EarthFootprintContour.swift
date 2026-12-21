import Foundation
import simd

/// Sum the oriented edges of horizontal runs. Shared sides, including
/// tile seams, cancel. Never allocate a second grid for a sparse mass.
struct EarthFootprintContour
{
    typealias Point = SIMD2<Double>
    private typealias Corner = SIMD2<Int>
    private var rows: [Int: [Int: Int]] = [:]
    private var columns: [Int: [Int: Int]] = [:]

    mutating func append(left: Int, right: Int, row: Int)
    {
        for (x, sign) in [(left, 1), (right + 1, -1)]
        {
            rows[row, default: [:]][x, default: 0] += sign
            rows[row + 1, default: [:]][x, default: 0] -= sign
            columns[x, default: [:]][row, default: 0] -= sign
            columns[x, default: [:]][row + 1, default: 0] += sign
        }
    }

    private static let invalid = EarthUSDZExportError.requirements(["Could not close the inferred footprint or its courtyard. Try a different capture area."])

    func rings() throws -> [[Point]]
    {
        var edges: [Corner: [Corner]] = [:]
        for horizontal in [true, false]
        {
            let lines = horizontal ? rows : columns
            for (line, events) in lines
            {
                try Task.checkCancellation()
                var winding = 0
                var previous = Corner.zero
                for i in events.keys.sorted() where events[i] != 0
                {
                    let next = horizontal ? Corner(i, line) : Corner(line, i)
                    if winding > 0 { edges[previous, default: []].append(next) }
                    if winding < 0 { edges[next, default: []].append(previous) }
                    winding += events[i, default: 0]
                    previous = next
                }
            }
        }
        var result: [[Point]] = []
        let ordered = edges.keys.sorted { $0.y == $1.y ? $0.x < $1.x : $0.y < $1.y }
        let pinches = Set(ordered.filter { edges[$0]?.count == 2 })
        // Start on an edge and return to that directed edge. At a diagonal
        // contact turn around the occupied cell and bevel the shared corner.
        for start in ordered
        {
            while let first = edges[start]?.first
            {
                var ring: [Point] = []
                var a = start, b = first
                repeat
                {
                    if ring.count.isMultiple(of: 256) { try Task.checkCancellation() }
                    let p = Point(b)
                    guard let choices = edges[b], var next = choices.first else { throw Self.invalid }
                    if pinches.contains(b)
                    {
                        let incoming = simd_normalize(p - Point(a))
                        guard let turn = choices.first(where: { Self.cross(.zero, incoming, Point($0) - p) > 0 }) else { throw Self.invalid }
                        next = turn
                        ring += [p - incoming * 0.25, p + simd_normalize(Point(next) - p) * 0.25]
                    }
                    else { ring.append(p) }
                    edges[b]?.removeAll { $0 == next }
                    a = b
                    b = next
                }
                while a != start || b != first
                let area = Self.area(ring)
                // Interior speckles smaller than four square meters on the 0.5 m grid.
                if area <= -16 { result.append(ring) }
                if area > 0 { result.insert(ring, at: 0) }
            }
        }
        guard let outer = result.first, Self.area(outer) > 0, result.dropFirst().allSatisfy({ Self.area($0) < 0 }) else { throw Self.invalid }
        return result
    }

    private static func cross(_ a: Point, _ b: Point, _ c: Point) -> Double
    {
        let u = b - a, v = c - a
        return u.x * v.y - u.y * v.x
    }

    private static func area(_ ring: [Point]) -> Double
    {
        var value = 0.0
        for i in ring.indices { value += cross(.zero, ring[i], ring[(i + 1) % ring.count]) }
        return value / 2
    }

    // Split the closed contour at widely separated corners. Keep the stack
    // explicit so a sawtooth facade cannot exhaust the worker's call stack.
    private static func simplify(_ ring: [Point], tolerance: Double) throws -> [Point]
    {
        let points = ring + [ring[0]]
        var work = [(0, ring.count)]
        var result: [Point] = []
        while let (lo, hi) = work.popLast()
        {
            try Task.checkCancellation()
            let a = points[lo], d = points[hi] - a
            let length = simd_length_squared(d)
            var largest = tolerance * tolerance, split = lo
            for j in lo + 1 ..< hi
            {
                let offset = points[j] - a
                let t = length == 0 ? 0 : min(1, max(0, simd_dot(offset, d) / length))
                let distance = simd_length_squared(offset - d * t)
                if distance > largest { largest = distance; split = j }
            }
            if split == lo { result.append(a) }
            else { work.append((split, hi)); work.append((lo, split)) }
        }
        return result
    }

    private static func intersects(_ a: Point, _ b: Point, _ c: Point, _ d: Point) -> Bool
    {
        if any(simd_max(a, b) .< simd_min(c, d)) || any(simd_max(c, d) .< simd_min(a, b)) { return false }
        return cross(a, b, c) * cross(a, b, d) <= 0 && cross(c, d, a) * cross(c, d, b) <= 0
    }

    private static func contains(_ ring: [Point], _ p: Point) -> Bool
    {
        var inside = false
        for i in ring.indices
        {
            let a = ring[i], b = ring[(i + 1) % ring.count]
            if (a.y > p.y) != (b.y > p.y), (cross(a, b, p) > 0) == (b.y > a.y) { inside.toggle() }
        }
        return inside
    }

    func triangulate() throws -> (rings: [[Point]], cap: [Int])
    {
        let source = try rings()
        // Back off from 1.5 meters if simplification collapses a narrow
        // feature or changes topology. Never replace a failed ring by a box.
        for tolerance in [3.0, 1.5, 0.75, 0.0]
        {
            let rings = try source.map
            { ring in
                let original = Self.area(ring)
                var limit = tolerance
                while limit > 0
                {
                    let reduced = try Self.simplify(ring, tolerance: limit)
                    if (0.85 ... 1.15).contains(Self.area(reduced) / original) { return reduced }
                    limit = limit > 0.5 ? limit / 2 : 0
                }
                return ring
            }
            guard rings.enumerated().allSatisfy({ $0.element.count >= 3 && Self.area($0.element) * ($0.offset == 0 ? 1 : -1) > 0 }) else { continue }
            if let cap = try Self.cap(rings) { return (rings, cap) }
        }
        throw Self.invalid
    }

    private static func cap(_ rings: [[Point]]) throws -> [Int]?
    {
        let points = rings.flatMap { $0 }
        var edges: [(Int, Int)] = []
        var base = 0
        var holes: [[Int]] = []
        for ring in rings
        {
            for i in ring.indices { edges.append((base + i, base + (i + 1) % ring.count)) }
            if base > 0
            {
                guard contains(rings[0], ring[0]), !rings.dropFirst().contains(where: { $0[0] != ring[0] && contains($0, ring[0]) }) else { return nil }
                holes.append(Array(base ..< base + ring.count))
            }
            base += ring.count
        }
        for (i, (a, b)) in edges.enumerated()
        {
            try Task.checkCancellation()
            for (c, d) in edges.prefix(i) where a != d && b != c
            {
                if intersects(points[a], points[b], points[c], points[d]) { return nil }
            }
        }
        // Cut each courtyard to a visible vertex by walking its bridge
        // twice in opposite directions. Both sides reuse the same indices.
        var polygon = Array(rings[0].indices)
        for hole in holes
        {
            try Task.checkCancellation()
            guard let h = hole.min(by: { points[$0].x < points[$1].x }) else { return nil }
            let p = points[h]
            let candidates = polygon.indices.sorted { simd_distance_squared(points[polygon[$0]], p) < simd_distance_squared(points[polygon[$1]], p) }
            guard let i = candidates.first(where: { index in
                let v = polygon[index], q = points[v]
                // At an earlier bridge the same vertex occurs twice. Use
                // the occurrence whose interior angle contains this cut.
                let prev = points[polygon[(index + polygon.count - 1) % polygon.count]]
                let next = points[polygon[(index + 1) % polygon.count]]
                let left = cross(prev, q, p) > 0, right = cross(q, next, p) > 0
                guard cross(prev, q, next) >= 0 ? (left && right) : (left || right) else { return false }
                let mid = (p + q) / 2
                guard contains(rings[0], mid), !rings.dropFirst().contains(where: { contains($0, mid) }) else { return false }
                for (a, b) in edges
                {
                    if a == v || b == v || a == h || b == h
                    {
                        let other = a == v || a == h ? b : a
                        if cross(p, q, points[other]) == 0 && simd_dot(points[other] - p, points[other] - q) <= 0 { return false }
                    }
                    else if intersects(p, q, points[a], points[b]) { return false }
                }
                return true
            }) else { return nil }
            let v = polygon[i]
            edges.append((v, h))
            let start = h - hole[0]
            polygon.insert(contentsOf: Array(hole[start...]) + hole[..<start] + [h, v], at: i + 1)
        }
        var triangles: [Int] = []
        var cursor = 0, missed = 0
        while polygon.count >= 3
        {
            if cursor.isMultiple(of: 128) { try Task.checkCancellation() }
            let i = cursor % polygon.count
            let a = polygon[(i + polygon.count - 1) % polygon.count], b = polygon[i], c = polygon[(i + 1) % polygon.count]
            let u = points[a], v = points[b], w = points[c]
            if cross(u, v, w) > 0 && !polygon.contains(where: { j in
                guard j != a, j != b, j != c else { return false }
                let p = points[j]
                return cross(u, v, p) >= 0 && cross(v, w, p) >= 0 && cross(w, u, p) >= 0
            })
            {
                triangles += [a, b, c]
                polygon.remove(at: i)
                missed = 0
            }
            else
            {
                missed += 1
                if missed >= polygon.count { return nil }
            }
            cursor += 1
        }
        return triangles
    }
}
