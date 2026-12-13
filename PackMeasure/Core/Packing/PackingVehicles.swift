import Foundation

struct DoorOpening: Codable, Hashable, Sendable {
    let widthInches: Double
    let heightInches: Double

    init(widthInches: Double, heightInches: Double) throws {
        guard widthInches.isFinite,
              heightInches.isFinite,
              widthInches > 0,
              heightInches > 0
        else {
            throw PackingDomainError.invalidDoorOpening
        }

        self.widthInches = widthInches
        self.heightInches = heightInches
    }
}

enum PackingLoadMix: String, CaseIterable, Codable, Hashable, Sendable {
    case boxes
    case mixedHousehold
    case bulkyFurniture

    var usableVolumeFraction: Double {
        switch self {
        case .boxes:
            0.825
        case .mixedHousehold:
            0.75
        case .bulkyFurniture:
            0.65
        }
    }

    var displayName: String {
        switch self {
        case .boxes:
            "Mostly boxes"
        case .mixedHousehold:
            "Mixed household"
        case .bulkyFurniture:
            "Bulky furniture"
        }
    }
}

struct PackingVehicleProfile: Identifiable, Codable, Hashable, Sendable {
    let id: String
    let name: String
    let interiorDimensions: ItemDimensions?
    let rearDoorOpening: DoorOpening?
    let advertisedCargoVolumeCubicFeet: Double
    let usableVolumeFraction: Double
    let notes: String

    init(
        id: String,
        name: String,
        interiorDimensions: ItemDimensions?,
        rearDoorOpening: DoorOpening?,
        advertisedCargoVolumeCubicFeet: Double,
        usableVolumeFraction: Double,
        notes: String = ""
    ) throws {
        let trimmedID = id.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedID.isEmpty,
              !trimmedName.isEmpty,
              advertisedCargoVolumeCubicFeet.isFinite,
              advertisedCargoVolumeCubicFeet > 0
        else {
            throw PackingDomainError.invalidVehicleProfile
        }
        guard usableVolumeFraction.isFinite,
              usableVolumeFraction > 0,
              usableVolumeFraction <= 1
        else {
            throw PackingDomainError.invalidUsableVolumeFraction
        }

        self.id = trimmedID
        self.name = trimmedName
        self.interiorDimensions = interiorDimensions
        self.rearDoorOpening = rearDoorOpening
        self.advertisedCargoVolumeCubicFeet = advertisedCargoVolumeCubicFeet
        self.usableVolumeFraction = usableVolumeFraction
        self.notes = notes
    }

    var usableCargoVolumeCubicFeet: Double {
        advertisedCargoVolumeCubicFeet * usableVolumeFraction
    }

    var cargoFloorAreaSquareFeet: Double? {
        interiorDimensions?.footprintSquareFeet
    }
}

enum PackingVehicleCatalog {
    /// Conservative planning profiles. Rental dimensions vary by location and
    /// exact vehicle, so the app must still tell the user to verify before booking.
    static func conservativeMovingFleet(
        loadMix: PackingLoadMix = .mixedHousehold
    ) -> [PackingVehicleProfile] {
        let utilization = loadMix.usableVolumeFraction
        let approximate = "Cargo and door dimensions are approximate and model-variable; verify the assigned vehicle before booking."

        return [
            makeProfile(
                id: "pacifica-minivan",
                name: "Chrysler Pacifica minivan",
                interior: nil,
                door: nil,
                grossVolume: 140.5,
                utilization: utilization,
                notes: "Maximum reported cargo length is about 99.5 in, but complete interior and door dimensions are unavailable; this profile cannot be auto-selected."
            ),
            makeProfile(
                id: "cargo-van",
                name: "U-Haul cargo van",
                interior: (114, 70, 52),
                door: (57, 49),
                grossVolume: 239,
                utilization: utilization,
                notes: approximate
            ),
            makeProfile(
                id: "sprinter-144",
                name: "Sprinter 144 high-roof van",
                interior: (133, 53, 68),
                door: (61, 61),
                grossVolume: 319,
                utilization: utilization,
                notes: "Uses the conservative 53 in wheel-well width rather than the wider 70 in upper cargo bay. \(approximate)"
            ),
            makeProfile(
                id: "uhaul-10-foot",
                name: "U-Haul 10 ft truck",
                interior: (119, 75, 73),
                door: (71, 67),
                grossVolume: 402,
                utilization: utilization,
                notes: approximate
            ),
            makeProfile(
                id: "promaster-high-roof",
                name: "Ram ProMaster high-roof van",
                interior: (120, 75, 77),
                door: nil,
                grossVolume: 463,
                utilization: utilization,
                notes: "Rear-door dimensions are not verified, so this profile cannot be auto-selected. \(approximate)"
            ),
            makeProfile(
                id: "uhaul-15-foot",
                name: "U-Haul 15 ft truck",
                interior: (180, 92, 86),
                door: (87, 77),
                grossVolume: 764,
                utilization: utilization,
                notes: approximate
            ),
            makeProfile(
                id: "uhaul-20-foot",
                name: "U-Haul 20 ft truck",
                interior: (233, 92, 85),
                door: (87, 77),
                grossVolume: 1_016,
                utilization: utilization,
                notes: approximate
            ),
            makeProfile(
                id: "uhaul-26-foot",
                name: "U-Haul 26 ft truck",
                interior: (314, 97, 99),
                door: (93, 82),
                grossVolume: 1_682,
                utilization: utilization,
                notes: approximate
            )
        ]
    }

