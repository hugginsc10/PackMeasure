import Foundation
import Observation

enum InventoryPersistenceError: Error, LocalizedError {
    case loadUnavailable, saveFailed

    var errorDescription: String? {
        switch self {
        case .loadUnavailable:
            "Could not read saved inventory. Your saved file has been kept. Try reading it again before changing items."
        case .saveFailed:
            "Could not save inventory. Your changes have not been saved. Please try again."
        }
    }
}

@MainActor
@Observable
final class AppModel {
    private(set) var items: [MeasuredItem] = []
    var showingScanner = false
    var bannerMessage: String?
    private(set) var inventoryLoadFailed = false
    private(set) var loadMix: PackingLoadMix = .mixedHousehold
    private(set) var assignedVehicle: AssignedVehicleSpec?

    @ObservationIgnored private let store: any InventoryStoring
    @ObservationIgnored private var hasLoaded = false

    init(store: any InventoryStoring = InventoryStore()) {
        self.store = store
        self.loadMix = store.loadLoadMix()
        self.assignedVehicle = store.loadAssignedVehicle()
    }

    @discardableResult
    func loadIfNeeded() -> Bool {
        guard !hasLoaded else { return true }

        do {
            items = try store.load()
            loadMix = store.loadLoadMix()
            assignedVehicle = store.loadAssignedVehicle()
            hasLoaded = true
            inventoryLoadFailed = false
            bannerMessage = nil
            return true
        } catch {
            inventoryLoadFailed = true
            bannerMessage = InventoryPersistenceError.loadUnavailable.localizedDescription
            return false
        }
    }

    @discardableResult
    func addItem(
        name: String,
        estimate: MeasurementEstimate,
        quantity: Int,
        stackability: ItemStackability = .notStackable,
        orientationPolicy: ItemOrientationPolicy = .keepUpright
    ) -> Bool {
        guard loadIfNeeded() else { return false }
        guard MeasuredItem.validDimensions(estimate.lengthMeters, estimate.widthMeters, estimate.heightMeters) else {
            bannerMessage = MeasuredItem.dimensionGuidance
            return false
        }
        var next = items
        next.append(
            MeasuredItem(
                name: normalizedName(name),
                lengthMeters: estimate.lengthMeters,
                widthMeters: estimate.widthMeters,
                heightMeters: estimate.heightMeters,
                quantity: max(1, quantity),
                confidence: estimate.confidence,
                comparisonAngleCount: estimate.comparisonAngleCount,
                comparisonAgreementCount: estimate.comparisonAgreementCount,
                stackability: stackability,
                orientationPolicy: orientationPolicy
            )
        )
        return persist(next)
    }

    @discardableResult
    func updateItem(
        id: UUID,
        name: String,
        quantity: Int,
        stackability: ItemStackability,
        orientationPolicy: ItemOrientationPolicy,
        lengthMeters: Double? = nil,
        widthMeters: Double? = nil,
        heightMeters: Double? = nil,
        restoreOriginalDimensions: Bool = false
    ) -> Bool {
        guard loadIfNeeded() else { return false }
        guard let index = items.firstIndex(where: { $0.id == id }) else {
            return false
        }

        var next = items
        if restoreOriginalDimensions, let original = next[index].originalDimensions {
            next[index].lengthMeters = original.lengthMeters
            next[index].widthMeters = original.widthMeters
            next[index].heightMeters = original.heightMeters
            next[index].originalDimensions = nil
        } else if lengthMeters != nil || widthMeters != nil || heightMeters != nil {
            guard let lengthMeters, let widthMeters, let heightMeters,
                  MeasuredItem.validDimensions(lengthMeters, widthMeters, heightMeters) else {
                bannerMessage = MeasuredItem.dimensionGuidance
                return false
            }
            let current = next[index]
            let changed = !current.hasValidDimensions
                || abs(current.lengthMeters - lengthMeters) > 0.0001
                || abs(current.widthMeters - widthMeters) > 0.0001
                || abs(current.heightMeters - heightMeters) > 0.0001
            if changed {
                if let original = next[index].originalDimensions,
                   MeasuredItem.validDimensions(original.lengthMeters, original.widthMeters, original.heightMeters),
                   abs(original.lengthMeters - lengthMeters) <= 0.0001,
                   abs(original.widthMeters - widthMeters) <= 0.0001,
                   abs(original.heightMeters - heightMeters) <= 0.0001 {
                    next[index].lengthMeters = original.lengthMeters
                    next[index].widthMeters = original.widthMeters
                    next[index].heightMeters = original.heightMeters
                    next[index].originalDimensions = nil
                } else {
                    if next[index].originalDimensions == nil {
                        next[index].originalDimensions = OriginalItemDimensions(
                            lengthMeters: current.lengthMeters,
                            widthMeters: current.widthMeters,
                            heightMeters: current.heightMeters
                        )
                    }
                    next[index].lengthMeters = lengthMeters
                    next[index].widthMeters = widthMeters
                    next[index].heightMeters = heightMeters
                }
            }
        }
        guard next[index].hasValidDimensions else {
            bannerMessage = MeasuredItem.dimensionGuidance
            return false
        }
        next[index].name = normalizedName(name)
        next[index].quantity = max(1, quantity)
        next[index].stackability = stackability
        next[index].orientationPolicy = orientationPolicy
        return persist(next)
    }

    @discardableResult
    func setLoadMix(_ loadMix: PackingLoadMix) -> Bool {
        guard loadIfNeeded() else { return false }
        do {
            try store.saveLoadMix(loadMix)
            self.loadMix = loadMix
            bannerMessage = nil
            return true
        } catch {
            bannerMessage = InventoryPersistenceError.saveFailed.localizedDescription
            return false
        }
    }

