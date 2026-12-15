import MapKit

/// Snapshotters deliver on the main queue. Keep at most two active and
/// release cancelled requests even when MapKit omits the completion.
@MainActor
final class EarthProjectThumbnailService
{
    struct Request: Equatable
    {
        let projectID: UUID
        let locationID: UUID
        let area: EarthLocationArea
        let size: CGSize
        let scale: CGFloat
        let dark: Bool
    }

    struct Thumbnail
    {
        let image: NSImage
        let boundary: CGRect
    }

    private struct Job
    {
        let id: UUID
        let snapshotter: MKMapSnapshotter
        let continuation: CheckedContinuation<MKMapSnapshotter.Snapshot?, Never>
    }

    private var waiting: [Job] = []
    private var running: [UUID: Job] = [:]

    func thumbnail(_ request: Request) async -> Thumbnail?
    {
        guard let geometry = try? EarthMapAreaGeometry(area: request.area),
              let frame = geometry.thumbnailRect(size: request.size), !Task.isCancelled else { return nil }
        let options = MKMapSnapshotter.Options()
        options.size = request.size
        options.mapRect = frame
        options.appearance = NSAppearance(named: request.dark ? .darkAqua : .aqua)
        let id = UUID()
        let snapshot = await withTaskCancellationHandler
        {
            await withCheckedContinuation
            { continuation in
                waiting.append(Job(id: id, snapshotter: MKMapSnapshotter(options: options), continuation: continuation))
                startWaiting()
            }
        } onCancel: {
            Task { @MainActor in self.cancel(id) }
        }
        guard let snapshot, !Task.isCancelled,
              let bounds = EarthMapAreaScreenGeometry(corners: geometry.corners.map(snapshot.point(for:))) else { return nil }
        // MapKit returns AppKit image coordinates, with the origin at bottom left.
        let rect = bounds.rect
        let boundary = CGRect(x: rect.minX, y: request.size.height - rect.maxY, width: rect.width, height: rect.height)
        return Thumbnail(image: snapshot.image, boundary: boundary)
    }

    private func startWaiting()
    {
        while running.count < 2, !waiting.isEmpty
        {
            let job = waiting.removeFirst()
            running[job.id] = job
            job.snapshotter.start
            { [weak self, id = job.id] snapshot, _ in
                guard let self, let finished = running.removeValue(forKey: id) else { return }
                finished.continuation.resume(returning: snapshot)
                startWaiting()
            }
        }
    }

    private func cancel(_ id: UUID)
    {
        if let index = waiting.firstIndex(where: { $0.id == id })
        {
            waiting.remove(at: index).continuation.resume(returning: nil)
        }
        else if let job = running.removeValue(forKey: id)
        {
            job.snapshotter.cancel()
            job.continuation.resume(returning: nil)
            startWaiting()
        }
    }
}
