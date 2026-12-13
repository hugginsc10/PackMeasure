import Foundation

struct OriginalItemDimensions: Codable, Hashable, Sendable {
    var lengthMeters: Double
    var widthMeters: Double
    var heightMeters: Double
}

struct MeasuredItem: Identifiable, Codable, Hashable, Sendable {
    // Use the editor's 0.1 mm change tolerance as the minimum usable
    // dimension. Accept a single rounding step at unit-conversion boundaries.
    static let maximumDimensionInches = 480.0
    static let dimensionRangeMeters = 0.0001.nextDown...(maximumDimensionInches * 0.0254).nextUp
    static let dimensionGuidance = "Enter each dimension between 0.1 mm (about 0.004 in) and 40 ft (480 in)."

    static func validDimensions(_ length: Double, _ width: Double, _ height: Double) -> Bool {
        dimensionRangeMeters.contains(length)
            && dimensionRangeMeters.contains(width)
            && dimensionRangeMeters.contains(height)
    }

    var hasValidDimensions: Bool {
        Self.validDimensions(lengthMeters, widthMeters, heightMeters)
    }

    var id: UUID
    var name: String
    var lengthMeters: Double
    var widthMeters: Double
    var heightMeters: Double
    var quantity: Int
    var confidence: ScanConfidence
    var comparisonAngleCount: Int?
    var comparisonAgreementCount: Int?
    var capturedAt: Date
    var stackability: ItemStackability
    var orientationPolicy: ItemOrientationPolicy
    var originalDimensions: OriginalItemDimensions?

    init(
        id: UUID = UUID(),
        name: String,
        lengthMeters: Double,
        widthMeters: Double,
        heightMeters: Double,
        quantity: Int = 1,
        confidence: ScanConfidence,
        comparisonAngleCount: Int? = nil,
        comparisonAgreementCount: Int? = nil,
        capturedAt: Date = .now,
        stackability: ItemStackability = .notStackable,
        orientationPolicy: ItemOrientationPolicy = .keepUpright,
        originalDimensions: OriginalItemDimensions? = nil
    ) {
        self.id = id
        self.name = name
        self.lengthMeters = lengthMeters
        self.widthMeters = widthMeters
        self.heightMeters = heightMeters
        self.quantity = max(1, quantity)
        self.confidence = confidence
        self.comparisonAngleCount = comparisonAngleCount
        self.comparisonAgreementCount = comparisonAgreementCount
        self.capturedAt = capturedAt
        self.stackability = stackability
        self.orientationPolicy = orientationPolicy
        self.originalDimensions = originalDimensions
    }

    var footprintSquareFeet: Double {
        MeasurementMath.squareFeet(lengthMeters * widthMeters)
    }

    var volumeCubicFeet: Double {
        MeasurementMath.cubicFeet(lengthMeters * widthMeters * heightMeters)
    }

    var packingItem: PackingItem? {
        // Keep invalid legacy entries editable without using them for a fit.
        guard hasValidDimensions, let dimensions = try? ItemDimensions(
            lengthInches: MeasurementMath.inches(from: lengthMeters),
            widthInches: MeasurementMath.inches(from: widthMeters),
            heightInches: MeasurementMath.inches(from: heightMeters)
        ) else {
            return nil
        }

        return try? PackingItem(
            id: id,
            name: name,
            dimensions: dimensions,
            quantity: quantity,
            stackability: stackability,
            orientationPolicy: orientationPolicy
        )
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case name
        case lengthMeters
        case widthMeters
        case heightMeters
        case quantity
        case confidence
        case comparisonAngleCount
        case comparisonAgreementCount
        case capturedAt
        case stackability
        case orientationPolicy
        case originalDimensions
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? "Scanned Item"
        lengthMeters = try container.decode(Double.self, forKey: .lengthMeters)
        widthMeters = try container.decode(Double.self, forKey: .widthMeters)
        heightMeters = try container.decode(Double.self, forKey: .heightMeters)
        quantity = max(1, try container.decodeIfPresent(Int.self, forKey: .quantity) ?? 1)
        confidence = try container.decodeIfPresent(ScanConfidence.self, forKey: .confidence) ?? .low
        comparisonAngleCount = try container.decodeIfPresent(
            Int.self,
            forKey: .comparisonAngleCount
        )
        comparisonAgreementCount = try container.decodeIfPresent(
            Int.self,
            forKey: .comparisonAgreementCount
        )
        capturedAt = try container.decodeIfPresent(Date.self, forKey: .capturedAt) ?? .now
        stackability = try container.decodeIfPresent(ItemStackability.self, forKey: .stackability) ?? .notStackable
        orientationPolicy = try container.decodeIfPresent(
            ItemOrientationPolicy.self,
            forKey: .orientationPolicy
        ) ?? .keepUpright
        originalDimensions = try? container.decodeIfPresent(
            OriginalItemDimensions.self,
            forKey: .originalDimensions
        )
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encode(lengthMeters, forKey: .lengthMeters)
        try container.encode(widthMeters, forKey: .widthMeters)
        try container.encode(heightMeters, forKey: .heightMeters)
        try container.encode(quantity, forKey: .quantity)
        try container.encode(confidence, forKey: .confidence)
        try container.encodeIfPresent(comparisonAngleCount, forKey: .comparisonAngleCount)
        try container.encodeIfPresent(
            comparisonAgreementCount,
            forKey: .comparisonAgreementCount
        )
        try container.encode(capturedAt, forKey: .capturedAt)
        try container.encode(stackability, forKey: .stackability)
        try container.encode(orientationPolicy, forKey: .orientationPolicy)
        try container.encodeIfPresent(originalDimensions, forKey: .originalDimensions)
    }
}

struct MeasurementEstimate: Equatable, Sendable {
    var lengthMeters: Double
    var widthMeters: Double
    var heightMeters: Double
    var confidence: ScanConfidence
    var sampleCount: Int
    var frameCount: Int
    var comparisonAngleCount: Int? = nil
    var comparisonAgreementCount: Int? = nil

    var sortedBaseEdges: [Double] {
        [lengthMeters, widthMeters].sorted(by: >)
    }
}

enum ScanConfidence: String, Codable, CaseIterable, Sendable {
    case low
    case medium
    case high

    var title: String {
        rawValue.capitalized
    }

    var guidance: String {
        switch self {
        case .high:
            "Good scan quality"
        case .medium:
            "Usable, but a retake may tighten the estimate"
        case .low:
            "Low confidence. Retake before relying on this measurement"
        }
    }
}

enum ScannerPhase: Equatable {
    case checkingSupport
    case ready
    case scanning(progress: Double)
    case measured
    case unsupported(String)
    case failed(String)
}
