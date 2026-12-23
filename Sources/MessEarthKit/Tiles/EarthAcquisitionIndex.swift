import Foundation
import SQLite3

/// Connection lifetime belongs to the acquisition worker. The journal stores
/// sanitized hierarchy, pending/completed payloads and paged placement records.
/// Each tile commits small rows, never a growing whole-capture JSON document.
final class EarthAcquisitionIndex
{
    struct Payload
    {
        let bytes: Int
        let hash: String
        let validatedRun: Int
        let completed: Bool
    }

    let files: EarthAcquisitionFiles
    private var handle: OpaquePointer?
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    init(directoryURL: URL, creating request: EarthDownloadRequest?, readOnly: Bool = false, verifiedMetadata: [String: String]? = nil) throws
    {
        guard directoryURL.isFileURL else { throw EarthAcquisitionError.invalidArchive }
        files = EarthAcquisitionFiles(directoryURL: directoryURL.standardizedFileURL)
        if let request
        {
            guard !FileManager.default.fileExists(atPath: directoryURL.path) else { throw EarthAcquisitionError.invalidArchive }
            do
            {
                try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: false)
                for child in ["tiles", "metadata", "staging"]
                { try FileManager.default.createDirectory(at: directoryURL.appendingPathComponent(child), withIntermediateDirectories: false) }
            }
            catch { throw EarthAcquisitionError.storage }
            try connect(readOnly: false, create: true)
            try execute("PRAGMA journal_mode=WAL")
            try execute("PRAGMA synchronous=FULL")
            try execute("CREATE TABLE job (id INTEGER PRIMARY KEY CHECK(id=1), version INTEGER NOT NULL, request TEXT NOT NULL, state TEXT NOT NULL, run INTEGER NOT NULL DEFAULT 0, requests INTEGER NOT NULL DEFAULT 0, issue TEXT)")
            try execute("CREATE TABLE metadata (id TEXT PRIMARY KEY, hash TEXT NOT NULL)")
            try execute("CREATE TABLE payloads (id TEXT PRIMARY KEY, bytes INTEGER NOT NULL DEFAULT 0, hash TEXT NOT NULL DEFAULT '', completed INTEGER NOT NULL DEFAULT 0, validated_run INTEGER NOT NULL DEFAULT 0)")
            try execute("CREATE TABLE placements (run INTEGER NOT NULL, ordinal INTEGER NOT NULL, tile TEXT NOT NULL, PRIMARY KEY(run,ordinal))")
            if request.detailPolicy != .strict { try execute("CREATE TABLE detail_exceptions (tile TEXT NOT NULL)") }
            if let verifiedMetadata
            {
                guard request.detailPolicy == .allowGaps, !verifiedMetadata.isEmpty else { throw EarthAcquisitionError.invalidArchive }
                try execute("BEGIN IMMEDIATE")
                try statement("INSERT INTO metadata(id,hash) VALUES(?,?)")
                { query in
                    for (id, hash) in verifiedMetadata
                    {
                        try Task.checkCancellation()
                        sqlite3_reset(query)
                        try bind(id, query, 1)
                        try bind(hash, query, 2)
                        try done(query)
                    }
                }
                try execute("COMMIT")
            }
            let version = verifiedMetadata == nil ? 1 : 2
            let encoded = String(decoding: try JSONEncoder().encode(request), as: UTF8.self)
            try statement("INSERT INTO job(id,version,request,state) VALUES(1,\(version),?,'paused')")
            { query in try bind(encoded, query, 1); try done(query) }
        }
        else
        {
            guard let values = try? directoryURL.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]), values.isDirectory == true, values.isSymbolicLink != true
            else { throw EarthAcquisitionError.invalidArchive }
            _ = try files.checked("acquisition.sqlite", regularFile: true)
            try connect(readOnly: readOnly, create: false)
            _ = try snapshot()
        }
    }

    deinit { if let handle { sqlite3_close(handle) } }

    func begin(request: EarthDownloadRequest) throws -> Int
    {
        guard try snapshot().request == request else { throw EarthAcquisitionError.invalidArchive }
        try execute("BEGIN IMMEDIATE")
        do
        {
            try execute("DELETE FROM placements")
            if request.detailPolicy != .strict { try execute("DELETE FROM detail_exceptions") }
            try execute("UPDATE job SET run=run+1,state='downloading',issue=NULL WHERE id=1")
            let run = try scalar("SELECT run FROM job WHERE id=1")
            try execute("COMMIT")
            return run
        }
        catch { try? execute("ROLLBACK"); throw error }
    }

    func snapshot() throws -> EarthSourceArchive
    {
        try statement("SELECT version,request,state,requests,issue,run FROM job WHERE id=1")
        { query in
            guard sqlite3_step(query) == SQLITE_ROW, [1, 2].contains(sqlite3_column_int(query, 0)),
                  let state = EarthSourceArchive.State(rawValue: string(query, 2)),
                  let data = string(query, 1).data(using: .utf8),
                  let request = try? JSONDecoder().decode(EarthDownloadRequest.self, from: data)
            else { throw EarthAcquisitionError.invalidArchive }
            let restricted = sqlite3_column_int(query, 0) == 2
            guard !restricted || request.detailPolicy == .allowGaps else { throw EarthAcquisitionError.invalidArchive }
            let count = try scalar("SELECT COUNT(*) FROM payloads WHERE completed=1")
            let bytes = try scalar("SELECT COALESCE(SUM(bytes),0) FROM payloads WHERE completed=1")
            let placements = try scalar("SELECT COUNT(*) FROM placements WHERE run=(SELECT run FROM job WHERE id=1)")
            if state == .downloaded { _ = try files.checked("tileset.json", regularFile: true) }
            return EarthSourceArchive(
                directoryURL: files.directoryURL,
                request: request,
                state: state,
                verifiedOnly: restricted,
                completedPayloadCount: count,
                detailExceptionCount: request.detailPolicy == .strict ? 0 : try scalar("SELECT COUNT(*) FROM detail_exceptions"),
                selectedTileCount: placements,
                sourceRequests: Int(sqlite3_column_int64(query, 3)),
                downloadedBytes: bytes,
                interruptionReason: sqlite3_column_type(query, 4) == SQLITE_NULL ? nil : string(query, 4)
            )
        }
    }

    func requestStarted() throws { try execute("UPDATE job SET requests=requests+1 WHERE id=1") }

    func hasVerifiedMetadata(_ id: String) throws -> Bool
    {
        try statement("SELECT COUNT(*) FROM metadata WHERE id=?")
        { query in
            try bind(id, query, 1)
            guard sqlite3_step(query) == SQLITE_ROW else { throw EarthAcquisitionError.storage }
            return sqlite3_column_int(query, 0) == 1
        }
    }

    func registerMetadata(id: String, data: Data) throws
    {
        let hash = EarthSourceAccess.digest(data)
        let previous: String? = try statement("SELECT hash FROM metadata WHERE id=?")
        { query in try bind(id, query, 1); return sqlite3_step(query) == SQLITE_ROW ? string(query, 0) : nil }
        if let previous
        {
            guard previous == hash else { throw EarthAcquisitionError.sourceChanged }
            // A crash before the first file publication can be repaired here.
        }
        else
        {
            try statement("INSERT INTO metadata(id,hash) VALUES(?,?)")
            { query in try bind(id, query, 1); try bind(hash, query, 2); try done(query) }
        }
        try files.write(data, to: "metadata/\(id).json")
    }

    // Preserve the original hierarchy fingerprints when a crop outlives
    // its parent. The crop's own placements and payload set remain independent.
    func inheritMetadataHashes(from source: EarthAcquisitionIndex) throws
    {
        try statement("INSERT INTO metadata(id,hash) VALUES(?,?)")
        { insert in
            try source.readRows("SELECT id,hash FROM metadata")
            { row in
                sqlite3_reset(insert)
                try bind(source.string(row, 0), insert, 1)
                try bind(source.string(row, 1), insert, 2)
                try done(insert)
            }
        }
    }

    private func readRows(_ sql: String, visit: (OpaquePointer) throws -> Void) throws
    {
        try statement(sql)
        { query in
            while true
            {
                try Task.checkCancellation()
                let result = sqlite3_step(query)
                if result == SQLITE_DONE { return }
                guard result == SQLITE_ROW else { throw EarthAcquisitionError.storage }
                try visit(query)
            }
        }
    }

    // Only ordinals and journal facts enter the connection-local lookup.
    // Stream one read-only journal at a time, with no open handle per donor
    // and no persistent links or paths in the destination.
    func indexSources(_ archives: [EarthSourceArchive]) throws
    {
        guard !archives.isEmpty else { return }
        try execute("CREATE TEMP TABLE reuse (id TEXT, source INTEGER, hash TEXT, bytes INTEGER, PRIMARY KEY(id,source)) WITHOUT ROWID")
        for (ordinal, archive) in archives.enumerated()
        {
            try Task.checkCancellation()
            guard archive.state == .downloaded, archive.directoryURL != files.directoryURL,
                  let source = try? archive.verifiedSource() else { continue }
            try execute("SAVEPOINT donor")
            do
            {
                try statement("INSERT INTO reuse VALUES(?,?,?,?)")
                { insert in
                    try source.readRows("SELECT id,hash,0 FROM metadata UNION ALL SELECT id,hash,bytes FROM payloads WHERE completed=1 AND bytes>0")
                    { row in
                        sqlite3_reset(insert)
                        try bind(source.string(row, 0), insert, 1)
                        try bind(ordinal, insert, 2)
                        try bind(source.string(row, 1), insert, 3)
                        try bind(Int(sqlite3_column_int64(row, 2)), insert, 4)
                        try done(insert)
                    }
                }
            }
            catch
            {
                try execute("ROLLBACK TO donor")
                try Task.checkCancellation()
            }
            try execute("RELEASE donor")
        }
    }

    func reusePayload(_ id: String, hierarchy: Set<String>, archives: [EarthSourceArchive], staging: URL) throws -> (bytes: Int, hash: String)?
    {
        guard !archives.isEmpty else { return nil }
        return try statement("SELECT source,hash,bytes FROM reuse WHERE id=? AND bytes>0 ORDER BY source")
        { query in
            try bind(id, query, 1)
            while sqlite3_step(query) == SQLITE_ROW
            {
                try Task.checkCancellation()
                let ordinal = Int(sqlite3_column_int64(query, 0))
                // The same URI under a revised tileset may serve different bytes.
                // Check the full active chain, ignoring unrelated branches.
                guard try hierarchy.allSatisfy({ try matchesMetadata($0, source: ordinal) }) else { continue }
                let source = EarthAcquisitionFiles(directoryURL: archives[ordinal].directoryURL)
                let bytes = Int(sqlite3_column_int64(query, 2))
                let hash = string(query, 1)
                if try source.copyPayload(id, bytes: bytes, hash: hash, to: staging)
                { return (bytes, hash) }
            }
            return nil
        }
    }

    private func matchesMetadata(_ id: String, source: Int) throws -> Bool
    {
        try statement("SELECT 1 FROM reuse JOIN metadata USING(id,hash) WHERE id=? AND source=? AND bytes=0")
        { query in
            try bind(id, query, 1)
            try bind(source, query, 2)
            return sqlite3_step(query) == SQLITE_ROW
        }
    }

    func payload(_ id: String) throws -> Payload?
    {
        try statement("SELECT bytes,hash,validated_run,completed FROM payloads WHERE id=?")
        { query in
            try bind(id, query, 1)
            guard sqlite3_step(query) == SQLITE_ROW else { return nil }
            return Payload(bytes: Int(sqlite3_column_int64(query, 0)), hash: string(query, 1), validatedRun: Int(sqlite3_column_int64(query, 2)), completed: sqlite3_column_int(query, 3) == 1)
        }
    }

    func pending(_ id: String) throws
    {
        try statement("INSERT INTO payloads(id) VALUES(?) ON CONFLICT(id) DO UPDATE SET completed=0,validated_run=0")
        { query in try bind(id, query, 1); try done(query) }
    }

    func stage(_ id: String, bytes: Int, hash: String) throws
    {
        try statement("UPDATE payloads SET bytes=?,hash=? WHERE id=?")
        { query in try bind(bytes, query, 1); try bind(hash, query, 2); try bind(id, query, 3); try done(query) }
    }

    func complete(_ id: String, run: Int) throws
    {
        try statement("UPDATE payloads SET completed=1,validated_run=? WHERE id=?")
        { query in try bind(run, query, 1); try bind(id, query, 2); try done(query) }
    }

    func place(tile: EarthTileset.Tile, run: Int, ordinal: Int) throws
    {
        let data = try JSONEncoder().encode(tile)
        try statement("INSERT INTO placements(run,ordinal,tile) VALUES(?,?,?)")
        { query in try bind(run, query, 1); try bind(ordinal, query, 2); try bind(String(decoding: data, as: UTF8.self), query, 3); try done(query) }
    }

    func recordDetailException(_ tile: EarthTileset.Tile) throws
    {
        let data = try JSONEncoder().encode(tile)
        try statement("INSERT INTO detail_exceptions(tile) VALUES(?)")
        { query in try bind(String(decoding: data, as: UTF8.self), query, 1); try done(query) }
    }

    func forEachDetailException(_ visit: (Data) throws -> Void) throws
    {
        try readTiles("SELECT tile FROM detail_exceptions", visit)
    }

    func forEachPlacement(_ visit: (Data) throws -> Void) throws
    {
        try readTiles("SELECT tile FROM placements WHERE run=(SELECT run FROM job WHERE id=1) ORDER BY ordinal", visit)
    }

    private func readTiles(_ sql: String, _ visit: (Data) throws -> Void) throws
    {
        try readRows(sql) { try visit(Data(string($0, 0).utf8)) }
    }

    func finish(state: EarthSourceArchive.State, issue: String? = nil) throws
    {
        try statement("UPDATE job SET state=?,issue=? WHERE id=1")
        { query in
            try bind(state.rawValue, query, 1)
            if let issue { try bind(issue, query, 2) } else { sqlite3_bind_null(query, 2) }
            try done(query)
        }
    }

    private func connect(readOnly: Bool, create: Bool) throws
    {
        for path in ["acquisition.sqlite", "acquisition.sqlite-wal", "acquisition.sqlite-shm"] { _ = try files.checked(path) }
        var connection: OpaquePointer?
        let path = try files.checked("acquisition.sqlite")
        let flags = (readOnly ? SQLITE_OPEN_READONLY : SQLITE_OPEN_READWRITE) | (create ? SQLITE_OPEN_CREATE : 0) | SQLITE_OPEN_FULLMUTEX
        guard sqlite3_open_v2(path.path, &connection, flags, nil) == SQLITE_OK, let connection
        else
        {
            if let connection { sqlite3_close(connection) }
            throw EarthAcquisitionError.storage
        }
        handle = connection
        sqlite3_busy_timeout(connection, 2000)
        if !readOnly { try execute("PRAGMA synchronous=FULL") }
    }

    private func scalar(_ sql: String) throws -> Int
    {
        try statement(sql)
        { query in
            guard sqlite3_step(query) == SQLITE_ROW else { throw EarthAcquisitionError.storage }
            return Int(sqlite3_column_int64(query, 0))
        }
    }

    private func execute(_ sql: String) throws
    { guard sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK else { throw EarthAcquisitionError.storage } }

    private func statement<T>(_ sql: String, _ operation: (OpaquePointer) throws -> T) throws -> T
    {
        var query: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &query, nil) == SQLITE_OK, let query
        else
        {
            if let query { sqlite3_finalize(query) }
            throw EarthAcquisitionError.storage
        }
        defer { sqlite3_finalize(query) }
        return try operation(query)
    }

    private func string(_ query: OpaquePointer, _ column: Int32) -> String
    { sqlite3_column_text(query, column).map { String(cString: $0) } ?? "" }

    private func done(_ query: OpaquePointer) throws
    { guard sqlite3_step(query) == SQLITE_DONE else { throw EarthAcquisitionError.storage } }

    private func bind(_ value: String, _ query: OpaquePointer, _ index: Int32) throws
    { guard sqlite3_bind_text(query, index, value, -1, Self.transient) == SQLITE_OK else { throw EarthAcquisitionError.storage } }

    private func bind(_ value: Int, _ query: OpaquePointer, _ index: Int32) throws
    { guard sqlite3_bind_int64(query, index, Int64(value)) == SQLITE_OK else { throw EarthAcquisitionError.storage } }
}
