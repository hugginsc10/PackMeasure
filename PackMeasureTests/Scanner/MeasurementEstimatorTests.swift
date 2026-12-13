import Testing
import simd
@testable import PackMeasure

struct MeasurementEstimatorTests {
    @Test
    func finalizedMeasurementFreezesPreviewUntilNextScan() {
        var lifecycle = ScannerPreviewLifecycle()

        #expect(lifecycle.measurementFinalized() == .pause)
        #expect(lifecycle.isFrozen)
        #expect(lifecycle.measurementFinalized() == .none)

        #expect(lifecycle.scanRequested() == .resume)
        #expect(!lifecycle.isFrozen)
    }

    @Test
    func scanRequestDoesNotRestartSessionWhilePreviewIsAlreadyLive() {
        var lifecycle = ScannerPreviewLifecycle()

        #expect(lifecycle.scanRequested() == .none)
        #expect(!lifecycle.isFrozen)
    }

    @Test
    func previewAndCaptureRequestsRouteAsSeparateLifecycleCommands() {
        var tracker = ScannerViewRequestTracker()

        #expect(
            tracker.commands(previewRequestID: 0, captureRequestID: 0).isEmpty
        )
        #expect(
            tracker.commands(previewRequestID: 1, captureRequestID: 0)
                == [.resumePreview]
        )
        #expect(
            tracker.commands(previewRequestID: 1, captureRequestID: 1)
                == [.startCapture]
        )
    }

    @Test
    func recreatedViewBaselinesExistingRequestsWithoutReplayingThem() {
        var tracker = ScannerViewRequestTracker(
            previewRequestID: 7,
            captureRequestID: 11
        )

        #expect(
            tracker.commands(previewRequestID: 7, captureRequestID: 11).isEmpty
        )
        #expect(
            tracker.commands(previewRequestID: 8, captureRequestID: 11)
                == [.resumePreview]
        )
        #expect(
            tracker.commands(previewRequestID: 8, captureRequestID: 12)
                == [.startCapture]
        )
    }

    @Test
    func previewReadinessRequiresTrackingDepthAndLaidOutViewport() {
        let validViewport = SIMD2<Float>(320, 420)

        #expect(
            !ScannerPreviewReadinessPolicy.isReady(
                trackingIsNormal: false,
                hasDepth: true,
                viewportSize: validViewport
            )
        )
        #expect(
            !ScannerPreviewReadinessPolicy.isReady(
                trackingIsNormal: true,
                hasDepth: false,
                viewportSize: validViewport
            )
        )
        #expect(
            !ScannerPreviewReadinessPolicy.isReady(
                trackingIsNormal: true,
                hasDepth: true,
                viewportSize: SIMD2<Float>(320, 0)
            )
        )
        #expect(
            ScannerPreviewReadinessPolicy.isReady(
                trackingIsNormal: true,
                hasDepth: true,
                viewportSize: validViewport
            )
        )
    }

    @Test
    func previewReadinessRejectsFramesCapturedBeforeTheLatestSessionRun() {
        #expect(
            ScannerPreviewReadinessPolicy.isFrameFresh(
                timestamp: 101,
                after: 100
            )
        )
        #expect(
            !ScannerPreviewReadinessPolicy.isFrameFresh(
                timestamp: 100,
                after: 100
            )
        )
        #expect(
            !ScannerPreviewReadinessPolicy.isFrameFresh(
                timestamp: 99,
                after: 100
            )
        )
        #expect(
            ScannerPreviewReadinessPolicy.isFrameFresh(
                timestamp: 1,
                after: nil
            )
        )
        #expect(
            !ScannerPreviewReadinessPolicy.isFrameFresh(
                timestamp: .nan,
                after: nil
            )
        )
    }

    @Test
    func frameImmediatelyAfterTapIsIgnoredUntilCameraSettles() {
        let policy = SettledFrameCapturePolicy(settleInterval: 0.25)

        #expect(!policy.shouldCapture(requestedAt: 100, frameArrivedAt: 100.01))
        #expect(!policy.shouldCapture(requestedAt: 100, frameArrivedAt: 100.249))
        #expect(
            abs(policy.progress(requestedAt: 100, frameArrivedAt: 100.125) - 0.225)
                < 0.0001
        )
    }

    @Test
    func firstFrameAtOrAfterSettleIntervalCanBeCaptured() {
        let policy = SettledFrameCapturePolicy(settleInterval: 0.25)

        #expect(policy.shouldCapture(requestedAt: 100, frameArrivedAt: 100.25))
        #expect(policy.shouldCapture(requestedAt: 100, frameArrivedAt: 100.32))
    }

    @Test
    func settledFrameGateWaitsThenConsumesExactlyOneFrame() {
        var gate = SettledFrameCaptureGate(
            requestedAt: 100,
            policy: SettledFrameCapturePolicy(settleInterval: 0.25)
        )

        guard case .wait = gate.frameArrived(at: 100.01) else {
            Issue.record("the tap-adjacent frame should remain pending")
            return
        }
        #expect(!gate.didCapture)
        guard case .wait = gate.frameArrived(at: 100.25) else {
            Issue.record("settling starts at the first continuously normal frame")
            return
        }
        #expect(gate.frameArrived(at: 100.261) == .capture)
        #expect(gate.didCapture)
        #expect(gate.frameArrived(at: 100.32) == .completed)
    }

    @Test
    func settledFrameGateRestartsDelayAfterTrackingBecomesLimited() {
        var gate = SettledFrameCaptureGate(
            requestedAt: 100,
            policy: SettledFrameCapturePolicy(settleInterval: 0.25)
        )

        guard case .wait = gate.frameArrived(at: 100.01) else {
            Issue.record("the first normal frame should begin settling")
            return
        }
        gate.trackingWasNotNormal()
        guard case .wait = gate.frameArrived(at: 100.30) else {
            Issue.record("the first recovered frame should restart settling")
            return
        }
        guard case .wait = gate.frameArrived(at: 100.549) else {
            Issue.record("continuous normal tracking has not settled yet")
            return
        }
        #expect(gate.frameArrived(at: 100.551) == .capture)
        #expect(gate.frameArrived(at: 100.60) == .completed)
    }

    @Test
    func newerSessionEventWinsWhenActorTasksArriveOutOfOrder() {
        var gate = ScannerSessionEventGate()

        let appliesNewest = gate.shouldApply(sequence: 2)
        let rejectsOlder = !gate.shouldApply(sequence: 1)
        let rejectsDuplicate = !gate.shouldApply(sequence: 2)

        #expect(appliesNewest)
        #expect(rejectsOlder)
        #expect(rejectsDuplicate)
        #expect(gate.lastAppliedSequence == 2)
    }

    @Test @MainActor
    func coordinatorIsBoundBeforeSessionConfiguration() {
        let state = ScannerSheetView.ScannerStateModel()
        let view = MeasurementARView(scannerState: state)

        let coordinator = view.makeCoordinator()

        #expect(coordinator.scannerState === state)
    }

    @Test
    func acceptsCenterSeedOnVerticalObjectFace() {
        let sample = CenteredTargetSurfaceSample(
            center: SIMD3<Float>(0, 0.50, -1),
            left: SIMD3<Float>(-0.05, 0.50, -1),
            right: SIMD3<Float>(0.05, 0.50, -1),
            up: SIMD3<Float>(0, 0.55, -1),
            down: SIMD3<Float>(0, 0.45, -1)
        )

        #expect(CenteredTargetValidator().validate(sample) == .valid)
    }

    @Test
    func acceptsElevatedHorizontalBoxTopAboveObservedFloor() {
        let sample = CenteredTargetSurfaceSample(
            center: SIMD3<Float>(0, 0.51, -1),
            left: SIMD3<Float>(-0.05, 0.51, -1),
            right: SIMD3<Float>(0.05, 0.51, -1),
            up: SIMD3<Float>(0, 0.51, -1.05),
            down: SIMD3<Float>(0, 0.51, -0.95)
        )
        let context = CenteredTargetContext(
            floorEstimate: SceneFloorEstimate(y: 0, source: .peripheralDepth),
            regionCoverage: 0.24,
            regionTouchesImageEdge: false
        )

        let assessment = CenteredTargetValidator().assess(sample, context: context)

        #expect(assessment.validation == .valid)
        #expect((assessment.elevationAboveFloorMeters ?? 0) > 0.5)
        #expect(assessment.absoluteUpNormal > 0.95)
    }

    @Test
    func acceptsCompactHorizontalTopWhenFloorIsNotObservable() {
        let sample = CenteredTargetSurfaceSample(
            center: SIMD3<Float>(0, 0.45, -0.8),
            left: SIMD3<Float>(-0.04, 0.45, -0.8),
            right: SIMD3<Float>(0.04, 0.45, -0.8),
            up: SIMD3<Float>(0, 0.45, -0.84),
            down: SIMD3<Float>(0, 0.45, -0.76)
        )
        let context = CenteredTargetContext(
            floorEstimate: nil,
            regionCoverage: 0.18,
            regionTouchesImageEdge: false
        )

        #expect(CenteredTargetValidator().validate(sample, context: context) == .valid)
    }

    @Test
    func rejectsBroadHorizontalSeedAtObservedFloorHeight() {
        let sample = CenteredTargetSurfaceSample(
            center: SIMD3<Float>(0, 0.01, -1),
            left: SIMD3<Float>(-0.05, 0.01, -1),
            right: SIMD3<Float>(0.05, 0.01, -1),
            up: SIMD3<Float>(0, 0.01, -1.05),
            down: SIMD3<Float>(0, 0.01, -0.95)
        )
        let context = CenteredTargetContext(
            floorEstimate: SceneFloorEstimate(y: 0, source: .peripheralDepth),
            regionCoverage: 0.68,
            regionTouchesImageEdge: true
        )

        let assessment = CenteredTargetValidator().assess(sample, context: context)

        #expect(assessment.validation == .rejected(.floorSurface))
        #expect(abs(assessment.elevationAboveFloorMeters ?? 1) < 0.02)
        #expect(assessment.absoluteUpNormal > 0.95)
    }

    @Test
    func singleNoisyFloorAssessmentDoesNotVetoAcceptedObjectFrames() {
        let policy = CenteredTargetCapturePolicy()

        let validation = policy.finalValidation(
            acceptedObjectFrameCount: 5,
            floorRejectedFrameCount: 1
        )

        #expect(validation == .valid)
    }

    @Test
    func consistentFloorMajorityRejectsCapture() {
        let policy = CenteredTargetCapturePolicy()

        let validation = policy.finalValidation(
            acceptedObjectFrameCount: 1,
            floorRejectedFrameCount: 5
        )

        #expect(validation == .rejected(.floorSurface))
    }

    @Test
    func peripheralDepthFindsLowestDenseFloorBandAmidClutter() throws {
        var points: [SIMD3<Float>] = []
        for index in 0..<90 {
            let noise = Float((index % 5) - 2) * 0.002
            points.append(SIMD3<Float>(Float(index) * 0.01, noise, -1))
        }
        for index in 0..<45 {
            points.append(SIMD3<Float>(0.4, 0.08 + Float(index) * 0.02, -1.4))
        }
        for index in 0..<35 {
            points.append(SIMD3<Float>(Float(index) * 0.01, 0.52, -0.9))
        }

        let estimate = try #require(PeripheralFloorEstimator().estimate(from: points))

        #expect(abs(estimate.y) < 0.02)
        #expect(estimate.source == .peripheralDepth)
    }

    @Test
    func floorBridgeCannotPullBackgroundIntoReticleSeededObject() throws {
        let width = 11
        let height = 9
        func index(_ x: Int, _ y: Int) -> Int { y * width + x }

        let objectIndices = Set(
            (2...6).flatMap { y in (4...6).map { x in index(x, y) } }
        )
        let floorIndices = Set((0..<width).map { x in index(x, 7) })
        let backgroundIndices = Set(
            (1...6).flatMap { y in (0...2).map { x in index(x, y) } }
        )
        let contaminatedIndices = objectIndices
            .union(floorIndices)
            .union(backgroundIndices)
        let region = DepthRegion(
            indices: contaminatedIndices.sorted(),
            seedDepthMeters: 1,
            bounds: PixelBounds(minX: 0, minY: 1, maxX: 10, maxY: 7)
        )

        var worldPointsByIndex: [Int: SIMD3<Float>] = [:]
        for contaminatedIndex in contaminatedIndices {
            let x = contaminatedIndex % width
            let y = contaminatedIndex / width
            let worldY: Float
            if floorIndices.contains(contaminatedIndex) {
                worldY = 0
            } else if objectIndices.contains(contaminatedIndex) {
                worldY = 0.05 + Float(6 - y) * 0.10
            } else {
                worldY = 0.08 + Float(6 - y) * 0.07
            }
            worldPointsByIndex[contaminatedIndex] = SIMD3<Float>(
                Float(x) * 0.05,
                worldY,
                -1 - Float(y) * 0.02
            )
        }

        let filtered = try #require(
            ReticleSeededObjectRegionFilter().filter(
                region: region,
                gridWidth: width,
                gridHeight: height,
                floorEstimate: SceneFloorEstimate(y: 0, source: .peripheralDepth),
                worldPointAt: { worldPointsByIndex[$0] }
            )
        )

        #expect(Set(filtered.indices) == objectIndices)
        #expect(filtered.bounds == PixelBounds(minX: 4, minY: 2, maxX: 6, maxY: 6))
    }

    @Test
    func measurementOutcomePreservesTargetRejectionReason() {
        let points = boxSurfacePoints(
            length: 0.8,
            width: 0.5,
            height: 0.6,
            yaw: 0
        )

        let outcome = MeasurementEstimator.outcome(
            from: points,
            frameCount: 10,
            targetValidation: .rejected(.floorSurface)
        )

        #expect(outcome == .failure(.targetRejected(.floorSurface)))
    }

    @Test
    func consistentFloorCapturePreservesReasonWithoutGeometryFrames() {
        let outcome = MeasurementEstimator.outcome(
            from: [],
            frameCount: 0,
            targetValidation: .rejected(.floorSurface)
        )

        #expect(outcome == .failure(.targetRejected(.floorSurface)))
    }

    @Test
    func measurementOutcomePreservesGeometryFailureReason() {
        let points = Array(repeating: SIMD3<Float>(0, 0, -1), count: 24)

        let outcome = MeasurementEstimator.outcome(from: points, frameCount: 3)

        #expect(
            outcome
                == .failure(
                    .geometry(.insufficientUniquePoints(actual: 1, minimum: 8))
                )
        )
    }

    @Test
    func invalidFloorTargetCannotReturnHighConfidenceMeasurement() throws {
        let misleadingFloorRegion = boxSurfacePoints(
            length: 2.1,
            width: 1.6,
            height: 0.8,
            yaw: .pi / 14
        )
        let unvalidated = try #require(
            MeasurementEstimator.estimate(
                from: misleadingFloorRegion,
                frameCount: 11,
                completenessEvidence: .independentViewpoints
            )
        )
        #expect(unvalidated.lengthMeters > 2)
        #expect(unvalidated.confidence == .high)

        let rejected = MeasurementEstimator.estimate(
            from: misleadingFloorRegion,
            frameCount: 11,
            targetValidation: .rejected(.floorSurface)
        )

        #expect(rejected == nil)
    }

    @Test
    func mapsSharedGeometryEstimateWithoutRecomputingDimensions() throws {
        let points = boxSurfacePoints(
            length: 1.18,
            width: 0.62,
            height: 0.74,
            yaw: .pi / 8
        )
        let geometry = try GravityAlignedBoundingBoxEstimator().estimate(points: points)

        let measurement = MeasurementEstimator.estimate(
            from: points,
            frameCount: 11,
            completenessEvidence: .independentViewpoints
        )

        let unwrapped = try #require(measurement)
        #expect(unwrapped.lengthMeters == geometry.dimensions.lengthMeters)
        #expect(unwrapped.widthMeters == geometry.dimensions.widthMeters)
        #expect(unwrapped.heightMeters == geometry.dimensions.heightMeters)
        #expect(unwrapped.sampleCount == geometry.diagnostics.inlierPointCount)
        #expect(unwrapped.frameCount == 11)
        #expect(unwrapped.confidence.rawValue == geometry.confidence.level.rawValue)
    }

    @Test
    func returnsNilWhenSharedGeometryEstimatorRejectsPointCloud() {
        let points = Array(repeating: SIMD3<Float>(0, 0, -1), count: 24)

        #expect(MeasurementEstimator.estimate(from: points, frameCount: 3) == nil)
    }

    @Test
    func denseSingleFrameEstimateCapsHighGeometryConfidenceAtMedium() throws {
        let points = boxSurfacePoints(
            length: 0.8,
            width: 0.5,
            height: 0.6,
            yaw: .pi / 10
        )
        let geometry = try GravityAlignedBoundingBoxEstimator().estimate(points: points)
        #expect(geometry.confidence.level == .high)

        let measurement = try #require(
            MeasurementEstimator.estimate(from: points, frameCount: 1)
        )

        #expect(measurement.lengthMeters == geometry.dimensions.lengthMeters)
        #expect(measurement.widthMeters == geometry.dimensions.widthMeters)
        #expect(measurement.heightMeters == geometry.dimensions.heightMeters)
        #expect(measurement.sampleCount == geometry.diagnostics.inlierPointCount)
        #expect(measurement.frameCount == 1)
        #expect(measurement.confidence == .medium)
    }

    @Test
    func multipleSameViewFramesDoNotClaimIndependentCompleteness() throws {
        let points = boxSurfacePoints(
            length: 0.8,
            width: 0.5,
            height: 0.6,
            yaw: .pi / 10
        )
        let geometry = try GravityAlignedBoundingBoxEstimator().estimate(points: points)
        #expect(geometry.confidence.level == .high)

        let measurement = try #require(
            MeasurementEstimator.estimate(from: points, frameCount: 2)
        )

        #expect(measurement.lengthMeters == geometry.dimensions.lengthMeters)
        #expect(measurement.widthMeters == geometry.dimensions.widthMeters)
        #expect(measurement.heightMeters == geometry.dimensions.heightMeters)
        #expect(measurement.sampleCount == geometry.diagnostics.inlierPointCount)
        #expect(measurement.frameCount == 2)
        #expect(measurement.confidence == .medium)
    }

    @Test
    func explicitIndependentViewEvidenceCanRetainHighGeometryConfidence() throws {
        let points = boxSurfacePoints(
            length: 0.8,
            width: 0.5,
            height: 0.6,
            yaw: .pi / 10
        )
        let geometry = try GravityAlignedBoundingBoxEstimator().estimate(points: points)
        #expect(geometry.confidence.level == .high)

        let measurement = try #require(
            MeasurementEstimator.estimate(
                from: points,
                frameCount: 2,
                completenessEvidence: .independentViewpoints
            )
        )

        #expect(measurement.confidence == .high)
    }

    @Test
    func captureEvidencePreservesRawGeometryCenterAndPointCloudConfidence() throws {
        let points = boxSurfacePoints(
            length: 0.8,
            width: 0.5,
            height: 0.6,
            yaw: .pi / 10
        )
        let geometry = try GravityAlignedBoundingBoxEstimator().estimate(points: points)
        #expect(geometry.confidence.level == .high)

        guard case .success(let evidence) = MeasurementEstimator.captureEvidenceOutcome(
            from: points,
            frameCount: 1
        ) else {
            Issue.record("expected dense capture evidence")
            return
        }

        #expect(evidence.geometryCenter == geometry.center)
        #expect(evidence.pointCloudConfidence == .high)
        #expect(evidence.estimate.confidence == .medium)
        #expect(evidence.estimate.lengthMeters == geometry.dimensions.lengthMeters)
        #expect(evidence.estimate.widthMeters == geometry.dimensions.widthMeters)
        #expect(evidence.estimate.heightMeters == geometry.dimensions.heightMeters)
    }

    @Test
    func captureEvidenceCarriesYawOrientedBoundsFromTheAcceptedGeometry() throws {
        let points = boxSurfacePoints(
            length: 0.8,
            width: 0.5,
            height: 0.6,
            yaw: .pi / 10
        )
        let geometry = try GravityAlignedBoundingBoxEstimator().estimate(points: points)

        guard case .success(let evidence) = MeasurementEstimator.captureEvidenceOutcome(
            from: points,
            frameCount: 1
        ) else {
            Issue.record("expected capture evidence with target-lock bounds")
            return
        }
        let bounds = try #require(evidence.targetLockBounds)

        #expect(bounds.center == geometry.center)
        #expect(bounds.yawRadians == geometry.yawRadians)
        #expect(
            bounds.halfExtents == SIMD3<Float>(
                Float(geometry.dimensions.lengthMeters / 2),
                Float(geometry.dimensions.heightMeters / 2),
                Float(geometry.dimensions.widthMeters / 2)
            )
        )
        #expect(bounds.hasValidEvidence)
    }

    @Test
    func viewpointRequiresMinimumHorizontalBaseline() {
        let policy = MeasurementViewpointPolicy()
        let reference = angleCapture(position: SIMD3<Float>(-0.074, 0, 0))
        let belowThreshold = angleCapture(position: SIMD3<Float>(0.074, 0, 0))
        let aboveThreshold = angleCapture(position: SIMD3<Float>(0.076, 0, 0))

        #expect(
            policy.validate(
                belowThreshold,
                against: reference
            ) == .tooSimilar
        )
        #expect(
            policy.validate(
                aboveThreshold,
                against: reference
            ) == .distinct
        )
    }

    @Test
    func viewpointRequiresTwentyDegreeViewingDirectionChange() {
        let policy = MeasurementViewpointPolicy()
        let reference = angleCapture(position: SIMD3<Float>(0, 0, 1))
        let belowAngle = Float.pi * 19 / 180
        let aboveAngle = Float.pi * 21 / 180
        let tooSimilar = angleCapture(
            position: SIMD3<Float>(sin(belowAngle), 0, cos(belowAngle))
        )
        let distinct = angleCapture(
            position: SIMD3<Float>(sin(aboveAngle), 0, cos(aboveAngle))
        )

        #expect(
            policy.validate(
                tooSimilar,
                against: reference
            ) == .tooSimilar
        )
        #expect(
            policy.validate(
                distinct,
                against: reference
            ) == .distinct
        )
    }

    @Test
    func cameraTransformUsesARKitNegativeZAsHorizontalForward() {
        var transform = matrix_identity_float4x4
        transform.columns.3 = SIMD4<Float>(1, 2, 3, 1)

        let viewpoint = MeasurementCameraViewpoint(cameraTransform: transform)

        #expect(viewpoint.position == SIMD3<Float>(1, 2, 3))
        #expect(viewpoint.horizontalForward == SIMD2<Float>(0, -1))
        #expect(viewpoint.hasValidEvidence)
    }

    @Test
    func pitchOnlyCameraChangeWithSameHeadingRemainsTooSimilar() {
        let policy = MeasurementViewpointPolicy()
        var referenceTransform = matrix_identity_float4x4
        referenceTransform.columns.3 = SIMD4<Float>(0, 0, 1, 1)

        let pitch = Float.pi / 3
        var pitchedTransform = matrix_identity_float4x4
        pitchedTransform.columns.2 = SIMD4<Float>(0, sin(pitch), cos(pitch), 0)
        pitchedTransform.columns.3 = SIMD4<Float>(0, 0, 0.70, 1)

        let referenceViewpoint = MeasurementCameraViewpoint(
            cameraTransform: referenceTransform
        )
        let pitchedViewpoint = MeasurementCameraViewpoint(
            cameraTransform: pitchedTransform
        )
        let referenceEvidence = angleCapture(
            position: referenceViewpoint.position
        ).evidence
        let pitchedEvidence = angleCapture(
            position: pitchedViewpoint.position
        ).evidence
        let reference = MeasurementAngleCapture(
            evidence: referenceEvidence,
            viewpoint: referenceViewpoint
        )
        let pitched = MeasurementAngleCapture(
            evidence: pitchedEvidence,
            viewpoint: pitchedViewpoint
        )

        #expect(policy.validate(pitched, against: reference) == .tooSimilar)
    }

    @Test
    func viewpointValidationIsSymmetricDespiteFitCenterOrder() {
        let policy = MeasurementViewpointPolicy()
        let first = angleCapture(
            center: SIMD3<Float>(8, -3, 4),
            position: SIMD3<Float>(0, 0, 1),
            horizontalForward: SIMD2<Float>(0, -1)
        )
        let second = angleCapture(
            center: SIMD3<Float>(-5, 2, -7),
            position: SIMD3<Float>(1, 0, 0),
            horizontalForward: SIMD2<Float>(-1, 0)
        )

        #expect(policy.validate(second, against: first) == .distinct)
        #expect(policy.validate(first, against: second) == .distinct)
    }

    @Test
    func viewpointIgnoresLargeCandidateFitCenterDriftForDistinctCameraView() {
        let policy = MeasurementViewpointPolicy()
        let reference = angleCapture(
            length: meters(fromInches: 16),
            width: meters(fromInches: 10),
            height: meters(fromInches: 5),
            position: SIMD3<Float>(0, 0, 1)
        )
        let distinctViewWithLargeFitDrift = angleCapture(
            length: meters(fromInches: 16),
            width: meters(fromInches: 11),
            height: meters(fromInches: 5),
            center: SIMD3<Float>(2.5, -1.5, 3.0),
            position: SIMD3<Float>(1, 0, 0)
        )

        #expect(
            policy.validate(
                distinctViewWithLargeFitDrift,
                against: reference
            )
                == .distinct
        )
    }

    @Test
    func largeFitCenterDriftDoesNotTurnSameCameraViewIntoDistinctView() {
        let policy = MeasurementViewpointPolicy()
        let reference = angleCapture(
            length: meters(fromInches: 16),
            width: meters(fromInches: 10),
            height: meters(fromInches: 5),
            position: SIMD3<Float>(0, 0, 1)
        )
        let sameViewWithLargeFitDrift = angleCapture(
            length: meters(fromInches: 16),
            width: meters(fromInches: 11),
            height: meters(fromInches: 5),
            center: SIMD3<Float>(2.5, -1.5, 3.0),
            position: SIMD3<Float>(0.10, 0, 1)
        )

        #expect(
            policy.validate(
                sameViewWithLargeFitDrift,
                against: reference
            )
                == .tooSimilar
        )
    }

    @Test
    func movedObjectAndPhoneWithUnchangedRelativeViewRemainTooSimilar() {
        let policy = MeasurementViewpointPolicy()
        let reference = angleCapture(
            center: SIMD3<Float>(0, 0, 0),
            position: SIMD3<Float>(0, 0, 1),
            horizontalForward: SIMD2<Float>(0, -1)
        )
        let objectAndPhoneShiftedTogether = angleCapture(
            center: SIMD3<Float>(1, 0, 0),
            position: SIMD3<Float>(1, 0, 1),
            horizontalForward: SIMD2<Float>(0, -1)
        )

        #expect(
            policy.validate(objectAndPhoneShiftedTogether, against: reference)
                == .tooSimilar
        )
    }

    @Test
    func straightCameraMoveWithUnchangedViewDirectionRemainsTooSimilar() {
        let policy = MeasurementViewpointPolicy()
        let reference = angleCapture(
            position: SIMD3<Float>(0, 0, 1),
            horizontalForward: SIMD2<Float>(0, -1)
        )
        let closerAlongSameView = angleCapture(
            position: SIMD3<Float>(0, 0, 0.70),
            horizontalForward: SIMD2<Float>(0, -1)
        )

        #expect(
            policy.validate(closerAlongSameView, against: reference)
                == .tooSimilar
        )
    }

    @Test
    func trueOrbitWithChangedViewDirectionIsDistinct() {
        let policy = MeasurementViewpointPolicy()
        let reference = angleCapture(
            position: SIMD3<Float>(0, 0, 1),
            horizontalForward: SIMD2<Float>(0, -1)
        )
        let orbitingView = angleCapture(
            position: SIMD3<Float>(1, 0, 0),
            horizontalForward: SIMD2<Float>(-1, 0)
        )

        #expect(policy.validate(orbitingView, against: reference) == .distinct)
    }

    @Test
    func elevationDiversityRequiresTwentyCentimeterVerticalBaseline() {
        let policy = MeasurementElevationDiversityPolicy()
        let references = [angleCapture(position: SIMD3<Float>(0, 1, 1))]
        let belowThreshold = angleCapture(position: SIMD3<Float>(1, 1.199, 0))
        let aboveThreshold = angleCapture(position: SIMD3<Float>(1, 1.201, 0))

        #expect(!policy.addsDiversity(belowThreshold, comparedTo: references))
        #expect(policy.addsDiversity(aboveThreshold, comparedTo: references))
        #expect(!policy.hasDiversity(in: references + [belowThreshold]))
        #expect(policy.hasDiversity(in: references + [aboveThreshold]))
    }

    @Test
    func threeAgreeingViewsAcceptConservativeUpperAxisEnvelope() throws {
        var workflow = MultiAngleMeasurementWorkflow()
        let first = angleCapture(
            length: 0.60,
            width: 0.40,
            height: 0.50,
            sampleCount: 100,
            position: SIMD3<Float>(0, 0, 1)
        )
        let second = angleCapture(
            length: 0.62,
            width: 0.39,
            height: 0.51,
            sampleCount: 200,
            position: SIMD3<Float>(1, 0, 0)
        )
        let elevatedThird = angleCapture(
            length: 0.61,
            width: 0.395,
            height: 0.505,
            sampleCount: 300,
            position: SIMD3<Float>(0, 0.21, -1)
        )

        #expect(
            workflow.record(first)
                == .needsAnotherAngle(reason: .firstAngleCaptured, acceptedCount: 1)
        )
        #expect(
            workflow.record(second)
                == .needsAnotherAngle(reason: .thirdAngleRequired, acceptedCount: 2)
        )
        let progress = workflow.record(elevatedThird)
        guard case .accepted(let consensus) = progress else {
            Issue.record("expected three-view consensus with camera-height diversity")
            return
        }

        #expect(consensus.lengthMeters == 0.62)
        #expect(consensus.widthMeters == 0.40)
        #expect(consensus.heightMeters == 0.51)
        #expect(consensus.sampleCount == 600)
        #expect(consensus.frameCount == 3)
        #expect(consensus.comparisonAngleCount == 3)
        #expect(consensus.comparisonAgreementCount == 3)
        #expect(consensus.confidence == .high)
        #expect(first.evidence.estimate.lengthMeters == 0.60)
        #expect(second.evidence.estimate.widthMeters == 0.39)
    }

    @Test
    func agreeingFirstTwoAnglesNeverAcceptWithoutThirdAngle() {
        var workflow = MultiAngleMeasurementWorkflow()
        let first = angleCapture(position: SIMD3<Float>(0, 0, 1))
        let second = angleCapture(
            length: 0.61,
            width: 0.41,
            height: 0.51,
            position: SIMD3<Float>(1, 0, 0)
        )

        _ = workflow.record(first)

        #expect(
            workflow.record(second)
                == .needsAnotherAngle(reason: .thirdAngleRequired, acceptedCount: 2)
        )
        #expect(workflow.captures == [first, second])
    }

    @Test
    func thirdAngleWithoutElevationDiversityIsRejectedWithoutAppend() {
        var workflow = MultiAngleMeasurementWorkflow()
        let first = angleCapture(position: SIMD3<Float>(0, 1, 1))
        let second = angleCapture(position: SIMD3<Float>(1, 1.05, 0))
        let sameHeightThird = angleCapture(position: SIMD3<Float>(0, 0.95, -1))
        let elevatedRetry = angleCapture(position: SIMD3<Float>(0, 1.21, -1))

        _ = workflow.record(first)
        _ = workflow.record(second)

        #expect(
            workflow.record(sameHeightThird)
                == .needsAnotherAngle(reason: .elevationTooSimilar, acceptedCount: 2)
        )
        #expect(workflow.captures == [first, second])

        guard case .accepted = workflow.record(elevatedRetry) else {
            Issue.record("expected an elevated retry to complete three-view consensus")
            return
        }
        #expect(workflow.captures == [first, second, elevatedRetry])
    }

    @Test
    func repeatedThirdPoseCannotBorrowElevationFromTheOtherView() {
        let first = angleCapture(position: [0, 1.10, 1])
        let second = angleCapture(position: [1, 1.35, 0])
        let nearSecond = angleCapture(position: [0.98, 1.36, 0.02])
        let raisedSecond = angleCapture(position: [1, 1.60, 0])

        for retained in [[first, second], [second, first]] {
            var workflow = MultiAngleMeasurementWorkflow()
            workflow.record(retained[0])
            workflow.record(retained[1])
            for repeated in [first, second, nearSecond] {
                #expect(
                    workflow.record(repeated)
                        == .needsAnotherAngle(reason: .elevationTooSimilar, acceptedCount: 2)
                )
                #expect(workflow.captures == retained)
            }

            guard case .accepted(let estimate) = workflow.record(raisedSecond) else {
                Issue.record("A real height change near one saved view must remain retryable")
                continue
            }
            #expect(workflow.captures == retained + [raisedSecond])
            #expect(estimate.comparisonAgreementCount == 2)
        }
    }

    @Test
    func twoDistinctViewsThatDisagreeRequestAThirdAngle() {
        var workflow = MultiAngleMeasurementWorkflow()
        let first = angleCapture(position: SIMD3<Float>(0, 0, 1))
        let second = angleCapture(
            length: 0.70,
            position: SIMD3<Float>(1, 0, 0)
        )

        _ = workflow.record(first)

        #expect(
            workflow.record(second)
                == .needsAnotherAngle(reason: .dimensionsDisagree, acceptedCount: 2)
        )
        #expect(workflow.captures.count == 2)
    }

    @Test
    func largeFitCenterDriftStillRequiresThirdAngleWhenDimensionsDisagree() {
        var workflow = MultiAngleMeasurementWorkflow()
        let first = angleCapture(
            length: meters(fromInches: 16),
            width: meters(fromInches: 10),
            height: meters(fromInches: 5),
            position: SIMD3<Float>(0, 0, 1)
        )
        let dimensionallyDiscordant = angleCapture(
            length: meters(fromInches: 16),
            width: meters(fromInches: 12),
            height: meters(fromInches: 5),
            center: SIMD3<Float>(2.5, -1.5, 3.0),
            position: SIMD3<Float>(1, 0, 0)
        )

        _ = workflow.record(first)

        #expect(
            workflow.record(dimensionallyDiscordant)
                == .needsAnotherAngle(reason: .dimensionsDisagree, acceptedCount: 2)
        )
        #expect(workflow.captures == [first, dimensionallyDiscordant])
    }

    @Test
    func tooSimilarRetryIsNotAppendedAndLaterDistinctViewsCanResolve() throws {
        var workflow = MultiAngleMeasurementWorkflow()
        let first = angleCapture(position: SIMD3<Float>(0, 0, 1))
        let tooSimilar = angleCapture(
            length: 0.61,
            width: 0.41,
            height: 0.51,
            position: SIMD3<Float>(0.10, 0, 1)
        )
        let laterDistinct = angleCapture(
            length: 0.61,
            width: 0.41,
            height: 0.51,
            position: SIMD3<Float>(1, 0, 0)
        )
        let elevatedThird = angleCapture(
            length: 0.61,
            width: 0.41,
            height: 0.51,
            position: SIMD3<Float>(0, 0.21, -1)
        )

        _ = workflow.record(first)
        #expect(
            workflow.record(tooSimilar)
                == .needsAnotherAngle(reason: .viewpointTooSimilar, acceptedCount: 1)
        )
        #expect(workflow.captures == [first])

        #expect(
            workflow.record(laterDistinct)
                == .needsAnotherAngle(reason: .thirdAngleRequired, acceptedCount: 2)
        )
        guard case .accepted(let consensus) = workflow.record(elevatedThird) else {
            Issue.record("expected distinct second and elevated third views to resolve")
            return
        }
        #expect(workflow.captures == [first, laterDistinct, elevatedThird])
        #expect(consensus.comparisonAngleCount == 3)
        #expect(consensus.comparisonAgreementCount == 3)
    }

    @Test
    func largeFitCenterDriftAgreeingBoxViewsResolveWithoutRetryLoop() throws {
        var workflow = MultiAngleMeasurementWorkflow()
        let first = angleCapture(
            length: meters(fromInches: 16),
            width: meters(fromInches: 10),
            height: meters(fromInches: 5),
            position: SIMD3<Float>(0, 0, 1)
        )
        let agreeingDistinctView = angleCapture(
            length: meters(fromInches: 16),
            width: meters(fromInches: 11),
            height: meters(fromInches: 5),
            center: SIMD3<Float>(2.5, -1.5, 3.0),
            position: SIMD3<Float>(1, 0, 0)
        )
        let elevatedThird = angleCapture(
            length: meters(fromInches: 16),
            width: meters(fromInches: 11),
            height: meters(fromInches: 5),
            center: SIMD3<Float>(-3.0, 2.0, -2.5),
            position: SIMD3<Float>(0, 0.21, -1)
        )

        #expect(
            workflow.record(first)
                == .needsAnotherAngle(reason: .firstAngleCaptured, acceptedCount: 1)
        )
        #expect(
            workflow.record(agreeingDistinctView)
                == .needsAnotherAngle(reason: .thirdAngleRequired, acceptedCount: 2)
        )
        guard case .accepted(let consensus) = workflow.record(elevatedThird) else {
            Issue.record("expected three agreeing views to resolve despite fitted-center drift")
            return
        }
        #expect(workflow.captures == [first, agreeingDistinctView, elevatedThird])
        #expect(consensus.lengthMeters == meters(fromInches: 16))
        #expect(consensus.widthMeters == meters(fromInches: 11))
        #expect(consensus.heightMeters == meters(fromInches: 5))
        #expect(consensus.comparisonAngleCount == 3)
        #expect(consensus.comparisonAgreementCount == 3)
    }

    @Test
    func agreeingBoxConsensusIsInvariantToWhichAngleHasBadFitCenter() throws {
        let firstViewPosition = SIMD3<Float>(0, 0, 1)
        let secondViewPosition = SIMD3<Float>(1, 0, 0)
        let badFitCenter = SIMD3<Float>(2.5, -1.5, 3.0)

        var badFirstCenterWorkflow = MultiAngleMeasurementWorkflow()
        _ = badFirstCenterWorkflow.record(
            angleCapture(
                length: meters(fromInches: 16),
                width: meters(fromInches: 10),
                height: meters(fromInches: 5),
                center: badFitCenter,
                position: firstViewPosition
            )
        )
        _ = badFirstCenterWorkflow.record(
            angleCapture(
                length: meters(fromInches: 16),
                width: meters(fromInches: 11),
                height: meters(fromInches: 5),
                position: secondViewPosition
            )
        )
        let badFirstProgress = badFirstCenterWorkflow.record(
            angleCapture(
                length: meters(fromInches: 16),
                width: meters(fromInches: 11),
                height: meters(fromInches: 5),
                position: SIMD3<Float>(0, 0.21, -1)
            )
        )

        var badSecondCenterWorkflow = MultiAngleMeasurementWorkflow()
        _ = badSecondCenterWorkflow.record(
            angleCapture(
                length: meters(fromInches: 16),
                width: meters(fromInches: 10),
                height: meters(fromInches: 5),
                position: firstViewPosition
            )
        )
        _ = badSecondCenterWorkflow.record(
            angleCapture(
                length: meters(fromInches: 16),
                width: meters(fromInches: 11),
                height: meters(fromInches: 5),
                center: badFitCenter,
                position: secondViewPosition
            )
        )
        let badSecondProgress = badSecondCenterWorkflow.record(
            angleCapture(
                length: meters(fromInches: 16),
                width: meters(fromInches: 11),
                height: meters(fromInches: 5),
                position: SIMD3<Float>(0, 0.21, -1)
            )
        )

        guard case .accepted(let badFirstConsensus) = badFirstProgress,
              case .accepted(let badSecondConsensus) = badSecondProgress else {
            Issue.record("expected capture order to be independent of fitted-center quality")
            return
        }
        #expect(badFirstConsensus == badSecondConsensus)
    }

    @Test
    func largeFitCenterDriftThirdAngleCanResolveWithoutRetryLoop() throws {
        var workflow = MultiAngleMeasurementWorkflow()
        let first = angleCapture(
            length: meters(fromInches: 16),
            width: meters(fromInches: 12),
            height: meters(fromInches: 5),
            position: SIMD3<Float>(0, 0, 1),
            horizontalForward: SIMD2<Float>(0, -1)
        )
        let second = angleCapture(
            length: meters(fromInches: 16),
            width: meters(fromInches: 10),
            height: meters(fromInches: 5),
            center: SIMD3<Float>(2.5, -1.5, 3.0),
            position: SIMD3<Float>(1, 0, 0),
            horizontalForward: SIMD2<Float>(-1, 0)
        )
        let agreeingThird = angleCapture(
            length: meters(fromInches: 16),
            width: meters(fromInches: 12),
            height: meters(fromInches: 5),
            center: SIMD3<Float>(-3.0, 2.0, -2.5),
            position: SIMD3<Float>(0, 0.21, -1),
            horizontalForward: SIMD2<Float>(0, 1)
        )

        _ = workflow.record(first)
        #expect(
            workflow.record(second)
                == .needsAnotherAngle(reason: .dimensionsDisagree, acceptedCount: 2)
        )
        guard case .accepted(let consensus) = workflow.record(agreeingThird) else {
            Issue.record("expected the agreeing third angle to resolve despite center drift")
            return
        }
        #expect(workflow.captures == [first, second, agreeingThird])
        #expect(consensus.widthMeters == meters(fromInches: 12))
        #expect(consensus.comparisonAngleCount == 3)
        #expect(consensus.comparisonAgreementCount == 2)
    }

    @Test
    func elevatedThirdAngleMayResembleOneViewAndAgreeWithTheIndependentView() {
        let first = angleCapture(
            length: meters(fromInches: 16),
            width: meters(fromInches: 12),
            height: meters(fromInches: 5),
            position: SIMD3<Float>(0, 0, 1),
            horizontalForward: SIMD2<Float>(0, -1)
        )
        let second = angleCapture(
            length: meters(fromInches: 16),
            width: meters(fromInches: 10),
            height: meters(fromInches: 5),
            position: SIMD3<Float>(1, 0, 0),
            horizontalForward: SIMD2<Float>(-1, 0)
        )
        // This is a physically realizable elevated pose near the second
        // camera, looking back toward the target. It is too close to count as
        // independent from that view, but is independent from the first.
        let resemblesSecondView = angleCapture(
            length: meters(fromInches: 16),
            width: meters(fromInches: 12),
            height: meters(fromInches: 5),
            position: SIMD3<Float>(0.95, 0.21, 0.05),
            horizontalForward: SIMD2<Float>(-0.95, -0.05)
        )

        for retainedViews in [[first, second], [second, first]] {
            var workflow = MultiAngleMeasurementWorkflow()
            _ = workflow.record(retainedViews[0])
            #expect(
                workflow.record(retainedViews[1])
                    == .needsAnotherAngle(reason: .dimensionsDisagree, acceptedCount: 2)
            )
            guard case .accepted(let consensus) = workflow.record(resemblesSecondView) else {
                Issue.record(
                    "expected the final angle to agree with its independent saved view"
                )
                continue
            }
            #expect(workflow.captures == retainedViews + [resemblesSecondView])
            #expect(consensus.widthMeters == meters(fromInches: 12))
            #expect(consensus.comparisonAngleCount == 3)
            #expect(consensus.comparisonAgreementCount == 2)
        }
    }

    @Test
    func thirdAngleCannotResolveWithOnlyTheSavedViewItResembles() {
        var workflow = MultiAngleMeasurementWorkflow()
        let first = angleCapture(
            length: meters(fromInches: 16),
            width: meters(fromInches: 12),
            height: meters(fromInches: 5),
            position: SIMD3<Float>(0, 0, 1),
            horizontalForward: SIMD2<Float>(0, -1)
        )
        let independentSecond = angleCapture(
            length: meters(fromInches: 16),
            width: meters(fromInches: 10),
            height: meters(fromInches: 5),
            position: SIMD3<Float>(1, 0, 0),
            horizontalForward: SIMD2<Float>(-1, 0)
        )
        // Near the first camera and looking toward the target: admissible
        // because it differs from Angle 2, but not independent from Angle 1.
        let repeatsFirstMeasurement = angleCapture(
            length: meters(fromInches: 16),
            width: meters(fromInches: 12),
            height: meters(fromInches: 5),
            position: SIMD3<Float>(0.05, 0.21, 0.95),
            horizontalForward: SIMD2<Float>(-0.05, -0.95)
        )

        _ = workflow.record(first)
        #expect(
            workflow.record(independentSecond)
                == .needsAnotherAngle(reason: .dimensionsDisagree, acceptedCount: 2)
        )
        #expect(
            workflow.record(repeatsFirstMeasurement)
                == .inconsistent(.dimensionsInconsistent)
        )
        #expect(workflow.captures == [first, independentSecond, repeatsFirstMeasurement])
    }

    @Test
    func equalVolumeConsensusTieIsIndependentOfCaptureOrder() {
        let shared = angleCapture(
            length: 0.500,
            width: 0.500,
            height: 0.500,
            position: SIMD3<Float>(0, 0, 1)
        )
        let longerLower = angleCapture(
            length: 0.538,
            width: 0.500,
            height: 0.462,
            position: SIMD3<Float>(1, 0.21, 0)
        )
        let narrowerTaller = angleCapture(
            length: 0.500,
            width: 0.462,
            height: 0.538,
            position: SIMD3<Float>(0, 0.21, -1)
        )

        var firstOrder = MultiAngleMeasurementWorkflow()
        _ = firstOrder.record(shared)
        _ = firstOrder.record(longerLower)
        let firstProgress = firstOrder.record(narrowerTaller)

        var secondOrder = MultiAngleMeasurementWorkflow()
        _ = secondOrder.record(shared)
        _ = secondOrder.record(narrowerTaller)
        let secondProgress = secondOrder.record(longerLower)

        guard case .accepted(let firstConsensus) = firstProgress,
              case .accepted(let secondConsensus) = secondProgress else {
            Issue.record("expected both capture orders to resolve an independent agreeing pair")
            return
        }
        #expect(firstConsensus == secondConsensus)
        #expect(firstConsensus.lengthMeters == 0.538)
        #expect(firstConsensus.widthMeters == 0.500)
        #expect(firstConsensus.heightMeters == 0.500)
        #expect(firstConsensus.comparisonAngleCount == 3)
        #expect(firstConsensus.comparisonAgreementCount == 2)
    }

    @Test
    func thirdAngleSimilarToEverySavedViewIsRejectedWithoutAppend() {
        var workflow = MultiAngleMeasurementWorkflow()
        let first = angleCapture(
            position: SIMD3<Float>(0, 0, 1),
            horizontalForward: SIMD2<Float>(0, -1)
        )
        let second = angleCapture(
            position: SIMD3<Float>(1, 0, 0),
            horizontalForward: SIMD2<Float>(-1, 0)
        )
        let similarToBoth = angleCapture(
            position: SIMD3<Float>(0.05, 0.21, 1),
            horizontalForward: SIMD2<Float>(-1, 0)
        )

        _ = workflow.record(first)
        #expect(
            workflow.record(second)
                == .needsAnotherAngle(reason: .thirdAngleRequired, acceptedCount: 2)
        )
        #expect(
            workflow.record(similarToBoth)
                == .needsAnotherAngle(reason: .viewpointTooSimilar, acceptedCount: 2)
        )
        #expect(workflow.captures == [first, second])
    }

    @Test
    func invalidMeasurementRemainsTerminalWithoutAppendingCapture() {
        var workflow = MultiAngleMeasurementWorkflow()
        let invalid = angleCapture(
            length: .nan,
            position: SIMD3<Float>(0, 0, 1)
        )

        #expect(workflow.record(invalid) == .inconsistent(.invalidMeasurement))
        #expect(workflow.captures.isEmpty)
    }

    @Test
    func nonfiniteSpatialEvidenceRemainsTerminalWithoutAppendingCandidate() {
        let first = angleCapture(position: SIMD3<Float>(0, 0, 1))

        var invalidCenterWorkflow = MultiAngleMeasurementWorkflow()
        _ = invalidCenterWorkflow.record(first)
        let invalidCenter = angleCapture(
            center: SIMD3<Float>(.nan, 0, 0),
            position: SIMD3<Float>(1, 0, 0)
        )
        #expect(
            invalidCenterWorkflow.record(invalidCenter)
                == .inconsistent(.invalidMeasurement)
        )
        #expect(invalidCenterWorkflow.captures == [first])

        var invalidCameraWorkflow = MultiAngleMeasurementWorkflow()
        _ = invalidCameraWorkflow.record(first)
        let invalidCamera = angleCapture(
            position: SIMD3<Float>(.infinity, 0, 0)
        )
        #expect(
            invalidCameraWorkflow.record(invalidCamera)
                == .inconsistent(.invalidMeasurement)
        )
        #expect(invalidCameraWorkflow.captures == [first])
    }

    @Test
    func nonfiniteOrZeroHorizontalForwardRemainsTerminal() {
        let first = angleCapture(position: SIMD3<Float>(0, 0, 1))

        let invalidForwards = [
            SIMD2<Float>(.nan, 0),
            SIMD2<Float>(.infinity, 0),
            SIMD2<Float>.zero,
        ]

        for invalidForward in invalidForwards {
            let invalidFirst = angleCapture(
                position: SIMD3<Float>(0, 0, 1),
                horizontalForward: invalidForward
            )
            var invalidFirstWorkflow = MultiAngleMeasurementWorkflow()
            #expect(
                invalidFirstWorkflow.record(invalidFirst)
                    == .inconsistent(.invalidMeasurement)
            )
            #expect(invalidFirstWorkflow.captures.isEmpty)

            var workflow = MultiAngleMeasurementWorkflow()
            _ = workflow.record(first)
            let invalidCandidate = angleCapture(
                position: SIMD3<Float>(1, 0, 0),
                horizontalForward: invalidForward
            )

            #expect(
                workflow.record(invalidCandidate)
                    == .inconsistent(.invalidMeasurement)
            )
            #expect(workflow.captures == [first])
        }
    }

    @Test
    func exactSuitcaseLargerSecondCannotBeDiscardedBySmallerThird() {
        var workflow = MultiAngleMeasurementWorkflow()
        let smallerFirst = angleCapture(
            length: meters(fromInches: 14),
            width: meters(fromInches: 10),
            height: meters(fromInches: 18),
            position: SIMD3<Float>(0, 0, 1)
        )
        let largerSecond = angleCapture(
            length: meters(fromInches: 16),
            width: meters(fromInches: 10),
            height: meters(fromInches: 22),
            position: SIMD3<Float>(1, 0, 0)
        )
        let smallerThird = angleCapture(
            length: meters(fromInches: 14),
            width: meters(fromInches: 10),
            height: meters(fromInches: 18),
            position: SIMD3<Float>(0, 0.21, -1)
        )

        _ = workflow.record(smallerFirst)
        #expect(
            workflow.record(largerSecond)
                == .needsAnotherAngle(reason: .dimensionsDisagree, acceptedCount: 2)
        )
        #expect(
            workflow.record(smallerThird)
                == .inconsistent(.dimensionsInconsistent)
        )
    }

    @Test
    func exactSuitcaseLargerFirstCannotBeDiscardedBySmallerThird() {
        var workflow = MultiAngleMeasurementWorkflow()
        let largerFirst = angleCapture(
            length: meters(fromInches: 16),
            width: meters(fromInches: 10),
            height: meters(fromInches: 22),
            position: SIMD3<Float>(0, 0, 1)
        )
        let smallerSecond = angleCapture(
            length: meters(fromInches: 14),
            width: meters(fromInches: 10),
            height: meters(fromInches: 18),
            position: SIMD3<Float>(1, 0, 0)
        )
        let smallerThird = angleCapture(
            length: meters(fromInches: 14),
            width: meters(fromInches: 10),
            height: meters(fromInches: 18),
            position: SIMD3<Float>(0, 0.21, -1)
        )

        _ = workflow.record(largerFirst)
        #expect(
            workflow.record(smallerSecond)
                == .needsAnotherAngle(reason: .dimensionsDisagree, acceptedCount: 2)
        )
        #expect(
            workflow.record(smallerThird)
                == .inconsistent(.dimensionsInconsistent)
        )
    }

    @Test
    func exactSuitcaseLargerThirdResolvesWhenSmallerWasFirst() throws {
        var workflow = MultiAngleMeasurementWorkflow()
        let smallerFirst = angleCapture(
            length: meters(fromInches: 14),
            width: meters(fromInches: 10),
            height: meters(fromInches: 18),
            position: SIMD3<Float>(0, 0, 1)
        )
        let largerSecond = angleCapture(
            length: meters(fromInches: 16),
            width: meters(fromInches: 10),
            height: meters(fromInches: 22),
            center: SIMD3<Float>(0, 0.0508, 0),
            position: SIMD3<Float>(1, 0, 0)
        )
        let largerThird = angleCapture(
            length: meters(fromInches: 16),
            width: meters(fromInches: 10),
            height: meters(fromInches: 22),
            center: SIMD3<Float>(0, 0.0508, 0),
            position: SIMD3<Float>(0, 0.21, -1)
        )

        _ = workflow.record(smallerFirst)
        #expect(
            workflow.record(largerSecond)
                == .needsAnotherAngle(reason: .dimensionsDisagree, acceptedCount: 2)
        )
        let progress = workflow.record(largerThird)
        assertResolvedSuitcaseDimensions(progress)
    }

    @Test
    func exactSuitcaseLargerThirdResolvesWhenSmallerWasSecond() throws {
        var workflow = MultiAngleMeasurementWorkflow()
        let largerFirst = angleCapture(
            length: meters(fromInches: 16),
            width: meters(fromInches: 10),
            height: meters(fromInches: 22),
            position: SIMD3<Float>(0, 0, 1)
        )
        let smallerSecond = angleCapture(
            length: meters(fromInches: 14),
            width: meters(fromInches: 10),
            height: meters(fromInches: 18),
            position: SIMD3<Float>(1, 0, 0)
        )
        let largerThird = angleCapture(
            length: meters(fromInches: 16),
            width: meters(fromInches: 10),
            height: meters(fromInches: 22),
            position: SIMD3<Float>(0, 0.21, -1)
        )

        _ = workflow.record(largerFirst)
        #expect(
            workflow.record(smallerSecond)
                == .needsAnotherAngle(reason: .dimensionsDisagree, acceptedCount: 2)
        )
        let progress = workflow.record(largerThird)
        assertResolvedSuitcaseDimensions(progress)
    }

    @Test
    func thirdAngleUsesConservativeEnvelopeOfGloballyAgreeingPair() throws {
        var workflow = MultiAngleMeasurementWorkflow()
        let first = angleCapture(
            length: 0.60,
            width: 0.40,
            height: 0.50,
            sampleCount: 100,
            position: SIMD3<Float>(0, 0, 1)
        )
        let smallerDiscordantSecond = angleCapture(
            length: 0.50,
            width: 0.30,
            height: 0.40,
            sampleCount: 200,
            position: SIMD3<Float>(1, 0, 0)
        )
        let agreeingThird = angleCapture(
            length: 0.61,
            width: 0.41,
            height: 0.51,
            sampleCount: 300,
            position: SIMD3<Float>(0, 0.21, -1)
        )

        _ = workflow.record(first)
        #expect(
            workflow.record(smallerDiscordantSecond)
                == .needsAnotherAngle(reason: .dimensionsDisagree, acceptedCount: 2)
        )
        let progress = workflow.record(agreeingThird)
        guard case .accepted(let consensus) = progress else {
            Issue.record("expected the globally agreeing pair to resolve capture")
            return
        }

        #expect(consensus.lengthMeters == 0.61)
        #expect(consensus.widthMeters == 0.41)
        #expect(consensus.heightMeters == 0.51)
        #expect(consensus.sampleCount == 400)
        #expect(consensus.frameCount == 2)
        #expect(consensus.comparisonAngleCount == 3)
        #expect(consensus.comparisonAgreementCount == 2)
    }

    @Test
    func materiallyLargerDiscordantThirdPhotoCannotBeDiscarded() {
        var workflow = MultiAngleMeasurementWorkflow()
        let first = angleCapture(position: SIMD3<Float>(0, 0, 1))
        let largerDiscordantSecond = angleCapture(
            length: 0.80,
            width: 0.60,
            height: 0.70,
            position: SIMD3<Float>(1, 0, 0)
        )
        let agreeingThird = angleCapture(
            length: 0.61,
            width: 0.41,
            height: 0.51,
            position: SIMD3<Float>(0, 0.21, -1)
        )

        _ = workflow.record(first)
        _ = workflow.record(largerDiscordantSecond)

        #expect(
            workflow.record(agreeingThird)
                == .inconsistent(.dimensionsInconsistent)
        )
    }

    @Test
    func threeAnglesWithoutAnyGloballyAgreeingPairFailConsensus() {
        var workflow = MultiAngleMeasurementWorkflow()
        let first = angleCapture(
            length: 0.50,
            width: 0.30,
            height: 0.40,
            position: SIMD3<Float>(0, 0, 1)
        )
        let second = angleCapture(
            length: 0.60,
            width: 0.40,
            height: 0.50,
            position: SIMD3<Float>(1, 0, 0)
        )
        let third = angleCapture(
            length: 0.70,
            width: 0.50,
            height: 0.60,
            position: SIMD3<Float>(0, 0.21, -1)
        )

        _ = workflow.record(first)
        _ = workflow.record(second)

        #expect(workflow.record(third) == .inconsistent(.dimensionsInconsistent))
    }

    @Test
    func consensusNormalizesSwappedBaseAxesAcrossViewpoints() throws {
        var workflow = MultiAngleMeasurementWorkflow()
        let first = angleCapture(
            length: 0.60,
            width: 0.40,
            position: SIMD3<Float>(0, 0, 1)
        )
        let swapped = angleCapture(
            length: 0.40,
            width: 0.60,
            position: SIMD3<Float>(1, 0, 0)
        )
        let elevatedThird = angleCapture(
            length: 0.60,
            width: 0.40,
            position: SIMD3<Float>(0, 0.21, -1)
        )

        _ = workflow.record(first)
        #expect(
            workflow.record(swapped)
                == .needsAnotherAngle(reason: .thirdAngleRequired, acceptedCount: 2)
        )
        let progress = workflow.record(elevatedThird)
        guard case .accepted(let consensus) = progress else {
            Issue.record("expected swapped base axes to agree")
            return
        }

        #expect(consensus.lengthMeters == 0.60)
        #expect(consensus.widthMeters == 0.40)
        #expect(consensus.heightMeters == 0.50)
    }

    @Test
    func agreeingViewsWithGenuinelyMediumPointCloudRemainMedium() throws {
        var workflow = MultiAngleMeasurementWorkflow()
        let first = angleCapture(
            pointCloudConfidence: .medium,
            position: SIMD3<Float>(0, 0, 1)
        )
        let second = angleCapture(
            length: 0.61,
            width: 0.41,
            height: 0.51,
            pointCloudConfidence: .high,
            position: SIMD3<Float>(1, 0, 0)
        )
        let elevatedThird = angleCapture(
            length: 0.60,
            width: 0.40,
            height: 0.50,
            pointCloudConfidence: .high,
            position: SIMD3<Float>(0, 0.21, -1)
        )

        _ = workflow.record(first)
        _ = workflow.record(second)
        let progress = workflow.record(elevatedThird)
        guard case .accepted(let consensus) = progress else {
            Issue.record("expected agreeing medium-quality views to resolve")
            return
        }

        #expect(consensus.confidence == .medium)
    }

    @Test
    func axisAndVolumeAgreementThresholdsAreBothEnforced() {
        let policy = MultiAngleMeasurementConsensusPolicy()
        let reference = angleCapture(position: SIMD3<Float>(0, 0, 1)).evidence
        let justInsideAxisLimit = angleCapture(
            length: 0.60 + policy.maximumAxisDifferenceMeters - 0.000_001,
            position: SIMD3<Float>(1, 0, 0)
        ).evidence
        let justOutsideAxisLimit = angleCapture(
            length: 0.60 + policy.maximumAxisDifferenceMeters + 0.000_001,
            position: SIMD3<Float>(1, 0, 0)
        ).evidence
        let insideVolumeLimit = angleCapture(
            length: 0.60 * 1.06,
            width: 0.40 * 1.06,
            height: 0.50 * 1.06,
            position: SIMD3<Float>(1, 0, 0)
        ).evidence
        let outsideVolumeLimit = angleCapture(
            length: 0.60 * 1.065,
            width: 0.40 * 1.065,
            height: 0.50 * 1.065,
            position: SIMD3<Float>(1, 0, 0)
        ).evidence

        #expect(policy.measurementsAgree(reference, justInsideAxisLimit))
        #expect(!policy.measurementsAgree(reference, justOutsideAxisLimit))
        #expect(policy.measurementsAgree(reference, insideVolumeLimit))
        #expect(!policy.measurementsAgree(reference, outsideVolumeLimit))
    }

    @Test
    func firstHitDiagonalCannotPassTheDoorAndHigherViewsRecover() throws {
        func capture(
            _ yaw: Float, _ rise: Float, _ radius: Float = 1.5
        ) throws -> MeasurementAngleCapture {
            let view = try firstHitBoxView(yawDegrees: yaw, rise: rise, radius: radius)
            return try measuredAngle(view.points, from: view.viewpoint)
        }
        let low = try [capture(35, 0.30), capture(145, 0.30), capture(310, 0.51, 2.30)]
        var workflow = MultiAngleMeasurementWorkflow()
        for angle in low {
            #expect(workflow.record(angle) == .needsAnotherAngle(reason: .unclearShape, acceptedCount: 0))
        }
        #expect(workflow.captures.isEmpty)

        // General items need not have flat faces, but switching modes must
        // not allow contradictory world-space envelopes to corroborate.
        var general = MultiAngleMeasurementWorkflow()
        general.record(low[0], subject: .generalItem)
        #expect(general.captures.count == 1)
        for angle in low.dropFirst() {
            #expect(
                general.record(angle, subject: .generalItem)
                    == .needsAnotherAngle(reason: .unclearShape, acceptedCount: 1)
            )
        }

        let first = try capture(45, 1.10)
        let second = try capture(135, 1.10)
        workflow.record(first)
        workflow.record(second)
        #expect(workflow.captures.count == 2)
        let retry = workflow.record(low[2])
        guard case .needsAnotherAngle(.unclearShape, acceptedCount: 2) = retry else {
            Issue.record("An unclear final photo must leave the good pair retryable")
            return
        }
        #expect(workflow.captures.map(\.viewpoint) == [first.viewpoint, second.viewpoint])
        guard case .accepted(let fit) = workflow.record(try capture(315, 1.35)) else {
            Issue.record("Expected a reliable measurement after the higher retry")
            return
        }
        #expect(fit.comparisonAgreementCount == 3)
        #expect(abs(fit.lengthMeters - 0.6096) < 0.01)
        #expect(abs(fit.widthMeters - 0.508) < 0.01)
        #expect(abs(fit.heightMeters - 0.508) < 0.01)

        let vehicle = try AssignedVehicleSpec(
            name: "Tight cargo bay",
            interiorDimensions: ItemDimensions(lengthInches: 100, widthInches: 50, heightInches: 50),
            rearDoorOpening: DoorOpening(widthInches: 20, heightInches: 40)
        )
        let item = try PackingItem(
            name: "Carton",
            dimensions: ItemDimensions(
                lengthInches: fit.lengthMeters / 0.0254,
                widthInches: fit.widthMeters / 0.0254,
                heightInches: fit.heightMeters / 0.0254
            )
        )
        let result = PackingPlanner().evaluateAssignedVehicle(vehicle, carrying: [item])
        #expect(!result.passesListedChecks)
        #expect(result.rejections.contains { $0.constraint == .doorClearance(itemName: "Carton") })
    }

    @Test
    func sharedSurfaceCheckAllowsSmallDriftAndSquareSymmetryButRejectsADisplacedFit() throws {
        func capture(
            _ position: SIMD3<Float>, yaw: Float, offset: Float
        ) throws -> MeasurementAngleCapture {
            let points = boxSurfacePoints(length: 0.50, width: 0.50, height: 0.40, yaw: yaw)
                .map { $0 + SIMD3<Float>(offset, 0, 0) }
            return try measuredAngle(
                points, from: MeasurementCameraViewpoint(
                    position: position, horizontalForward: [-position.x, -position.z]
                )
            )
        }
        let first = try capture([0, 1, 1], yaw: 0, offset: 0)
        let second = try capture([1, 1, 0], yaw: .pi / 2, offset: 0.02)
        let displaced = try capture([0, 1.25, -1], yaw: .pi, offset: 0.25)
        let retry = try capture([0, 1.25, -1], yaw: .pi, offset: -0.01)
        var workflow = MultiAngleMeasurementWorkflow()
        workflow.record(first)
        workflow.record(second)
        guard case .needsAnotherAngle(.unclearShape, acceptedCount: 2) = workflow.record(displaced) else {
            Issue.record("Equal dimensions cannot validate surfaces in incompatible locations")
            return
        }
        guard case .accepted = workflow.record(retry) else {
            Issue.record("Small registration errors and equivalent yaw must remain valid")
            return
        }
    }

    @Test
    func obliqueFirstHitsDistinguishABoxTopFromAWallFloorCorner() throws {
        let estimator = GravityAlignedBoundingBoxEstimator()
        for rise: Float in [0.52, 0.70, 0.90] {
            let view = try firstHitBoxView(yawDegrees: 45, rise: rise)
            let fit = try estimator.estimate(points: view.points)
            #expect(abs(fit.dimensions.lengthMeters - 0.6096) < 0.01)
            #expect(abs(fit.dimensions.widthMeters - 0.508) < 0.01)
            #expect(abs(fit.dimensions.heightMeters - 0.508) < 0.01)

            // Keep the same two vertical faces, footprint and sampling
            // density, but move the horizontal return to the floor.
            let corner = view.points.map { SIMD3<Float>($0.x, -$0.y, $0.z) }
            #expect(throws: BoundingBoxEstimationError.groundPlaneContamination) {
                try estimator.estimate(points: corner)
            }
        }
    }

    @Test
    func grazingViewsWithoutFloorEvidenceRequestMoreOfTheTop() throws {
        let expected = MeasurementCaptureEvidenceOutcome.failure(.geometry(.insufficientTopCoverage))
        for rise: Float in [0.27, 0.30, 0.36] {
            let view = try firstHitBoxView(yawDegrees: 45, rise: rise)
            let result = MeasurementEstimator.captureEvidenceOutcome(from: view.points, frameCount: 1)
            #expect(result == expected)
        }
    }

    @Test
    func acceptsOneContributingDepthFrameForPhotoCapture() throws {
        let points = boxSurfacePoints(
            length: 0.8,
            width: 0.5,
            height: 0.6,
            yaw: 0
        )

        let measurement = try #require(
            MeasurementEstimator.estimate(from: points, frameCount: 1)
        )

        #expect(measurement.frameCount == 1)
    }

    private func measuredAngle(
        _ points: [SIMD3<Float>],
        from viewpoint: MeasurementCameraViewpoint
    ) throws -> MeasurementAngleCapture {
        let outcome = MeasurementEstimator.captureEvidenceOutcome(from: points, frameCount: 1)
        let evidence: MeasurementCaptureEvidence? = if case .success(let value) = outcome {
            value
        } else {
            nil
        }
        return MeasurementAngleCapture(evidence: try #require(evidence), viewpoint: viewpoint)
    }

    /// Opaque 24 × 20 × 20 inch carton. Intersect each camera ray with the
    /// three axis slabs and supply only the entry depth, never a hidden face.
    private func firstHitBoxView(
        yawDegrees: Float,
        rise: Float,
        radius: Float = 1.5
    ) throws -> (points: [SIMD3<Float>], viewpoint: MeasurementCameraViewpoint) {
        let halfExtents = SIMD3<Float>(0.3048, 0.254, 0.254)
        let yaw = yawDegrees * Float.pi / 180
        let eye = SIMD3<Float>(radius * cos(yaw), rise, radius * sin(yaw))
        let forward = simd_normalize(-eye)
        let side = simd_normalize(simd_cross(forward, [0, 1, 0]))
        let up = simd_cross(side, forward)
        let width = 256, height = 192
        let focalLength: Float = 210
        let cx = Float(width) / 2, cy = Float(height) / 2
        var depths = [Float](repeating: 0, count: width * height)
        var labels = [UInt32](repeating: 0, count: depths.count)
        for y in 0..<height {
            for x in 0..<width {
                let ray = forward - up * ((Float(x) + 0.5 - cx) / focalLength)
                    - side * ((Float(y) + 0.5 - cy) / focalLength)
                let a = (-halfExtents - eye) / ray
                let b = (halfExtents - eye) / ray
                let entry = simd_reduce_max(simd_min(a, b))
                let exit = simd_reduce_min(simd_max(a, b))
                guard entry > 0, entry <= exit else { continue }
                depths[y * width + x] = entry
                labels[y * width + x] = 1
            }
        }

        let camera = simd_float4x4(columns: (
            SIMD4<Float>(-up, 0), SIMD4<Float>(side, 0),
            SIMD4<Float>(-forward, 0), SIMD4<Float>(eye, 1)
        ))
        let calibration = PhotoCameraCalibration(
            imageWidth: width, imageHeight: height,
            intrinsics: simd_float3x3(columns: (
                [focalLength, 0, 0], [0, focalLength, 0], [cx, cy, 1]
            )),
            cameraTransform: camera
        )
        var measurement = PhotoObjectMeasurement()
        measurement.policy.protectedEdgeMarginPixels = 3
        let cloud = try measurement.makePointCloud(
            labelMask: PhotoInstanceLabelMask(width: width, height: height, labels: labels),
            depthGrid: DepthGrid(
                width: width, height: height, depths: depths,
                confidences: [UInt8](repeating: 2, count: depths.count)
            ),
            calibration: calibration,
            prompt: .target(normalizedImagePoint: [0.5, 0.5])
        )
        return (cloud.worldPoints, MeasurementCameraViewpoint(cameraTransform: camera))
    }

    private func angleCapture(
        length: Double = 0.60,
        width: Double = 0.40,
        height: Double = 0.50,
        sampleCount: Int = 100,
        pointCloudConfidence: ScanConfidence = .high,
        center: SIMD3<Float> = .zero,
        position: SIMD3<Float>,
        horizontalForward: SIMD2<Float>? = nil
    ) -> MeasurementAngleCapture {
        let derivedForward = SIMD2<Float>(-position.x, -position.z)
        let resolvedForward: SIMD2<Float>
        if let horizontalForward {
            resolvedForward = horizontalForward
        } else if simd_length(derivedForward) > 0.0001 {
            resolvedForward = simd_normalize(derivedForward)
        } else {
            resolvedForward = SIMD2<Float>(0, -1)
        }

        return MeasurementAngleCapture(
            evidence: MeasurementCaptureEvidence(
                estimate: MeasurementEstimate(
                    lengthMeters: length,
                    widthMeters: width,
                    heightMeters: height,
                    confidence: pointCloudConfidence == .high ? .medium : pointCloudConfidence,
                    sampleCount: sampleCount,
                    frameCount: 1
                ),
                pointCloudConfidence: pointCloudConfidence,
                geometryCenter: center
            ),
            viewpoint: MeasurementCameraViewpoint(
                position: position,
                horizontalForward: resolvedForward
            )
        )
    }

    private func assertResolvedSuitcaseDimensions(
        _ progress: MultiAngleMeasurementProgress,
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        guard case .accepted(let consensus) = progress else {
            Issue.record("expected the two larger suitcase captures to resolve", sourceLocation: sourceLocation)
            return
        }
        #expect(
            consensus.lengthMeters == meters(fromInches: 16),
            sourceLocation: sourceLocation
        )
        #expect(
            consensus.widthMeters == meters(fromInches: 10),
            sourceLocation: sourceLocation
        )
        #expect(
            consensus.heightMeters == meters(fromInches: 22),
            sourceLocation: sourceLocation
        )
        #expect(consensus.comparisonAngleCount == 3, sourceLocation: sourceLocation)
        #expect(consensus.comparisonAgreementCount == 2, sourceLocation: sourceLocation)
    }

    private func meters(fromInches inches: Double) -> Double {
        inches * 0.0254
    }

    private func boxSurfacePoints(
        length: Float,
        width: Float,
        height: Float,
        yaw: Float
    ) -> [SIMD3<Float>] {
        let cosine = cos(yaw)
        let sine = sin(yaw)

        func rotated(x: Float, y: Float, z: Float) -> SIMD3<Float> {
            SIMD3<Float>(
                x * cosine - z * sine,
                y,
                x * sine + z * cosine
            )
        }

        var points: [SIMD3<Float>] = []
        let xSteps = 24
        let ySteps = 16
        let zSteps = 18

        for xIndex in 0...xSteps {
            let x = -length / 2 + length * Float(xIndex) / Float(xSteps)
            for yIndex in 0...ySteps {
                let y = height * Float(yIndex) / Float(ySteps)
                points.append(rotated(x: x, y: y, z: -width / 2))
                points.append(rotated(x: x, y: y, z: width / 2))
            }
        }
        for zIndex in 0...zSteps {
            let z = -width / 2 + width * Float(zIndex) / Float(zSteps)
            for yIndex in 0...ySteps {
                let y = height * Float(yIndex) / Float(ySteps)
                points.append(rotated(x: -length / 2, y: y, z: z))
                points.append(rotated(x: length / 2, y: y, z: z))
            }
        }
        for xIndex in 0...xSteps {
            let x = -length / 2 + length * Float(xIndex) / Float(xSteps)
            for zIndex in 0...zSteps {
                let z = -width / 2 + width * Float(zIndex) / Float(zSteps)
                points.append(rotated(x: x, y: 0, z: z))
                points.append(rotated(x: x, y: height, z: z))
            }
        }
        return points
    }
}
