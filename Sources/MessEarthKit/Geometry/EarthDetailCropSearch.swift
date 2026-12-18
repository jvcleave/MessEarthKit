import Foundation

/// Search in the original rotated Mercator plane. Only native selection
/// decides eligibility. Geographic envelopes merely suggest split positions.
struct EarthDetailCropSearch
{
    let snapshot: EarthDetailAvailability

    private struct Crop: Hashable
    {
        let left, top, right, bottom: Double
        var width: Double { right - left }
        var depth: Double { bottom - top }
        var x: Double { (left + right) / 2 }
        var y: Double { (top + bottom) / 2 }
        var area: Double { width * depth }
    }

    func search() throws -> EarthDownloadRequest?
    {
        let request = snapshot.request
        let w = request.widthMeters / 2, h = request.depthMeters / 2
        let angle = request.rotationDegrees * .pi / 180
        let c = cos(angle), s = sin(angle)
        let latitude = request.center.latitude * .pi / 180
        guard abs(request.center.latitude) < 85 else { return nil }
        let origin = asinh(tan(latitude))
        let eccentricity = 6.6943799901413165e-3
        let denominator = 1 - eccentricity * pow(sin(latitude), 2)
        let east = 6378137 * cos(latitude) / sqrt(denominator)
        let south = east * (1 - eccentricity) / denominator

        func candidate(_ crop: Crop) throws -> EarthDownloadRequest?
        {
            let lat = atan(sinh(origin - (s * crop.x + c * crop.y) / south))
            let lon = request.center.longitude + (c * crop.x - s * crop.y) / east * 180 / .pi
            guard abs(lat * 180 / .pi) < 85 else { return nil }
            let center = try EarthGeographicOrigin(latitude: lat * 180 / .pi, longitude: lon - 360 * floor((lon + 180) / 360), ellipsoidHeight: request.center.ellipsoidHeight)
            // Scale down for the changed local meters per map point. Allow for
            // anisotropy on rotated rectangles and round inward to centimeters.
            let ratio = sqrt(denominator / (1 - eccentricity * pow(sin(lat), 2)))
            let ex = cos(latitude) / (cos(lat) * ratio)
            let sy = ex / (ratio * ratio)
            let skew = abs(c * s * (ex - sy))
            let factor = max(
                1,
                c * c * ex + s * s * sy + skew * crop.depth / crop.width,
                s * s * ex + c * c * sy + skew * crop.width / crop.depth
            )
            let width = floor(crop.width * 100 / factor) / 100
            let depth = floor(crop.depth * 100 / factor) / 100
            guard width >= 1, depth >= 1 else { return nil }
            return try EarthDownloadRequest(center: center, widthMeters: width, depthMeters: depth, rotationDegrees: request.rotationDegrees, maximumGeometricErrorMeters: request.maximumGeometricErrorMeters)
        }

        let original = Crop(left: -w, top: -h, right: w, bottom: h)
        var queue = [original]
        var seen: Set<Crop> = [original]
        var best: EarthDownloadRequest?
        var bestArea = 0.0
        var bestShift = Double.infinity
        var bestShape = Double.infinity
        for _ in 0 ..< 128
        {
            try Task.checkCancellation()
            guard let crop = queue.popLast(), crop.area >= bestArea else { break }
            guard let proposal = try candidate(crop) else { continue }
            let evaluation = try snapshot.evaluateCrop(proposal)
            if evaluation.status == .available
            {
                let area = proposal.widthMeters * proposal.depthMeters
                let shift = hypot(crop.x, crop.y)
                let shape = abs(log(proposal.widthMeters / proposal.depthMeters * h / w))
                if (area, -shift, -shape) > (bestArea, -bestShift, -bestShape)
                {
                    best = proposal
                    bestArea = area
                    bestShift = shift
                    bestShape = shape
                }
                continue
            }
            guard let blocker = evaluation.blocker else { continue }
            var minX = Double.infinity, minY = Double.infinity
            var maxX = -Double.infinity, maxY = -Double.infinity
            let span = blocker.east - blocker.west + (blocker.east < blocker.west ? 360 : 0)
            let offset = blocker.west - request.center.longitude
            let start = offset - ((offset + span / 2) / 360).rounded() * 360
            for longitude in [start, start + span]
            {
                for latitude in [blocker.north, blocker.south]
                {
                    let dx = longitude * .pi / 180 * east
                    let dy = (origin - asinh(tan(latitude * .pi / 180))) * south
                    let x = c * dx + s * dy, y = -s * dx + c * dy
                    minX = min(minX, x)
                    maxX = max(maxX, x)
                    minY = min(minY, y)
                    maxY = max(maxY, y)
                }
            }
            // Touching an edge still selects it. Advance again if the
            // conservative selection envelope extends beyond the display box.
            let dx = max(0.02, crop.width / 500)
            let dy = max(0.02, crop.depth / 500)
            let splits = [
                Crop(left: crop.left, top: crop.top, right: min(minX - 0.02, crop.right - dx), bottom: crop.bottom),
                Crop(left: max(maxX + 0.02, crop.left + dx), top: crop.top, right: crop.right, bottom: crop.bottom),
                Crop(left: crop.left, top: crop.top, right: crop.right, bottom: min(minY - 0.02, crop.bottom - dy)),
                Crop(left: crop.left, top: max(maxY + 0.02, crop.top + dy), right: crop.right, bottom: crop.bottom),
            ]
            for part in splits where part.width >= 1 && part.depth >= 1 && part.area >= bestArea
            {
                if seen.insert(part).inserted { queue.append(part) }
            }
            queue.sort { $0.area < $1.area }
        }
        return best
    }
}
