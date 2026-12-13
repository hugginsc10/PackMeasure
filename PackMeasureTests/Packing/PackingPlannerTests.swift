import XCTest
@testable import PackMeasure

final class PackingPlannerTests: XCTestCase {
    func testItemDimensionsConvertToFloorAndVolumeUnits() throws {
        let dimensions = try ItemDimensions(
            lengthInches: 48,
            widthInches: 24,
            heightInches: 30
        )

        XCTAssertEqual(dimensions.footprintSquareFeet, 8, accuracy: 0.000_001)
        XCTAssertEqual(dimensions.cubicFeet, 20, accuracy: 0.000_001)
    }

    func testItemDimensionsRejectNonPositiveMeasurements() {
        XCTAssertThrowsError(
            try ItemDimensions(lengthInches: 0, widthInches: 24, heightInches: 30)
        ) { error in
            XCTAssertEqual(error as? PackingDomainError, .nonPositiveDimension)
        }
    }

    func testPackingItemAppliesQuantityToRawSpace() throws {
        let item = try PackingItem(
            name: "Medium box",
            dimensions: try ItemDimensions(
                lengthInches: 24,
                widthInches: 18,
                heightInches: 18
            ),
            quantity: 3
        )

        XCTAssertEqual(item.totalRawFootprintSquareFeet, 9, accuracy: 0.000_001)
        XCTAssertEqual(item.totalRawCubicFeet, 13.5, accuracy: 0.000_001)
    }

    func testPackingItemRejectsInvalidQuantityAndStackLimit() throws {
        let dimensions = try ItemDimensions(
            lengthInches: 24,
            widthInches: 18,
            heightInches: 18
        )

        XCTAssertThrowsError(
            try PackingItem(name: "Box", dimensions: dimensions, quantity: 0)
        ) { error in
            XCTAssertEqual(error as? PackingDomainError, .invalidQuantity)
        }
        XCTAssertThrowsError(
            try PackingItem(
                name: "Box",
                dimensions: dimensions,
                stackability: .stackable(maxLayers: 0)
            )
        ) { error in
            XCTAssertEqual(error as? PackingDomainError, .invalidStackLimit)
        }
    }

    func testSummaryIncludesAllowanceAndStackAdjustedFloorArea() throws {
        let planner = PackingPlanner(
            policy: try PackingPolicy(packingAllowanceFraction: 0.10)
        )
        let box = try PackingItem(
            name: "Cube box",
            dimensions: try ItemDimensions(
                lengthInches: 24,
                widthInches: 24,
                heightInches: 12
            ),
            quantity: 5,
            stackability: .stackable(maxLayers: 3)
        )

        let summary = planner.summary(for: [box])

        XCTAssertEqual(summary.pieceCount, 5)
        XCTAssertEqual(summary.rawFootprintSquareFeet, 20, accuracy: 0.000_001)
        XCTAssertEqual(summary.stackAdjustedFootprintSquareFeet, 8, accuracy: 0.000_001)
        XCTAssertEqual(summary.requiredFloorSquareFeet, 8.8, accuracy: 0.000_001)
        XCTAssertEqual(summary.rawCubicFeet, 20, accuracy: 0.000_001)
        XCTAssertEqual(summary.requiredCubicFeet, 22, accuracy: 0.000_001)
    }

    func testExtremeStackRatiosNeverExceedDeclaredLayersOrRequireIntegerConversion() throws {
        let van = try XCTUnwrap(PackingVehicleCatalog.conservativeMovingFleet().first { $0.id == "cargo-van" })
        let planner = PackingPlanner()
        for height in [1e-18, Double.leastNonzeroMagnitude] {
            var item = try PackingItem(
                name: "Flat box",
                dimensions: ItemDimensions(lengthInches: 12, widthInches: 12, heightInches: height),
                quantity: 5
            )
            XCTAssertEqual(planner.summary(for: [item], in: van).stackAdjustedFootprintSquareFeet, 5)
            item.stackability = .stackable(maxLayers: 2)
            XCTAssertEqual(planner.summary(for: [item], in: van).stackAdjustedFootprintSquareFeet, 3)
            item.stackability = .stackable(maxLayers: .max)
            XCTAssertEqual(planner.summary(for: [item], in: van).stackAdjustedFootprintSquareFeet, 1)
        }
    }