    private static func makeProfile(
        id: String,
        name: String,
        interior: (Double, Double, Double)?,
        door: (Double, Double)?,
        grossVolume: Double,
        utilization: Double,
        notes: String
    ) -> PackingVehicleProfile {
        do {
            let interiorDimensions: ItemDimensions?
            if let interior {
                interiorDimensions = try ItemDimensions(
                    lengthInches: interior.0,
                    widthInches: interior.1,
                    heightInches: interior.2
                )
            } else {
                interiorDimensions = nil
            }

            let rearDoorOpening: DoorOpening?
            if let door {
                rearDoorOpening = try DoorOpening(
                    widthInches: door.0,
                    heightInches: door.1
                )
            } else {
                rearDoorOpening = nil
            }

            return try PackingVehicleProfile(
                id: id,
                name: name,
                interiorDimensions: interiorDimensions,
                rearDoorOpening: rearDoorOpening,
                advertisedCargoVolumeCubicFeet: grossVolume,
                usableVolumeFraction: utilization,
                notes: notes
            )
        } catch {
            preconditionFailure("Invalid built-in packing vehicle profile: \(error)")
        }
    }
}

enum PackingDimensionProvenance: String, Codable, Hashable, Sendable {
    case catalog
    case mixed
    case measured
    case unmeasured

    var title: String {
        switch self {
        case .catalog:
            "Catalog profile"
        case .mixed:
            "Catalog and entered measurements"
        case .measured:
            "Entered measurements"
        case .unmeasured:
            "Not measured"
        }
    }

    var dimensionDescription: String {
        switch self {
        case .catalog: "catalog"
        case .mixed: "partially measured"
        case .measured: "measured"
        case .unmeasured: "unmeasured"
        }
    }

    static func comparing(_ fields: [(name: String, changed: Bool)]) -> Self {
        if fields.allSatisfy({ !$0.changed }) { return .catalog }
        return fields.allSatisfy(\.changed) ? .measured : .mixed
    }

    func title(for fields: [(name: String, changed: Bool)]) -> String {
        guard self == .mixed, !fields.isEmpty else { return title }
        let entered = fields.filter(\.changed).map(\.name).joined(separator: ", ")
        let catalog = fields.filter { !$0.changed }.map(\.name).joined(separator: ", ")
        return "Entered \(entered) · catalog \(catalog)"
    }
}

struct AssignedVehicleSpec: Codable, Equatable, Sendable {
    var name: String
    var interiorDimensions: ItemDimensions?
    var rearDoorOpening: DoorOpening?
    var interiorProvenance: PackingDimensionProvenance
    var doorProvenance: PackingDimensionProvenance
    var catalogCargoVolumeCubicFeet: Double?

    // Keep the original values after an edit so reopening or reverting one
    // field never reclassifies the other axes. Older catalog records stored
    // the reference values directly in interiorDimensions/rearDoorOpening.
    private var originalCatalogInterior: ItemDimensions?
    private var originalCatalogDoor: DoorOpening?

    var catalogInterior: ItemDimensions? {
        interiorProvenance == .catalog ? interiorDimensions : originalCatalogInterior
    }

    var catalogDoor: DoorOpening? {
        doorProvenance == .catalog ? rearDoorOpening : originalCatalogDoor
    }

