import Foundation

/// Estimates the smallest gravity-aligned 3D packing box from world-space
/// points. Y is treated as vertical. XZ orientation starts with robust PCA,
/// while a small minimum-area refinement resolves PCA's square-box ambiguity.
struct GravityAlignedBoundingBoxEstimator: Sendable {
    struct Configuration: Equatable, Sendable {
        var trimmingFraction: Double = 0.02
        var outlierFenceScale: Double = 0.15
        var voxelSizeMeters: Double = 0.005
        var minimumPointCount: Int = 8
        var minimumDimensionMeters: Double = 0.002
        var orientationSearchStepRadians: Double = .pi / 720

        static let `default` = Configuration()
    }

    private let configuration: Configuration

    init(configuration: Configuration = .default) {
        self.configuration = configuration
    }

    func estimate(points: [SIMD3<Float>]) throws -> GravityAlignedBoundingBoxEstimate {
        try validateConfiguration()

        let finitePoints = points.filter { point in
            point.allComponentsAreFinite
                && VoxelKey(point: point, voxelSizeMeters: configuration.voxelSizeMeters) != nil
        }
        guard finitePoints.count >= configuration.minimumPointCount else {
            throw BoundingBoxEstimationError.insufficientFinitePoints(
                actual: finitePoints.count,
                minimum: configuration.minimumPointCount
            )
        }

        let uniquePoints = voxelCentroids(
            finitePoints,
            voxelSizeMeters: configuration.voxelSizeMeters
        )
        guard uniquePoints.count >= configuration.minimumPointCount else {
            throw BoundingBoxEstimationError.insufficientUniquePoints(
                actual: uniquePoints.count,
                minimum: configuration.minimumPointCount
            )
        }

        let initialPCA = try horizontalPCA(of: uniquePoints)
        let initialAxes = HorizontalAxes(yaw: initialPCA.yaw)
        let initialProjections = project(uniquePoints, onto: initialAxes)
        let inlierPoints = robustInliers(
            points: uniquePoints,
            projections: initialProjections
        )

        guard inlierPoints.count >= configuration.minimumPointCount else {
            throw BoundingBoxEstimationError.insufficientUniquePoints(
                actual: inlierPoints.count,
                minimum: configuration.minimumPointCount
            )
        }

        var measurementPCA = initialPCA
        var measurementPoints = inlierPoints
        let refinedYaw = minimumAreaYaw(points: inlierPoints, around: initialPCA.yaw)
        var axes = HorizontalAxes(yaw: refinedYaw)
        var projections = project(inlierPoints, onto: axes)
        var horizontalBounds = measurementBounds(in: projections)
        var extentAlongLengthAxis = horizontalBounds.first.span
        var extentAlongWidthAxis = horizontalBounds.second.span

        if extentAlongWidthAxis > extentAlongLengthAxis {
            axes = HorizontalAxes(yaw: refinedYaw + .pi / 2)
            projections = project(inlierPoints, onto: axes)
            horizontalBounds = measurementBounds(in: projections)
            extentAlongLengthAxis = horizontalBounds.first.span
            extentAlongWidthAxis = horizontalBounds.second.span
        }

        var height = projections.verticalSpan
        guard extentAlongLengthAxis >= configuration.minimumDimensionMeters,
              extentAlongWidthAxis >= configuration.minimumDimensionMeters,
              height >= configuration.minimumDimensionMeters else {
            throw BoundingBoxEstimationError.degeneratePointCloud
        }

        var recoveredGroundPlane = false
        if let issue = groundPlaneIssue(in: projections) {
            guard issue == .groundPlaneContamination,
                  let recovery = recoverGroundContaminatedObject(
                      from: inlierPoints,
                      contaminatedProjections: projections
                  ) else {
                throw issue
            }
            measurementPCA = recovery.pca
            measurementPoints = recovery.points
            axes = recovery.axes
            projections = recovery.projections
            horizontalBounds = recovery.horizontalBounds
            extentAlongLengthAxis = recovery.length
            extentAlongWidthAxis = recovery.width
            height = recovery.height
            recoveredGroundPlane = true
        }

        let horizontalCenter = axes.point(
            first: horizontalBounds.first.midpoint,
            second: horizontalBounds.second.midpoint
        )
        let center = SIMD3<Float>(
            Float(horizontalCenter.x),
            Float(projections.verticalMidpoint),
            Float(horizontalCenter.z)
        )

        let dimensions = GeometryDimensions(
            lengthMeters: extentAlongLengthAxis,
            widthMeters: extentAlongWidthAxis,
            heightMeters: height
        )
        let inlierRatio = Double(measurementPoints.count) / Double(uniquePoints.count)
        let confidence = confidence(
            pointCount: measurementPoints.count,
            inlierRatio: inlierRatio,
            horizontalStability: measurementPCA.horizontalStability,
            dimensions: dimensions,
            maximumScore: recoveredGroundPlane ? 0.79 : 1
        )

        // The voxel centroids are in deterministic spatial order. Sample
        // across the final fit, including any ground recovery, so neither raw
        // cloud storage nor rejected background points carry into later views.
        let sampleCount = min(256, measurementPoints.count)
        let surfaceSamples = (0..<sampleCount).map {
            measurementPoints[$0 * measurementPoints.count / sampleCount]
        }
        return GravityAlignedBoundingBoxEstimate(
            dimensions: dimensions,
            center: center,
            yawRadians: Float(normalizeHalfTurn(axes.yaw)),
            surfaceSamples: surfaceSamples,
            confidence: confidence,
            diagnostics: GeometryDiagnostics(
                inputPointCount: points.count,
                finitePointCount: finitePoints.count,
                uniquePointCount: uniquePoints.count,
                inlierPointCount: measurementPoints.count,
                filteredNonFinitePointCount: points.count - finitePoints.count,
                deduplicatedPointCount: finitePoints.count - uniquePoints.count,
                rejectedOutlierCount: uniquePoints.count - measurementPoints.count
            )
        )
    }