    func testNonStackableQuantityUsesOneFloorPositionPerPiece() throws {
        let planner = PackingPlanner(
            policy: try PackingPolicy(packingAllowanceFraction: 0.10)
        )
        let item = try PackingItem(
            name: "Fragile cube",
            dimensions: try ItemDimensions(
                lengthInches: 24,
                widthInches: 24,
                heightInches: 12
            ),
            quantity: 5
        )

        XCTAssertEqual(
            planner.summary(for: [item]).requiredFloorSquareFeet,
            22,
            accuracy: 0.000_001
        )
    }

    func testDefaultPolicyRequiresTwoInchesOfInteriorClearance() throws {
        let planner = PackingPlanner()
        let item = try PackingItem(
            name: "Nearly exact-length item",
            dimensions: try ItemDimensions(
                lengthInches: 99,
                widthInches: 40,
                heightInches: 40
            )
        )
        let vehicle = try makeVehicle(
            id: "tight-interior",
            name: "Tight interior",
            interior: (100, 60, 60),
            door: (60, 60),
            grossVolume: 500
        )

        let result = planner.recommendVehicle(for: [item], from: [vehicle])

        XCTAssertEqual(planner.policy.clearanceMarginInches, 2)
        XCTAssertNil(result.vehicle)
        XCTAssertEqual(
            result.rejections.first?.constraint,
            .interiorClearance(itemName: "Nearly exact-length item")
        )
    }

    func testDefaultPolicyRequiresDoorClearanceBeyondMeasuredObject() throws {
        let planner = PackingPlanner()
        let item = try PackingItem(
            name: "Door-tight cabinet",
            dimensions: try ItemDimensions(
                lengthInches: 40,
                widthInches: 49,
                heightInches: 49
            )
        )
        let vehicle = try makeVehicle(
            id: "tight-door",
            name: "Tight door",
            interior: (100, 100, 100),
            door: (50, 50),
            grossVolume: 500
        )

        let result = planner.recommendVehicle(for: [item], from: [vehicle])

        XCTAssertNil(result.vehicle)
        XCTAssertEqual(
            result.rejections.first?.constraint,
            .doorClearance(itemName: "Door-tight cabinet")
        )
    }

    func testClearanceMarginCanBeExplicitlyDisabled() throws {
        let policy = try PackingPolicy(
            packingAllowanceFraction: 0,
            clearanceMarginInches: 0
        )
        let planner = PackingPlanner(policy: policy)
        let item = try PackingItem(
            name: "Known exact-fit crate",
            dimensions: try ItemDimensions(
                lengthInches: 100,
                widthInches: 50,
                heightInches: 50
            )
        )
        let vehicle = try makeVehicle(
            id: "exact",
            name: "Exact-fit bay",
            interior: (100, 50, 50),
            door: (50, 50),
            grossVolume: 500
        )

        XCTAssertEqual(
            planner.recommendVehicle(for: [item], from: [vehicle]).vehicle?.id,
            "exact"
        )
    }

