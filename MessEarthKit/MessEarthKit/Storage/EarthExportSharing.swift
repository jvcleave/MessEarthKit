import Foundation

/// A tracked export is always resolved again before handing it to another app.
/// Only a queue publication with a failed history write may supply a fallback.
struct EarthShareItem: Sendable, Equatable
{
    let projectID: UUID
    let exportID: UUID
    let variantID: UUID
    let name: String
    var unrecorded: EarthProjectExportRecord?

    init(projectID: UUID, record: EarthProjectExportRecord)
    {
        self.projectID = projectID
        exportID = record.id
        variantID = record.variantID
        name = record.fileName
    }

    init(request: EarthExportViewerRequest, name: String)
    {
        projectID = request.projectID
        exportID = request.exportID
        variantID = request.variantID
        self.name = name
    }

    init?(entry: EarthExportQueueEntry)
    {
        guard entry.phase == .complete, let result = entry.result else { return nil }
        self.init(projectID: entry.request.projectID, record: result)
        if entry.isUnrecorded { unrecorded = result }
    }
}

enum EarthShareError: LocalizedError
{
    case unavailable(String), archive, handoff, cleanup

    var errorDescription: String?
    {
        switch self
        {
            case let .unavailable(name): "“\(name)” is unavailable. Check the saved file or remove it from the selection."
            case .archive: "Couldn’t prepare the ZIP. Check available disk space and try again."
            case .handoff: "The sharing service couldn’t share these files."
            case .cleanup: "The temporary sharing folder could not be removed."
        }
    }
}

enum EarthShareArchive
{
    /// Stage verified, collision-safe copies so zip never sees managed paths or
    /// command-line filenames. Store already compressed models without re-encoding.
    @concurrent static func prepare(files: [EarthExportCollectionFile], in folder: URL, progress: @escaping @Sendable (Int, Int) -> Void) async throws -> URL
    {
        let staged = try await EarthExportCollection.copy(files: files, to: folder, progress: progress)
        try Task.checkCancellation()
        let archive = folder.appendingPathComponent("MessEarthKit Exports.zip")
        let zip = Process()
        zip.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        zip.currentDirectoryURL = staged
        zip.environment = ["LANG": "en_US.UTF-8"]
        zip.arguments = ["-0", "-q", "-r", archive.path, "."]
        zip.standardOutput = FileHandle.nullDevice
        zip.standardError = FileHandle.nullDevice
        do { try zip.run() }
        catch { throw EarthShareError.archive }
        do
        {
            while zip.isRunning { try await Task.sleep(for: .milliseconds(80)) }
            try Task.checkCancellation()
        }
        catch
        {
            if zip.isRunning { zip.terminate() }
            zip.waitUntilExit()
            throw error
        }
        guard zip.terminationStatus == 0 else { throw EarthShareError.archive }
        return archive
    }
}