    private func validateConfiguration() throws {
        guard configuration.trimmingFraction >= 0,
              configuration.trimmingFraction < 0.25,
              configuration.outlierFenceScale >= 0,
              configuration.voxelSizeMeters > 0,
              configuration.minimumPointCount >= 4,
              configuration.minimumDimensionMeters > 0,
              configuration.orientationSearchStepRadians > 0,
              configuration.orientationSearchStepRadians <= .pi / 8 else {
            throw BoundingBoxEstimationError.invalidConfiguration
        }
    }

    private func horizontalPCA(of points: [SIMD3<Float>]) throws -> HorizontalPCA {
        let horizontal = points.map {
            HorizontalPoint(x: Double($0.x), z: Double($0.z))
        }
        let low = configuration.trimmingFraction
        let high = 1 - low
        let xLow = quantile(horizontal.map(\.x), at: low)
        let xHigh = quantile(horizontal.map(\.x), at: high)
        let zLow = quantile(horizontal.map(\.z), at: low)
        let zHigh = quantile(horizontal.map(\.z), at: high)

        // Winsorization protects the covariance (and therefore the PCA angle)
        // from isolated depth spikes without discarding real edge samples.
        let robust = horizontal.map {
            HorizontalPoint(
                x: min(max($0.x, xLow), xHigh),
                z: min(max($0.z, zLow), zHigh)
            )
        }
        let count = Double(robust.count)
        let meanX = robust.reduce(0) { $0 + $1.x } / count
        let meanZ = robust.reduce(0) { $0 + $1.z } / count

        var covarianceXX = 0.0
        var covarianceZZ = 0.0
        var covarianceXZ = 0.0
        for point in robust {
            let x = point.x - meanX
            let z = point.z - meanZ
            covarianceXX += x * x
            covarianceZZ += z * z
            covarianceXZ += x * z
        }
        covarianceXX /= count
        covarianceZZ /= count
        covarianceXZ /= count

        let trace = covarianceXX + covarianceZZ
        let discriminant = hypot(covarianceXX - covarianceZZ, 2 * covarianceXZ)
        let largestEigenvalue = (trace + discriminant) / 2
        let smallestEigenvalue = max(0, (trace - discriminant) / 2)
        guard largestEigenvalue > 1e-12 else {
            throw BoundingBoxEstimationError.degeneratePointCloud
        }

        let yaw = 0.5 * atan2(2 * covarianceXZ, covarianceXX - covarianceZZ)
        let stability = max(
            0,
            min(1, (largestEigenvalue - smallestEigenvalue) / largestEigenvalue)
        )
        return HorizontalPCA(yaw: yaw, horizontalStability: stability)
    }