    func testVehicleHeightLimitsDeclaredStackingLayers() throws {
        let planner = PackingPlanner(
            policy: try PackingPolicy(packingAllowanceFraction: 0)
        )
        let boxes = try PackingItem(
            name: "Tall boxes",
            dimensions: try ItemDimensions(
                lengthInches: 24,
                widthInches: 24,
                heightInches: 24
            ),
            quantity: 6,
            stackability: .stackable(maxLayers: 3)
        )
        let lowRoof = try makeVehicle(
            id: "low",
            name: "Low roof",
            interior: (120, 72, 40),
            door: (70, 36),
            grossVolume: 500
        )
        let highRoof = try makeVehicle(
            id: "high",
            name: "High roof",
            interior: (120, 72, 72),
            door: (70, 70),
            grossVolume: 500
        )

        XCTAssertEqual(
            planner.summary(for: [boxes], in: lowRoof).requiredFloorSquareFeet,
            24,
            accuracy: 0.000_001
        )
        XCTAssertEqual(
            planner.summary(for: [boxes], in: highRoof).requiredFloorSquareFeet,
            12,
            accuracy: 0.000_001
        )
    }

    func testRecommendationChoosesSmallestSuitableProfileRegardlessOfInputOrder() throws {
        let planner = PackingPlanner(
            policy: try PackingPolicy(packingAllowanceFraction: 0.10)
        )
        let boxes = try PackingItem(
            name: "Moving boxes",
            dimensions: try ItemDimensions(
                lengthInches: 24,
                widthInches: 24,
                heightInches: 24
            ),
            quantity: 4,
            stackability: .stackable(maxLayers: 2)
        )
        let tooSmall = try makeVehicle(
            id: "small",
            name: "Small van",
            interior: (100, 60, 60),
            door: (55, 55),
            grossVolume: 40,
            utilization: 0.75
        )
        let suitable = try makeVehicle(
            id: "cargo",
            name: "Cargo van",
            interior: (114, 70, 52),
            door: (57, 49),
            grossVolume: 100,
            utilization: 0.75
        )
        let large = try makeVehicle(
            id: "truck",
            name: "Box truck",
            interior: (180, 92, 86),
            door: (87, 77),
            grossVolume: 500,
            utilization: 0.75
        )

        let result = planner.recommendVehicle(
            for: [boxes],
            from: [large, suitable, tooSmall]
        )

        XCTAssertEqual(result.vehicle?.id, "cargo")
        XCTAssertTrue(result.reason.contains("Cargo van"))
        XCTAssertTrue(result.reason.contains("8.8 ft²"))
        XCTAssertTrue(result.reason.contains("35.2 ft³"))
        XCTAssertTrue(result.reason.contains("10% packing allowance"))
        XCTAssertTrue(result.rejections.contains { rejection in
            guard rejection.vehicle.id == "small" else { return false }
            if case .insufficientVolume = rejection.constraint { return true }
            return false
        })
    }

    func testInteriorClearanceRejectsItemEvenWhenTotalVolumeFits() throws {
        let planner = PackingPlanner(
            policy: try PackingPolicy(packingAllowanceFraction: 0)
        )
        let longItem = try PackingItem(
            name: "Long sofa",
            dimensions: try ItemDimensions(
                lengthInches: 130,
                widthInches: 10,
                heightInches: 10
            )
        )
        let shortVan = try makeVehicle(
            id: "short",
            name: "Short van",
            interior: (120, 80, 80),
            door: (80, 80),
            grossVolume: 500
        )
        let longVan = try makeVehicle(
            id: "long",
            name: "Long van",
            interior: (140, 80, 80),
            door: (80, 80),
            grossVolume: 600
        )

        let result = planner.recommendVehicle(
            for: [longItem],
            from: [shortVan, longVan]
        )

        XCTAssertEqual(result.vehicle?.id, "long")
        XCTAssertTrue(result.rejections.contains { rejection in
            guard rejection.vehicle.id == "short" else { return false }
            if case .interiorClearance(itemName: "Long sofa") = rejection.constraint {
                return true
            }
            return false
        })
    }

