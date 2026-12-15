import Foundation
import Observation

/// A rename draft never writes files. Late lookup results cannot replace edits
/// or a draft that has been dismissed.
@MainActor
@Observable
final class EarthExportRenameViewModel: Identifiable
{
    let id = UUID()
    let record: EarthProjectExportRecord
    private(set) var name: String
    private(set) var isResolving = false
    private(set) var errorMessage: String?
    @ObservationIgnored private let automaticName: @Sendable () async throws -> String
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var generation = UUID()

    init(record: EarthProjectExportRecord, automaticName: @escaping @Sendable () async throws -> String)
    {
        self.record = record
        name = String(record.fileName.dropLast(record.format.fileExtension.count + 1))
        self.automaticName = automaticName
    }

    var nameValidation: String?
    {
        do { _ = try record.renamed(to: name); return nil }
        catch { return error.localizedDescription }
    }

    func setName(_ value: String)
    {
        cancelLookup()
        name = EarthExportFilename.removingSuffix(value, fileExtension: record.format.fileExtension)
        errorMessage = nil
    }

    func useAutomaticName()
    {
        cancelLookup()
        errorMessage = nil
        isResolving = true
        let job = generation
        task = Task
        { [weak self, automaticName] in
            do
            {
                let value = try await automaticName()
                guard let self, generation == job, !Task.isCancelled else { return }
                name = EarthExportFilename.removingSuffix(value, fileExtension: record.format.fileExtension)
                isResolving = false
                task = nil
            }
            catch
            {
                guard let self, generation == job, !Task.isCancelled else { return }
                errorMessage = error.localizedDescription
                isResolving = false
                task = nil
            }
        }
    }

    func cancelLookup()
    {
        generation = UUID()
        task?.cancel()
        task = nil
        isResolving = false
    }
}