    @discardableResult
    func setAssignedVehicle(_ assignedVehicle: AssignedVehicleSpec?) -> Bool {
        guard loadIfNeeded() else { return false }
        do {
            try store.saveAssignedVehicle(assignedVehicle)
            self.assignedVehicle = assignedVehicle
            bannerMessage = nil
            return true
        } catch {
            bannerMessage = InventoryPersistenceError.saveFailed.localizedDescription
            return false
        }
    }

    @discardableResult
    func deleteItems(at offsets: IndexSet) -> Bool {
        guard loadIfNeeded(), offsets.allSatisfy({ items.indices.contains($0) }) else { return false }
        var next = items
        next.remove(atOffsets: offsets)
        return persist(next)
    }

    var packingItems: [PackingItem] {
        items.compactMap(\.packingItem)
    }

    var packingSummary: PackingSummary {
        PackingPlanner().summary(for: packingItems)
    }

    private static let incompleteLoadMessage = "Correct the excluded item dimensions before checking a vehicle."

    var vehicleRecommendation: PackingVehicleRecommendation {
        let included = packingItems
        guard included.count == items.count else {
            return PackingVehicleRecommendation(
                vehicle: nil, summary: PackingPlanner().summary(for: included),
                reason: Self.incompleteLoadMessage, rejections: []
            )
        }
        return PackingPlanner().recommendVehicle(
            for: included,
            from: PackingVehicleCatalog.conservativeMovingFleet(loadMix: loadMix)
        )
    }

    var assignedVehicleEvaluation: AssignedVehicleEvaluation? {
        guard let assignedVehicle else { return nil }
        let included = packingItems
        guard included.count == items.count else {
            let vehicle = assignedVehicle.profile(loadMix: loadMix)
            return AssignedVehicleEvaluation(
                spec: assignedVehicle, vehicle: vehicle,
                summary: PackingPlanner().summary(for: included, in: vehicle),
                passesListedChecks: false, headline: Self.incompleteLoadMessage, rejections: [],
                unverifiedConstraintsNote: AssignedVehicleEvaluation.defaultUnverifiedConstraintsNote
            )
        }
        return PackingPlanner().evaluateAssignedVehicle(
            assignedVehicle,
            carrying: included,
            loadMix: loadMix
        )
    }

    /// Once a vehicle is selected, its cargo height can reduce the number of
    /// safe stack layers. When no vehicle fits, the largest measured profile
    /// keeps stack layers bounded instead of assuming unlimited ceiling height.
    var planningSummary: PackingSummary {
        vehicleRecommendation.summary
    }

    var ignoredPackingItemCount: Int {
        items.count - packingItems.count
    }

    func shareText(units: MeasurementUnits) -> String {
        let summary = planningSummary
        let recommendation = vehicleRecommendation
        var lines = [
            "PackMeasure Moving Load",
            "Saved pieces: \(summary.pieceCount) (\(items.count) \(items.count == 1 ? "entry" : "entries"))",
            "Load mix: \(loadMix.displayName)",
            "Cargo floor needed: \(units.areaFromSquareFeet(summary.requiredFloorSquareFeet)) (unstacked \(units.areaFromSquareFeet(summary.rawFootprintSquareFeet)))",
            "Cargo volume needed: \(units.volumeFromCubicFeet(summary.requiredCubicFeet))"
        ]
        if let vehicle = recommendation.vehicle {
            lines.append("Recommended vehicle: \(vehicle.name)")
        } else if packingItems.isEmpty {
            lines.append("Recommended vehicle: \(recommendation.reason)")
        } else {
            lines.append("Recommended vehicle: \(PackingMeasurementCopy.recommendation(recommendation, units: units))")
        }
        if let evaluation = assignedVehicleEvaluation {
            lines.append("Assigned vehicle: \(evaluation.spec.name) (\(evaluation.spec.interiorSourceLabel), rear door: \(evaluation.spec.doorSourceLabel))")
            lines.append("Assigned vehicle status: \(evaluation.headline)")
        }
        if ignoredPackingItemCount > 0 {
            let count = ignoredPackingItemCount
            lines.append(
                count == 1
                    ? "Warning: 1 saved item could not be included in totals because its dimensions are invalid."
                    : "Warning: \(count) saved items could not be included in totals because their dimensions are invalid."
            )
        }
        if !items.isEmpty {
            lines.append("")
            lines.append("Items:")
            for item in items {
                let dims = [item.lengthMeters, item.widthMeters, item.heightMeters]
                    .map { units.length(meters: $0) }
                    .joined(separator: " × ")
                let stackText: String = switch item.stackability {
                case .notStackable: "no stack"
                case let .stackable(maxLayers): "stack \(maxLayers) high"
                }
                let orientText = item.orientationPolicy == .keepUpright ? "upright" : "can rotate"
                let excludedSuffix = item.packingItem == nil ? " [excluded from totals: invalid dimensions]" : ""
                lines.append("- \(item.name) ×\(item.quantity): \(dims) (\(stackText), \(orientText))\(excludedSuffix)")
            }
        }
        return lines.joined(separator: "\n")
    }

    private func persist(_ next: [MeasuredItem]) -> Bool {
        do {
            try store.save(next)
            items = next
            bannerMessage = nil
            return true
        } catch {
            bannerMessage = InventoryPersistenceError.saveFailed.localizedDescription
            return false
        }
    }

    private func normalizedName(_ name: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "Scanned Item" : trimmed
    }
}