    func testDoorOpeningRejectsItemThatFitsInsideCargoBay() throws {
        let planner = PackingPlanner(
            policy: try PackingPolicy(packingAllowanceFraction: 0)
        )
        let cube = try PackingItem(
            name: "Large cube",
            dimensions: try ItemDimensions(
                lengthInches: 50,
                widthInches: 50,
                heightInches: 50
            )
        )
        let narrowDoor = try makeVehicle(
            id: "narrow-door",
            name: "Narrow-door truck",
            interior: (100, 100, 100),
            door: (45, 45),
            grossVolume: 500
        )
        let wideDoor = try makeVehicle(
            id: "wide-door",
            name: "Wide-door truck",
            interior: (100, 100, 100),
            door: (60, 60),
            grossVolume: 600
        )

        let result = planner.recommendVehicle(
            for: [cube],
            from: [narrowDoor, wideDoor]
        )

        XCTAssertEqual(result.vehicle?.id, "wide-door")
        XCTAssertTrue(result.rejections.contains { rejection in
            guard rejection.vehicle.id == "narrow-door" else { return false }
            if case .doorClearance(itemName: "Large cube") = rejection.constraint {
                return true
            }
            return false
        })
    }

    func testMayRotateItemCanUseAValidSideOrientation() throws {
        let planner = PackingPlanner(
            policy: try PackingPolicy(packingAllowanceFraction: 0)
        )
        let item = try PackingItem(
            name: "Rotatable cabinet",
            dimensions: try ItemDimensions(
                lengthInches: 80,
                widthInches: 30,
                heightInches: 20
            ),
            orientationPolicy: .mayRotate
        )
        let vehicle = try makeVehicle(
            id: "upright-bay",
            name: "Tall cargo bay",
            interior: (60, 35, 85),
            door: (40, 85),
            grossVolume: 500
        )

        XCTAssertEqual(
            planner.recommendVehicle(for: [item], from: [vehicle]).vehicle?.id,
            "upright-bay"
        )
    }

    func testMissingDoorDataCannotProduceFalsePositiveRecommendation() throws {
        let planner = PackingPlanner(
            policy: try PackingPolicy(packingAllowanceFraction: 0)
        )
        let item = try PackingItem(
            name: "Chair",
            dimensions: try ItemDimensions(
                lengthInches: 30,
                widthInches: 30,
                heightInches: 36
            )
        )
        let incomplete = try PackingVehicleProfile(
            id: "unknown-door",
            name: "Unknown door van",
            interiorDimensions: try ItemDimensions(
                lengthInches: 120,
                widthInches: 72,
                heightInches: 72
            ),
            rearDoorOpening: nil,
            advertisedCargoVolumeCubicFeet: 300,
            usableVolumeFraction: 0.75
        )
        let complete = try makeVehicle(
            id: "complete",
            name: "Verified van",
            interior: (120, 72, 72),
            door: (60, 60),
            grossVolume: 400
        )

        let result = planner.recommendVehicle(
            for: [item],
            from: [complete, incomplete]
        )

        XCTAssertEqual(result.vehicle?.id, "complete")
        XCTAssertTrue(result.rejections.contains { rejection in
            rejection.vehicle.id == "unknown-door"
                && rejection.constraint == .missingDoorOpening
        })
    }

    func testNoSuitableVehicleExplainsBlockingItem() throws {
        let planner = PackingPlanner(
            policy: try PackingPolicy(packingAllowanceFraction: 0)
        )
        let item = try PackingItem(
            name: "Oversized sculpture",
            dimensions: try ItemDimensions(
                lengthInches: 200,
                widthInches: 100,
                heightInches: 100
            )
        )
        let vehicle = try makeVehicle(
            id: "truck",
            name: "Largest truck",
            interior: (180, 92, 86),
            door: (87, 77),
            grossVolume: 2_000
        )

        let result = planner.recommendVehicle(for: [item], from: [vehicle])

        XCTAssertNil(result.vehicle)
        XCTAssertTrue(result.reason.contains("Oversized sculpture"))
        XCTAssertTrue(result.reason.contains("Largest truck"))
    }

