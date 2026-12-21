import Darwin
import Foundation

/// Confined to a single export worker. Only observed tiles exist. The cache
/// bounds resident height and visitation data independently of the footprint.
final class EarthBuildingGrid
{
    static let side = 256
    private static let cells = side * side

    final class Tile
    {
        var heights = [Float](repeating: -.infinity, count: cells)
        var marks = [UInt8](repeating: 0, count: cells)
        var dirty = false
        var lastUse = 0
    }

    private let capacity: Int
    private let columns: Int
    private var resident: [Int: Tile] = [:]
    private var slots: [Int: Int] = [:]
    private var scratch: UnsafeMutablePointer<FILE>?
    private var clock = 0

    init(width: Int, capacity: Int)
    {
        columns = (width + Self.side - 1) / Self.side
        self.capacity = max(1, capacity)
    }

    deinit
    {
        if let scratch { fclose(scratch) }
    }

    var keys: [Int] { Set(resident.keys).union(slots.keys).sorted() }

    func key(x: Int, y: Int) -> Int { y / Self.side * columns + x / Self.side }

    func origin(_ key: Int) -> (x: Int, y: Int)
    { (key % columns * Self.side, key / columns * Self.side) }

    static func index(x: Int, y: Int) -> Int { y % side * side + x % side }

    func existing(_ key: Int) throws -> Tile?
    {
        guard resident[key] != nil || slots[key] != nil else { return nil }
        return try tile(key)
    }

    /// A tile can be evicted by another lookup. Finish mutations before
    /// requesting a different tile and reacquire after traversing a region.
    func tile(_ key: Int) throws -> Tile
    {
        clock += 1
        if let hit = resident[key]
        {
            hit.lastUse = clock
            return hit
        }
        try Task.checkCancellation()
        if resident.count >= capacity,
           let (id, victim) = resident.min(by: { $0.value.lastUse < $1.value.lastUse })
        {
            if victim.dirty
            {
                let slot = slots[id] ?? slots.count
                try transfer(victim, slot: slot, writing: true)
                slots[id] = slot
            }
            resident[id] = nil
        }
        let tile = Tile()
        if let slot = slots[key] { try transfer(tile, slot: slot, writing: false) }
        tile.lastUse = clock
        resident[key] = tile
        return tile
    }

    // An anonymous temporary file needs no source directory, and is reclaimed
    // when the worker releases the grid on success, failure or cancellation.
    private func transfer(_ tile: Tile, slot: Int, writing: Bool) throws
    {
        if scratch == nil { scratch = tmpfile() }
        let bytes = Self.cells * (MemoryLayout<Float>.stride + MemoryLayout<UInt8>.stride)
        let (offset, overflow) = slot.multipliedReportingOverflow(by: bytes)
        guard !overflow, let scratch, fseeko(scratch, off_t(offset), SEEK_SET) == 0 else { throw EarthUSDZExportError.storage }
        func move(_ buffer: UnsafeMutableRawBufferPointer) throws
        {
            let count = writing ? fwrite(buffer.baseAddress, 1, buffer.count, scratch) : fread(buffer.baseAddress, 1, buffer.count, scratch)
            guard count == buffer.count else { throw EarthUSDZExportError.storage }
        }
        try tile.heights.withUnsafeMutableBytes(move)
        try tile.marks.withUnsafeMutableBytes(move)
    }
}