    private func robustInliers(
        points: [SIMD3<Float>],
        projections: Projections
    ) -> [SIMD3<Float>] {
        let firstFence = percentileFence(projections.first)
        let secondFence = percentileFence(projections.second)
        let verticalFence = percentileFence(projections.vertical)

        return zip(points.indices, points).compactMap { index, point in
            guard firstFence.contains(projections.first[index]),
                  secondFence.contains(projections.second[index]),
                  verticalFence.contains(projections.vertical[index]) else {
                return nil
            }
            return point
        }
    }

    private func percentileFence(_ values: [Double]) -> ClosedRange<Double> {
        let lower = quantile(values, at: configuration.trimmingFraction)
        let upper = quantile(values, at: 1 - configuration.trimmingFraction)
        let centralSpan = max(0, upper - lower)
        let minimumMargin = configuration.voxelSizeMeters * 2
        let margin = max(minimumMargin, centralSpan * configuration.outlierFenceScale)
        return (lower - margin)...(upper + margin)
    }

    /// A connected floor skirt is coherent enough to survive ordinary outlier
    /// trimming. Detect it by comparing the lowest horizontal slice with the
    /// raised object body: a real box keeps roughly the same footprint, while
    /// leaked ground points expand only the base.
    private func groundPlaneIssue(in projections: Projections) -> BoundingBoxEstimationError? {
        guard let minimumY = projections.vertical.min(),
              let maximumY = projections.vertical.max() else {
            return nil
        }

        let height = maximumY - minimumY
        let baseThickness = min(0.04, max(0.015, height * 0.08))
        let bodyStart = minimumY + max(0.025, height * 0.25)

        var baseFirst: [Double] = []
        var baseSecond: [Double] = []
        var bodyFirst: [Double] = []
        var bodySecond: [Double] = []

        for index in projections.vertical.indices {
            let y = projections.vertical[index]
            if y <= minimumY + baseThickness {
                baseFirst.append(projections.first[index])
                baseSecond.append(projections.second[index])
            }
            if y >= bodyStart {
                bodyFirst.append(projections.first[index])
                bodySecond.append(projections.second[index])
            }
        }

        let minimumSliceSupport = max(8, configuration.minimumPointCount)
        guard baseFirst.count >= minimumSliceSupport,
              bodyFirst.count >= minimumSliceSupport else {
            return nil
        }

        let baseLength = centralSpan(baseFirst)
        let baseWidth = centralSpan(baseSecond)
        let bodyLength = centralSpan(bodyFirst)
        let bodyWidth = centralSpan(bodySecond)
        guard bodyLength >= configuration.minimumDimensionMeters,
              bodyWidth >= configuration.minimumDimensionMeters else {
            return nil
        }

        let baseArea = baseLength * baseWidth
        let bodyArea = bodyLength * bodyWidth
        let baseExpandsBeyondBody = baseLength > bodyLength * 1.20
            || baseWidth > bodyWidth * 1.20
            || baseArea > bodyArea * 1.30
        if baseExpandsBeyondBody {
            return .groundPlaneContamination
        }

        // A floor joined to two walls can span the whole footprint at every
        // height. Its one-sided boundary support also occurs on an opaque box
        // when the two far faces are occluded. Check which end is filled in.
        let baseMatchesBody = baseLength >= bodyLength * 0.80
            && baseWidth >= bodyWidth * 0.80
        guard baseMatchesBody else {
            return nil
        }

        let firstBoundaryBalance = opposingBoundaryBalance(bodyFirst)
        let secondBoundaryBalance = opposingBoundaryBalance(bodySecond)
        guard firstBoundaryBalance < 0.15, secondBoundaryBalance < 0.15 else {
            return nil
        }
        return cornerSurfaceIssue(
            in: projections,
            bottom: minimumY,
            top: maximumY,
            band: baseThickness
        )
    }