    func testNoSuitableVehicleSummaryKeepsStackHeightBoundedByLargestVehicle() throws {
        let planner = PackingPlanner(
            policy: try PackingPolicy(packingAllowanceFraction: 0)
        )
        let boxes = try PackingItem(
            name: "Tall stackable box",
            dimensions: try ItemDimensions(
                lengthInches: 24,
                widthInches: 24,
                heightInches: 24
            ),
            quantity: 6,
            stackability: .stackable(maxLayers: 20)
        )
        let oversized = try PackingItem(
            name: "Oversized beam",
            dimensions: try ItemDimensions(
                lengthInches: 216,
                widthInches: 12,
                heightInches: 12
            )
        )
        let vehicle = try makeVehicle(
            id: "truck",
            name: "Low-roof truck",
            interior: (180, 92, 50),
            door: (87, 48),
            grossVolume: 500
        )

        let result = planner.recommendVehicle(for: [boxes, oversized], from: [vehicle])

        XCTAssertNil(result.vehicle)
        XCTAssertEqual(result.summary.requiredFloorSquareFeet, 30, accuracy: 0.000_001)
    }

    func testEmptyInventoryDoesNotRecommendAVehicle() {
        let result = PackingPlanner().recommendVehicle(
            for: [],
            from: PackingVehicleCatalog.conservativeMovingFleet()
        )

        XCTAssertNil(result.vehicle)
        XCTAssertEqual(result.summary.pieceCount, 0)
        XCTAssertTrue(result.reason.contains("Add at least one item"))
    }

    func testLoadMixEfficienciesAreExplicit() {
        XCTAssertEqual(PackingLoadMix.boxes.usableVolumeFraction, 0.825)
        XCTAssertEqual(PackingLoadMix.mixedHousehold.usableVolumeFraction, 0.75)
        XCTAssertEqual(PackingLoadMix.bulkyFurniture.usableVolumeFraction, 0.65)
    }

    func testConservativeCatalogExposesPlanningAssumptions() {
        let fleet = PackingVehicleCatalog.conservativeMovingFleet(
            loadMix: .mixedHousehold
        )
        let cargoVan = fleet.first { $0.id == "cargo-van" }
        let tenFootTruck = fleet.first { $0.id == "uhaul-10-foot" }
        let pacifica = fleet.first { $0.id == "pacifica-minivan" }

        XCTAssertEqual(cargoVan?.advertisedCargoVolumeCubicFeet, 239)
        XCTAssertEqual(cargoVan?.usableVolumeFraction, 0.75)
        XCTAssertEqual(cargoVan?.interiorDimensions?.lengthInches, 114)
        XCTAssertEqual(cargoVan?.rearDoorOpening?.widthInches, 57)
        XCTAssertEqual(tenFootTruck?.advertisedCargoVolumeCubicFeet, 402)
        XCTAssertNil(pacifica?.interiorDimensions)
        XCTAssertTrue(cargoVan?.notes.contains("approximate") == true)
    }

    func testEvaluateAssignedVehiclePassesAndUsesPassesListedDimensionalChecksWording() throws {
        let catalogVan = try XCTUnwrap(PackingVehicleCatalog.conservativeMovingFleet().first(where: { $0.id == "cargo-van" }))
        let spec = AssignedVehicleSpec.fromCatalog(catalogVan)
        XCTAssertEqual(spec.interiorProvenance, .catalog)
        XCTAssertEqual(spec.doorProvenance, .catalog)

        let item = try PackingItem(
            name: "Medium box",
            dimensions: try ItemDimensions(lengthInches: 18, widthInches: 18, heightInches: 16),
            quantity: 2,
            stackability: .stackable(maxLayers: 3),
            orientationPolicy: .mayRotate
        )
        let evaluation = PackingPlanner().evaluateAssignedVehicle(spec, carrying: [item])

        XCTAssertTrue(evaluation.passesListedChecks)
        XCTAssertTrue(evaluation.rejections.isEmpty)
        XCTAssertEqual(evaluation.headline, "Passes listed dimensional checks")
        XCTAssertFalse(evaluation.headline.lowercased().contains("will load"))
        XCTAssertTrue(evaluation.unverifiedConstraintsNote.contains("Payload capacity"))
        XCTAssertTrue(evaluation.unverifiedConstraintsNote.contains("3D arrangement"))
        XCTAssertTrue(evaluation.unverifiedConstraintsNote.contains("maneuvering path"))
    }