    private var interiorChanges: [(name: String, changed: Bool)] {
        guard let originalCatalogInterior, let interiorDimensions else { return [] }
        return [
            ("length", originalCatalogInterior.lengthInches != interiorDimensions.lengthInches),
            ("width", originalCatalogInterior.widthInches != interiorDimensions.widthInches),
            ("height", originalCatalogInterior.heightInches != interiorDimensions.heightInches)
        ]
    }

    private var doorChanges: [(name: String, changed: Bool)] {
        guard let originalCatalogDoor, let rearDoorOpening else { return [] }
        return [
            ("width", originalCatalogDoor.widthInches != rearDoorOpening.widthInches),
            ("height", originalCatalogDoor.heightInches != rearDoorOpening.heightInches)
        ]
    }

    var interiorSourceLabel: String { interiorProvenance.title(for: interiorChanges) }
    var doorSourceLabel: String { doorProvenance.title(for: doorChanges) }

    init(
        name: String,
        interiorDimensions: ItemDimensions?,
        rearDoorOpening: DoorOpening?,
        interiorProvenance: PackingDimensionProvenance = .measured,
        doorProvenance: PackingDimensionProvenance? = nil,
        catalogCargoVolumeCubicFeet: Double? = nil
    ) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        self.name = trimmed.isEmpty ? "Assigned vehicle" : trimmed
        self.interiorDimensions = interiorDimensions
        self.rearDoorOpening = rearDoorOpening
        self.interiorProvenance = interiorDimensions == nil ? .unmeasured : interiorProvenance
        self.doorProvenance = rearDoorOpening == nil ? .unmeasured : (doorProvenance ?? .measured)
        if interiorDimensions != nil,
           let catalogCargoVolumeCubicFeet,
           catalogCargoVolumeCubicFeet.isFinite,
           catalogCargoVolumeCubicFeet > 0 {
            self.catalogCargoVolumeCubicFeet = catalogCargoVolumeCubicFeet
        } else {
            self.catalogCargoVolumeCubicFeet = nil
        }
    }

    static func fromCatalog(_ profile: PackingVehicleProfile) -> AssignedVehicleSpec {
        AssignedVehicleSpec(
            name: profile.name,
            interiorDimensions: profile.interiorDimensions,
            rearDoorOpening: profile.rearDoorOpening,
            interiorProvenance: profile.interiorDimensions == nil ? .unmeasured : .catalog,
            doorProvenance: profile.rearDoorOpening == nil ? .unmeasured : .catalog,
            catalogCargoVolumeCubicFeet: profile.advertisedCargoVolumeCubicFeet
        )
    }

    func edited(name: String, interior: ItemDimensions, door: DoorOpening?) -> AssignedVehicleSpec {
        var result = AssignedVehicleSpec(
            name: name, interiorDimensions: interior, rearDoorOpening: door,
            catalogCargoVolumeCubicFeet: catalogCargoVolumeCubicFeet
        )
        if let catalogInterior {
            result.originalCatalogInterior = catalogInterior
            result.interiorProvenance = .comparing(result.interiorChanges)
            if result.interiorProvenance == .catalog { result.originalCatalogInterior = nil }
        }
        if let catalogDoor, door != nil {
            result.originalCatalogDoor = catalogDoor
            result.doorProvenance = .comparing(result.doorChanges)
            if result.doorProvenance == .catalog { result.originalCatalogDoor = nil }
        }
        return result
    }

    func profile(loadMix: PackingLoadMix) -> PackingVehicleProfile {
        let grossVolume: Double
        if let catalogVolume = catalogCargoVolumeCubicFeet,
           catalogVolume.isFinite,
           catalogVolume > 0 {
            // A tape measurement can shrink the available space. It cannot
            // establish that the vehicle exceeds its advertised capacity.
            grossVolume = interiorProvenance == .catalog
                ? catalogVolume
                : min(catalogVolume, max(Double.leastNormalMagnitude, interiorDimensions?.cubicFeet ?? catalogVolume))
        } else {
            grossVolume = max(0.1, interiorDimensions?.cubicFeet ?? 1)
        }
        do {
            return try PackingVehicleProfile(
                id: "assigned-vehicle",
                name: name,
                interiorDimensions: interiorDimensions,
                rearDoorOpening: rearDoorOpening,
                advertisedCargoVolumeCubicFeet: grossVolume,
                usableVolumeFraction: loadMix.usableVolumeFraction,
                notes: "Checks listed dimensions only. Payload capacity, 3D arrangement, and maneuvering path remain unverified."
            )
        } catch {
            preconditionFailure("AssignedVehicleSpec produced invalid profile: \(error)")
        }
    }
}