    /// Side walls contribute points near the top edge, but cannot fill the
    /// middle of the lid. Require support across all four interior quadrants
    /// and reject a similarly filled floor even if a raised patch is present.
    private func cornerSurfaceIssue(
        in projections: Projections,
        bottom: Double,
        top: Double,
        band: Double
    ) -> BoundingBoxEstimationError? {
        let first = AxisBounds(values: projections.first)
        let second = AxisBounds(values: projections.second)
        var topSupport = [Int](repeating: 0, count: 4)
        var floorSupport = 0
        for index in projections.vertical.indices {
            let x = projections.first[index] - first.midpoint
            let z = projections.second[index] - second.midpoint
            guard abs(x) < first.span * 0.30, abs(z) < second.span * 0.30 else {
                continue
            }
            let y = projections.vertical[index]
            if y >= top - band {
                let quadrant = (x >= 0 ? 1 : 0) + (z >= 0 ? 2 : 0)
                topSupport[quadrant] += 1
            }
            if y <= bottom + band {
                floorSupport += 1
            }
        }
        // At least 1% of the cloud in the central 60% × 60% of the lid,
        // spread over the four quarters. A handful of hits cannot clear a wall.
        let requiredPerQuadrant = max(4, (projections.vertical.count + 399) / 400)
        if floorSupport >= requiredPerQuadrant { return .groundPlaneContamination }
        // With neither a floor nor a clear lid, the two sides alone are
        // ambiguous. Ask for more evidence before attempting a floor crop.
        guard topSupport.allSatisfy({ $0 >= requiredPerQuadrant }) else {
            return .insufficientTopCoverage
        }
        return nil
    }

    private func centralSpan(_ values: [Double]) -> Double {
        let lower = quantile(values, at: configuration.trimmingFraction)
        let upper = quantile(values, at: 1 - configuration.trimmingFraction)
        return max(0, upper - lower)
    }

    private func opposingBoundaryBalance(_ values: [Double]) -> Double {
        let lower = quantile(values, at: configuration.trimmingFraction)
        let upper = quantile(values, at: 1 - configuration.trimmingFraction)
        let span = max(0, upper - lower)
        guard span >= configuration.minimumDimensionMeters else {
            return 1
        }

        let boundaryBand = max(configuration.voxelSizeMeters * 2, span * 0.05)
        let lowerSupport = values.count { $0 <= lower + boundaryBand }
        let upperSupport = values.count { $0 >= upper - boundaryBand }
        let strongerSupport = max(lowerSupport, upperSupport)
        guard strongerSupport >= max(8, configuration.minimumPointCount) else {
            return 1
        }
        return Double(min(lowerSupport, upperSupport)) / Double(strongerSupport)
    }

    private func measurementBounds(in projections: Projections) -> HorizontalBounds {
        HorizontalBounds(
            first: supportBackedHorizontalBounds(
                projections.first,
                vertical: projections.vertical
            ),
            second: supportBackedHorizontalBounds(
                projections.second,
                vertical: projections.vertical
            )
        )
    }