    func testEvaluateAssignedVehicleRejectsUnmeasuredRearDoor() throws {
        let spec = AssignedVehicleSpec(
            name: "Lot cargo van",
            interiorDimensions: try ItemDimensions(lengthInches: 114, widthInches: 56, heightInches: 53),
            rearDoorOpening: nil,
            interiorProvenance: .measured,
            doorProvenance: .unmeasured
        )
        let item = try PackingItem(
            name: "Tote",
            dimensions: try ItemDimensions(lengthInches: 20, widthInches: 14, heightInches: 12),
            quantity: 1
        )
        let evaluation = PackingPlanner().evaluateAssignedVehicle(spec, carrying: [item])

        XCTAssertFalse(evaluation.passesListedChecks)
        XCTAssertEqual(evaluation.headline, "Does not pass listed dimensional checks")
        XCTAssertEqual(evaluation.rejections.map(\.constraint), [.missingDoorOpening])
    }

    func testEvaluateAssignedVehicleReportsEveryFailingItemAndConstraint() throws {
        let spec = AssignedVehicleSpec(
            name: "Measured compact van",
            interiorDimensions: try ItemDimensions(lengthInches: 72, widthInches: 48, heightInches: 48),
            rearDoorOpening: try DoorOpening(widthInches: 42, heightInches: 40),
            interiorProvenance: .measured,
            doorProvenance: .measured
        )
        let tooLongSofa = try PackingItem(
            name: "Long sofa",
            dimensions: try ItemDimensions(lengthInches: 84, widthInches: 34, heightInches: 32),
            quantity: 1,
            stackability: .notStackable,
            orientationPolicy: .keepUpright
        )
        let tallCabinet = try PackingItem(
            name: "Tall cabinet",
            dimensions: try ItemDimensions(lengthInches: 30, widthInches: 24, heightInches: 44),
            quantity: 1,
            stackability: .notStackable,
            orientationPolicy: .keepUpright
        )
        let bulkyCrates = try PackingItem(
            name: "Storage crate",
            dimensions: try ItemDimensions(lengthInches: 36, widthInches: 24, heightInches: 24),
            quantity: 5,
            stackability: .notStackable,
            orientationPolicy: .keepUpright
        )

        let evaluation = PackingPlanner().evaluateAssignedVehicle(
            spec,
            carrying: [tooLongSofa, tallCabinet, bulkyCrates]
        )

        XCTAssertFalse(evaluation.passesListedChecks)
        let constraints = evaluation.rejections.map(\.constraint)
        XCTAssertTrue(constraints.contains(.interiorClearance(itemName: "Long sofa")))
        XCTAssertTrue(constraints.contains(.doorClearance(itemName: "Tall cabinet")))
        XCTAssertTrue(constraints.contains(where: {
            if case .insufficientFloor = $0 { return true }
            return false
        }))
        XCTAssertTrue(constraints.contains(where: {
            if case .insufficientVolume = $0 { return true }
            return false
        }))
        XCTAssertTrue(evaluation.rejections.contains(where: { $0.reason.contains("measured cargo bay") }))
        XCTAssertTrue(evaluation.rejections.contains(where: { $0.reason.contains("measured rear door") }))
    }