    private func supportBackedHorizontalBounds(
        _ values: [Double],
        vertical: [Double]
    ) -> AxisBounds {
        let raw = AxisBounds(values: values)
        guard values.count >= 200,
              values.count == vertical.count else {
            return raw
        }

        let lower = quantile(values, at: 0.03)
        let upper = quantile(values, at: 0.97)
        let centralSpan = max(0, upper - lower)
        let totalInflation = raw.span - centralSpan
        let lowerInflation = lower - raw.lower
        let upperInflation = raw.upper - upper

        // A real handle is normally one-sided, while a silhouette fringe wraps
        // both ends of an axis. Preserve asymmetric tails rather than silently
        // shortening an irregular object.
        guard totalInflation >= 0.0254,
              lowerInflation >= 0.00635,
              upperInflation >= 0.00635 else {
            return raw
        }

        let safetyMargin = configuration.voxelSizeMeters * 2
        let tailVertical = values.indices.compactMap { index -> Double? in
            guard values[index] < lower - safetyMargin
                    || values[index] > upper + safetyMargin else {
                return nil
            }
            return vertical[index]
        }
        let tailVerticalSpan = AxisBounds(values: tailVertical).span
        let objectVerticalSpan = AxisBounds(values: vertical).span

        // Long vertical tails can be furniture legs or rails. Only a thin
        // silhouette band is safe to treat as LiDAR edge halo.
        guard tailVerticalSpan <= max(0.04, objectVerticalSpan * 0.25) else {
            return raw
        }

        return AxisBounds(
            lower: max(raw.lower, lower - safetyMargin),
            upper: min(raw.upper, upper + safetyMargin)
        )
    }

    private func recoverGroundContaminatedObject(
        from points: [SIMD3<Float>],
        contaminatedProjections: Projections
    ) -> FittedPointCloud? {
        guard let minimumY = contaminatedProjections.vertical.min(),
              let maximumY = contaminatedProjections.vertical.max() else {
            return nil
        }

        let contaminatedHeight = maximumY - minimumY
        let bodyStart = minimumY + max(0.025, contaminatedHeight * 0.25)
        let raisedPoints = points.filter { Double($0.y) >= bodyStart }
        let components = connectedComponents(
            raisedPoints,
            maximumDistance: 0.12
        )
        let minimumComponentSupport = max(24, configuration.minimumPointCount * 3)
        let minimumVerticalSupport = max(0.04, contaminatedHeight * 0.20)
        let minimumHorizontalSupport = max(0.04, configuration.minimumDimensionMeters * 4)

        let candidates = components.compactMap { component -> FittedPointCloud? in
            guard component.count >= minimumComponentSupport,
                  let fit = try? fitPointCloud(component),
                  fit.height >= minimumVerticalSupport,
                  fit.width >= minimumHorizontalSupport else {
                return nil
            }
            return fit
        }

        // Picking between multiple box-like raised components would silently
        // measure an arbitrary object. Recovery is intentionally conservative.
        guard candidates.count == 1, let body = candidates.first,
              let firstMinimum = body.projections.first.min(),
              let firstMaximum = body.projections.first.max(),
              let secondMinimum = body.projections.second.min(),
              let secondMaximum = body.projections.second.max() else {
            return nil
        }

        let margin = max(
            configuration.voxelSizeMeters * 2,
            min(body.length, body.width) * 0.02
        )
        let projected = project(points, onto: body.axes)
        let recoveredPoints = points.indices.compactMap { index -> SIMD3<Float>? in
            guard projected.first[index] >= firstMinimum - margin,
                  projected.first[index] <= firstMaximum + margin,
                  projected.second[index] >= secondMinimum - margin,
                  projected.second[index] <= secondMaximum + margin else {
                return nil
            }
            return points[index]
        }

        guard recoveredPoints.count >= minimumComponentSupport,
              let recovered = try? fitPointCloud(recoveredPoints),
              groundPlaneIssue(in: recovered.projections) == nil else {
            return nil
        }
        return recovered
    }

    private func fitPointCloud(_ points: [SIMD3<Float>]) throws -> FittedPointCloud {
        let pca = try horizontalPCA(of: points)
        let initialProjections = project(points, onto: HorizontalAxes(yaw: pca.yaw))
        let filteredPoints = robustInliers(points: points, projections: initialProjections)
        guard filteredPoints.count >= configuration.minimumPointCount else {
            throw BoundingBoxEstimationError.insufficientUniquePoints(
                actual: filteredPoints.count,
                minimum: configuration.minimumPointCount
            )
        }

        let refinedYaw = minimumAreaYaw(points: filteredPoints, around: pca.yaw)
        var axes = HorizontalAxes(yaw: refinedYaw)
        var projections = project(filteredPoints, onto: axes)
        var horizontalBounds = measurementBounds(in: projections)
        var length = horizontalBounds.first.span
        var width = horizontalBounds.second.span
        if width > length {
            axes = HorizontalAxes(yaw: refinedYaw + .pi / 2)
            projections = project(filteredPoints, onto: axes)
            horizontalBounds = measurementBounds(in: projections)
            length = horizontalBounds.first.span
            width = horizontalBounds.second.span
        }

        let height = projections.verticalSpan
        guard length >= configuration.minimumDimensionMeters,
              width >= configuration.minimumDimensionMeters,
              height >= configuration.minimumDimensionMeters else {
            throw BoundingBoxEstimationError.degeneratePointCloud
        }

        return FittedPointCloud(
            points: filteredPoints,
            pca: pca,
            axes: axes,
            projections: projections,
            horizontalBounds: horizontalBounds,
            length: length,
            width: width,
            height: height
        )
    }

    private func connectedComponents(
        _ points: [SIMD3<Float>],
        maximumDistance: Double
    ) -> [[SIMD3<Float>]] {
        guard !points.isEmpty else { return [] }

        var buckets: [VoxelKey: [Int]] = [:]
        buckets.reserveCapacity(points.count)
        var keys: [VoxelKey] = []
        keys.reserveCapacity(points.count)

        for (index, point) in points.enumerated() {
            let key = VoxelKey(point: point, voxelSizeMeters: maximumDistance)
                ?? VoxelKey(x: 0, y: 0, z: 0)
            keys.append(key)
            buckets[key, default: []].append(index)
        }

        let maximumDistanceSquared = maximumDistance * maximumDistance
        var visited = Array(repeating: false, count: points.count)
        var components: [[SIMD3<Float>]] = []

        for seed in points.indices where !visited[seed] {
            visited[seed] = true
            var queue = [seed]
            var readIndex = 0
            var component: [SIMD3<Float>] = []

            while readIndex < queue.count {
                let currentIndex = queue[readIndex]
                readIndex += 1
                let current = points[currentIndex]
                component.append(current)
                let key = keys[currentIndex]

                for xOffset in -1...1 {
                    for yOffset in -1...1 {
                        for zOffset in -1...1 {
                            let neighborKey = VoxelKey(
                                x: key.x + Int64(xOffset),
                                y: key.y + Int64(yOffset),
                                z: key.z + Int64(zOffset)
                            )
                            for candidateIndex in buckets[neighborKey, default: []]
                            where !visited[candidateIndex] {
                                let candidate = points[candidateIndex]
                                let deltaX = Double(candidate.x - current.x)
                                let deltaY = Double(candidate.y - current.y)
                                let deltaZ = Double(candidate.z - current.z)
                                let distanceSquared = deltaX * deltaX
                                    + deltaY * deltaY
                                    + deltaZ * deltaZ
                                if distanceSquared <= maximumDistanceSquared {
                                    visited[candidateIndex] = true
                                    queue.append(candidateIndex)
                                }
                            }
                        }
                    }
                }
            }
            components.append(component)
        }
        return components
    }

    private func minimumAreaYaw(points: [SIMD3<Float>], around pcaYaw: Double) -> Double {
        let halfRange = Double.pi / 4
        let step = configuration.orientationSearchStepRadians
        var bestYaw = pcaYaw
        var bestArea = horizontalArea(points: points, yaw: pcaYaw)
        var yaw = pcaYaw - halfRange

        while yaw <= pcaYaw + halfRange + step / 2 {
            let area = horizontalArea(points: points, yaw: yaw)
            if area < bestArea {
                bestArea = area
                bestYaw = yaw
            }
            yaw += step
        }

        // Refine the best grid cell. Rectangle area has a cusp at the true
        // edge, so repeated left/center/right sampling is more stable here
        // than assuming a differentiable objective.
        var refinementStep = step
        for _ in 0..<10 {
            refinementStep /= 2
            let candidates = [bestYaw - refinementStep, bestYaw, bestYaw + refinementStep]
            for candidate in candidates {
                let area = horizontalArea(points: points, yaw: candidate)
                if area < bestArea {
                    bestArea = area
                    bestYaw = candidate
                }
            }
        }
        return bestYaw
    }