    func testAssignedVehiclePreservesCatalogVolumeAndProvenanceWording() throws {
        let fifteenFootTruck = try XCTUnwrap(
            PackingVehicleCatalog.conservativeMovingFleet().first(where: { $0.id == "uhaul-15-foot" })
        )
        let spec = AssignedVehicleSpec.fromCatalog(fifteenFootTruck)
        let profile = spec.profile(loadMix: .mixedHousehold)

        XCTAssertEqual(profile.advertisedCargoVolumeCubicFeet, 764, accuracy: 0.001)
        XCTAssertEqual(profile.usableCargoVolumeCubicFeet, 573, accuracy: 0.001)

        let oversizedItem = try PackingItem(
            name: "Tall wardrobe",
            dimensions: try ItemDimensions(lengthInches: 200, widthInches: 40, heightInches: 85),
            quantity: 1,
            stackability: .notStackable,
            orientationPolicy: .keepUpright
        )
        let evaluation = PackingPlanner().evaluateAssignedVehicle(spec, carrying: [oversizedItem])
        XCTAssertTrue(evaluation.rejections.contains(where: { $0.reason.contains("catalog cargo bay") }))
        XCTAssertTrue(evaluation.rejections.contains(where: { $0.reason.contains("catalog rear door") }))
        XCTAssertFalse(evaluation.rejections.contains(where: { $0.reason.contains("measured cargo bay") }))
        XCTAssertFalse(evaluation.rejections.contains(where: { $0.reason.contains("measured rear door") }))
    }

    func testCatalogFormattingAndUnitRoundTripsCannotTurnVolumeFailureIntoPass() throws {
        let profile = try XCTUnwrap(PackingVehicleCatalog.conservativeMovingFleet().first { $0.id == "uhaul-15-foot" })
        let catalog = AssignedVehicleSpec.fromCatalog(profile)
        let carton = try PackingItem(
            name: "Carton",
            dimensions: ItemDimensions(lengthInches: 20, widthInches: 20, heightInches: 20),
            quantity: 115, stackability: .stackable(maxLayers: 4)
        )
        func check(_ draft: AssignedVehicleDraft) throws {
            let saved = try draft.validatedSpec()
            XCTAssertEqual(saved, catalog)
            let evaluation = PackingPlanner().evaluateAssignedVehicle(saved, carrying: [carton])
            XCTAssertEqual(evaluation.summary.requiredCubicFeet, 585.65, accuracy: 0.01)
            XCTAssertEqual(evaluation.vehicle.usableCargoVolumeCubicFeet, 573)
            XCTAssertFalse(evaluation.passesListedChecks)
            XCTAssertEqual(evaluation.rejections.map(\.constraint), [
                .insufficientVolume(requiredCubicFeet: evaluation.summary.requiredCubicFeet, availableCubicFeet: 573)
            ])
        }

        var draft = AssignedVehicleDraft(existing: catalog)
        try check(draft)
        draft.interiorLengthText = "180.0"
        draft.interiorWidthText = " 92,00 "
        draft.doorHeightText = "077.00"
        try check(draft)
        for _ in 0..<5 {
            draft.changeInputUnit(to: .centimeters)
            XCTAssertEqual(try XCTUnwrap(Double(draft.interiorLengthText)), 457.2, accuracy: 1e-9)
            draft.interiorLengthText = "457,200"
            try check(draft)
            draft.changeInputUnit(to: .inches)
            try check(draft)
        }
    }