    private func horizontalArea(points: [SIMD3<Float>], yaw: Double) -> Double {
        let projections = project(points, onto: HorizontalAxes(yaw: yaw))
        return projections.firstSpan * projections.secondSpan
    }

    private func project(
        _ points: [SIMD3<Float>],
        onto axes: HorizontalAxes
    ) -> Projections {
        var first: [Double] = []
        var second: [Double] = []
        var vertical: [Double] = []
        first.reserveCapacity(points.count)
        second.reserveCapacity(points.count)
        vertical.reserveCapacity(points.count)

        for point in points {
            let horizontal = HorizontalPoint(x: Double(point.x), z: Double(point.z))
            first.append(axes.firstProjection(of: horizontal))
            second.append(axes.secondProjection(of: horizontal))
            vertical.append(Double(point.y))
        }
        return Projections(first: first, second: second, vertical: vertical)
    }

    private func confidence(
        pointCount: Int,
        inlierRatio: Double,
        horizontalStability: Double,
        dimensions: GeometryDimensions,
        maximumScore: Double = 1
    ) -> GeometryMeasurementConfidence {
        let sampleSupport = min(1, Double(pointCount) / 500)
        let dimensionSupport = min(
            1,
            min(
                dimensions.widthMeters / 0.05,
                dimensions.heightMeters / 0.05
            )
        )
        var score = 0.65 * sampleSupport
            + 0.20 * min(1, max(0, inlierRatio))
            + 0.15 * min(1, max(0, dimensionSupport))

        // A square footprint can still have good dimensions, but PCA cannot
        // assign a stable yaw. Keep that uncertainty visible to the caller.
        if horizontalStability < 0.10 {
            score = min(score, 0.69)
        }
        score = min(maximumScore, max(0, score))

        let level: GeometryConfidenceLevel
        switch score {
        case 0.80...: level = .high
        case 0.50...: level = .medium
        default: level = .low
        }

        return GeometryMeasurementConfidence(
            score: score,
            level: level,
            pointCount: pointCount,
            inlierRatio: inlierRatio,
            horizontalStability: horizontalStability
        )
    }

    private func voxelCentroids(
        _ points: [SIMD3<Float>],
        voxelSizeMeters: Double
    ) -> [SIMD3<Float>] {
        var voxels: [VoxelKey: VoxelAccumulator] = [:]
        voxels.reserveCapacity(points.count)

        for point in points {
            guard let key = VoxelKey(point: point, voxelSizeMeters: voxelSizeMeters) else {
                continue
            }
            voxels[key, default: VoxelAccumulator()].add(point)
        }

        return voxels.keys.sorted().compactMap { key in
            voxels[key]?.centroid
        }
    }

    private func quantile(_ values: [Double], at ratio: Double) -> Double {
        let sorted = values.sorted()
        guard let first = sorted.first else { return 0 }
        guard sorted.count > 1 else { return first }

        let position = ratio * Double(sorted.count - 1)
        let lowerIndex = Int(floor(position))
        let upperIndex = Int(ceil(position))
        guard lowerIndex != upperIndex else { return sorted[lowerIndex] }
        let fraction = position - Double(lowerIndex)
        return sorted[lowerIndex] + (sorted[upperIndex] - sorted[lowerIndex]) * fraction
    }

    private func normalizeHalfTurn(_ angle: Double) -> Double {
        var result = angle
        while result >= .pi / 2 { result -= .pi }
        while result < -.pi / 2 { result += .pi }
        return result
    }
}

private struct HorizontalPCA {
    let yaw: Double
    let horizontalStability: Double
}

private struct FittedPointCloud {
    let points: [SIMD3<Float>]
    let pca: HorizontalPCA
    let axes: HorizontalAxes
    let projections: Projections
    let horizontalBounds: HorizontalBounds
    let length: Double
    let width: Double
    let height: Double
}

private struct HorizontalBounds {
    let first: AxisBounds
    let second: AxisBounds
}

private struct AxisBounds {
    let lower: Double
    let upper: Double

    init(lower: Double, upper: Double) {
        self.lower = lower
        self.upper = upper
    }

    init(values: [Double]) {
        lower = values.min() ?? 0
        upper = values.max() ?? 0
    }

    var span: Double { max(0, upper - lower) }
    var midpoint: Double { (lower + upper) / 2 }
}

private struct HorizontalPoint {
    let x: Double
    let z: Double
}

private struct HorizontalAxes {
    let yaw: Double
    let cosine: Double
    let sine: Double

    init(yaw: Double) {
        self.yaw = yaw
        cosine = cos(yaw)
        sine = sin(yaw)
    }

    func firstProjection(of point: HorizontalPoint) -> Double {
        point.x * cosine + point.z * sine
    }

    func secondProjection(of point: HorizontalPoint) -> Double {
        -point.x * sine + point.z * cosine
    }

    func point(first: Double, second: Double) -> HorizontalPoint {
        HorizontalPoint(
            x: first * cosine - second * sine,
            z: first * sine + second * cosine
        )
    }
}

private struct Projections {
    let first: [Double]
    let second: [Double]
    let vertical: [Double]

    var firstSpan: Double { span(first) }
    var secondSpan: Double { span(second) }
    var verticalSpan: Double { span(vertical) }
    var firstMidpoint: Double { midpoint(first) }
    var secondMidpoint: Double { midpoint(second) }
    var verticalMidpoint: Double { midpoint(vertical) }

    private func span(_ values: [Double]) -> Double {
        guard let minimum = values.min(), let maximum = values.max() else { return 0 }
        return max(0, maximum - minimum)
    }

    private func midpoint(_ values: [Double]) -> Double {
        guard let minimum = values.min(), let maximum = values.max() else { return 0 }
        return (minimum + maximum) / 2
    }
}

private struct VoxelKey: Hashable, Comparable {
    let x: Int64
    let y: Int64
    let z: Int64

    init(x: Int64, y: Int64, z: Int64) {
        self.x = x
        self.y = y
        self.z = z
    }

    init?(point: SIMD3<Float>, voxelSizeMeters: Double) {
        guard voxelSizeMeters.isFinite, voxelSizeMeters > 0,
              let x = Self.voxelIndex(for: point.x, voxelSizeMeters: voxelSizeMeters),
              let y = Self.voxelIndex(for: point.y, voxelSizeMeters: voxelSizeMeters),
              let z = Self.voxelIndex(for: point.z, voxelSizeMeters: voxelSizeMeters) else {
            return nil
        }
        self.x = x
        self.y = y
        self.z = z
    }

    private static func voxelIndex(
        for coordinate: Float,
        voxelSizeMeters: Double
    ) -> Int64? {
        guard coordinate.isFinite, abs(coordinate) <= 1_000 else { return nil }
        let scaled = floor(Double(coordinate) / voxelSizeMeters)
        guard scaled.isFinite,
              scaled >= Double(Int64.min),
              scaled < Double(Int64.max) else {
            return nil
        }
        return Int64(scaled)
    }

    static func < (lhs: VoxelKey, rhs: VoxelKey) -> Bool {
        if lhs.x != rhs.x { return lhs.x < rhs.x }
        if lhs.y != rhs.y { return lhs.y < rhs.y }
        return lhs.z < rhs.z
    }
}

private struct VoxelAccumulator {
    private(set) var x = 0.0
    private(set) var y = 0.0
    private(set) var z = 0.0
    private(set) var count = 0

    mutating func add(_ point: SIMD3<Float>) {
        x += Double(point.x)
        y += Double(point.y)
        z += Double(point.z)
        count += 1
    }

    var centroid: SIMD3<Float> {
        let divisor = Double(count)
        return SIMD3<Float>(Float(x / divisor), Float(y / divisor), Float(z / divisor))
    }
}

private extension SIMD3 where Scalar == Float {
    var allComponentsAreFinite: Bool {
        x.isFinite && y.isFinite && z.isFinite
    }
}