    func testPartialMeasurementsKeepCatalogCeilingAndAxisSourcesAcrossReopen() throws {
        let profile = try XCTUnwrap(PackingVehicleCatalog.conservativeMovingFleet().first { $0.id == "uhaul-15-foot" })
        let catalog = AssignedVehicleSpec.fromCatalog(profile)
        var draft = AssignedVehicleDraft(existing: catalog)
        draft.interiorLengthText = "181"
        draft.doorWidthText = "85"
        draft.changeInputUnit(to: .centimeters)
        let edited = try draft.validatedSpec()
        XCTAssertEqual(edited.interiorProvenance, .mixed)
        XCTAssertEqual(edited.doorProvenance, .mixed)
        XCTAssertEqual(edited.interiorSourceLabel, "Entered length · catalog width, height")
        XCTAssertEqual(edited.doorSourceLabel, "Entered width · catalog height")
        XCTAssertEqual(edited.catalogCargoVolumeCubicFeet, 764)
        XCTAssertEqual(edited.profile(loadMix: .mixedHousehold).usableCargoVolumeCubicFeet, 573)

        let reopened = try JSONDecoder().decode(AssignedVehicleSpec.self, from: JSONEncoder().encode(edited))
        draft = AssignedVehicleDraft(existing: reopened)
        XCTAssertEqual(try draft.validatedSpec(), edited)
        draft.interiorWidthText = "70"
        let narrower = try draft.validatedSpec()
        XCTAssertEqual(narrower.interiorSourceLabel, "Entered length, width · catalog height")
        XCTAssertEqual(narrower.catalogCargoVolumeCubicFeet, 764)
        let smallerVolume = try XCTUnwrap(narrower.interiorDimensions).cubicFeet
        XCTAssertLessThan(smallerVolume, 764)
        XCTAssertEqual(narrower.profile(loadMix: .mixedHousehold).advertisedCargoVolumeCubicFeet, smallerVolume)

        draft.interiorWidthText = "93"
        draft.interiorHeightText = "87"
        let remeasured = try draft.validatedSpec()
        XCTAssertEqual(remeasured.interiorProvenance, .measured)
        XCTAssertEqual(remeasured.profile(loadMix: .mixedHousehold).usableCargoVolumeCubicFeet, 573)

        draft.interiorLengthText = "180.0"
        draft.interiorWidthText = "92"
        draft.interiorHeightText = "86"
        draft.doorWidthText = "87"
        XCTAssertEqual(try draft.validatedSpec(), catalog)
    }

    func testVehicleDraftValidatesNewMeasurementsAndKeepsDoorOptional() throws {
        var draft = AssignedVehicleDraft()
        draft.interiorLengthText = "180"
        draft.interiorWidthText = "92"
        draft.interiorHeightText = "86"
        XCTAssertThrowsError(try draft.validatedSpec())
        draft.doorMeasured = false
        let custom = try draft.validatedSpec()
        XCTAssertEqual(custom.interiorProvenance, .measured)
        XCTAssertEqual(custom.doorProvenance, .unmeasured)
        XCTAssertNil(custom.catalogCargoVolumeCubicFeet)
        XCTAssertEqual(custom.profile(loadMix: .mixedHousehold).usableCargoVolumeCubicFeet, 618.125)
        draft.interiorLengthText = "481"
        XCTAssertThrowsError(try draft.validatedSpec())
        draft.interiorLengthText = "invalid"
        draft.changeInputUnit(to: .centimeters)
        XCTAssertEqual(draft.interiorLengthText, "invalid")
        XCTAssertThrowsError(try draft.validatedSpec())
        draft.interiorLengthText = "1219.2"
        XCTAssertEqual(try draft.validatedSpec().interiorDimensions?.lengthInches, 480)
    }

    private func makeVehicle(
        id: String,
        name: String,
        interior: (length: Double, width: Double, height: Double),
        door: (width: Double, height: Double),
        grossVolume: Double,
        utilization: Double = 1
    ) throws -> PackingVehicleProfile {
        try PackingVehicleProfile(
            id: id,
            name: name,
            interiorDimensions: try ItemDimensions(
                lengthInches: interior.length,
                widthInches: interior.width,
                heightInches: interior.height
            ),
            rearDoorOpening: try DoorOpening(
                widthInches: door.width,
                heightInches: door.height
            ),
            advertisedCargoVolumeCubicFeet: grossVolume,
            usableVolumeFraction: utilization
        )
    }
}
