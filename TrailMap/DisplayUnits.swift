import Foundation

/// User-selectable unit for horizontal/route distances. Domain geometry,
/// search thresholds, routing, GPX/package payloads, and profiles remain in
/// meters; this type only controls presentation.
enum DisplayDistanceUnit: String, Codable, CaseIterable, Equatable, Sendable {
    case miles
    case kilometers

    var symbol: String {
        switch self {
        case .miles: "mi"
        case .kilometers: "km"
        }
    }

    var accessibilityName: String {
        switch self {
        case .miles: "miles"
        case .kilometers: "kilometers"
        }
    }
}

/// User-selectable unit for elevations and vertical gain/loss. It is
/// independent of the distance preference so mixed combinations are valid.
enum DisplayElevationUnit: String, Codable, CaseIterable, Equatable, Sendable {
    case feet
    case meters

    var symbol: String {
        switch self {
        case .feet: "ft"
        case .meters: "m"
        }
    }

    var accessibilityName: String {
        switch self {
        case .feet: "feet"
        case .meters: "meters"
        }
    }
}

/// Typed presentation preferences plus deterministic meter-to-display-unit
/// conversion helpers. Persisted values are stable strings so future UI can
/// read them through `@AppStorage` without depending on this formatter.
struct DisplayUnits: Equatable, Codable, Sendable {
    static let distancePreferenceKey = "displayDistanceUnit"
    static let elevationPreferenceKey = "displayElevationUnit"
    static let legacyMetricScaleKey = "metricScale"

    // These private migration sentinels make the legacy seed one-shot for
    // each independent preference. They are implementation details; callers
    // should read/write only the two preference keys above.
    private static let distanceMigrationKey = "displayDistanceUnitMigratedFromMetricScale"
    private static let elevationMigrationKey = "displayElevationUnitMigratedFromMetricScale"

    static let metersPerMile = 1_609.344
    static let feetPerMeter = 3.280839895013123
    static let fallback = DisplayUnits(distance: .miles, elevation: .feet)
    static let missingValuePlaceholder = "—"

    var distance: DisplayDistanceUnit
    var elevation: DisplayElevationUnit

    init(distance: DisplayDistanceUnit, elevation: DisplayElevationUnit) {
        self.distance = distance
        self.elevation = elevation
    }

    /// Seeds absent independent preferences from legacy `metricScale` once.
    ///
    /// `metricScale == true` means kilometers + meters; absent/false means
    /// the old imperial default. Each dimension is migrated independently.
    /// An already-present new value is never overwritten, including when one
    /// dimension was explicitly chosen before the other dimension migrated.
    static func migrateLegacyMetricScaleIfNeeded(in defaults: UserDefaults = .standard) {
        func migrate(preferenceKey: String, migrationKey: String, metricValue: String, imperialValue: String) {
            guard !defaults.bool(forKey: migrationKey) else { return }
            if defaults.object(forKey: preferenceKey) == nil {
                let metric = defaults.bool(forKey: legacyMetricScaleKey)
                defaults.set(metric ? metricValue : imperialValue, forKey: preferenceKey)
            }
            defaults.set(true, forKey: migrationKey)
        }
        migrate(preferenceKey: distancePreferenceKey,
                migrationKey: distanceMigrationKey,
                metricValue: DisplayDistanceUnit.kilometers.rawValue,
                imperialValue: DisplayDistanceUnit.miles.rawValue)
        migrate(preferenceKey: elevationPreferenceKey,
                migrationKey: elevationMigrationKey,
                metricValue: DisplayElevationUnit.meters.rawValue,
                imperialValue: DisplayElevationUnit.feet.rawValue)
    }

    /// Loads the persisted preferences, performing the one-time legacy seed
    /// first. Invalid or manually removed post-migration values fall back to
    /// the historical imperial presentation without rewriting user defaults.
    static func load(from defaults: UserDefaults = .standard) -> DisplayUnits {
        migrateLegacyMetricScaleIfNeeded(in: defaults)
        let distance = defaults.string(forKey: distancePreferenceKey)
            .flatMap(DisplayDistanceUnit.init(rawValue:)) ?? fallback.distance
        let elevation = defaults.string(forKey: elevationPreferenceKey)
            .flatMap(DisplayElevationUnit.init(rawValue:)) ?? fallback.elevation
        return DisplayUnits(distance: distance, elevation: elevation)
    }

    /// Persists both explicit choices. This also marks legacy migration as
    /// complete so a later migration pass cannot replace the explicit choice.
    func save(to defaults: UserDefaults = .standard) {
        defaults.set(distance.rawValue, forKey: Self.distancePreferenceKey)
        defaults.set(elevation.rawValue, forKey: Self.elevationPreferenceKey)
        defaults.set(true, forKey: Self.distanceMigrationKey)
        defaults.set(true, forKey: Self.elevationMigrationKey)
    }

    /// Unrounded horizontal value in the selected distance unit. Filtering
    /// and comparisons must continue to use the original meter value instead.
    func distanceValue(meters: Double) -> Double {
        switch distance {
        case .miles: meters / Self.metersPerMile
        case .kilometers: meters / 1_000
        }
    }

    /// Unrounded vertical value in the selected elevation unit. Filtering
    /// and comparisons must continue to use the original meter value instead.
    func elevationValue(meters: Double) -> Double {
        switch elevation {
        case .feet: meters * Self.feetPerMeter
        case .meters: meters
        }
    }

    private static func decimalString(_ value: Double,
                                      maximumFractionDigits: Int,
                                      locale: Locale,
                                      grouping: Bool = true) -> String {
        let formatter = NumberFormatter()
        formatter.locale = locale
        formatter.numberStyle = .decimal
        formatter.usesGroupingSeparator = grouping
        formatter.minimumFractionDigits = 0
        formatter.maximumFractionDigits = maximumFractionDigits
        formatter.roundingMode = .halfUp
        let normalized = abs(value) < 0.000_000_001 ? 0 : value
        return formatter.string(from: NSNumber(value: normalized)) ?? String(normalized)
    }

    private func distanceText(meters: Double, maximumFractionDigits: Int, locale: Locale) -> String {
        "\(Self.decimalString(distanceValue(meters: meters), maximumFractionDigits: maximumFractionDigits, locale: locale)) \(distance.symbol)"
    }

    private func elevationText(meters: Double, locale: Locale, sign: String? = nil) -> String {
        let rounded = elevationValue(meters: meters).rounded()
        let magnitude = Self.decimalString(abs(rounded), maximumFractionDigits: 0, locale: locale)
        let explicitSign = sign ?? (rounded < 0 ? "−" : "")
        return "\(explicitSign)\(magnitude) \(elevation.symbol)"
    }

    private func optionalDistanceText(meters: Double?, maximumFractionDigits: Int, locale: Locale) -> String {
        guard let meters, meters.isFinite else { return Self.missingValuePlaceholder }
        return distanceText(meters: meters, maximumFractionDigits: maximumFractionDigits, locale: locale)
    }

    private func optionalElevationText(meters: Double?, locale: Locale, sign: String? = nil) -> String {
        guard let meters, meters.isFinite else { return Self.missingValuePlaceholder }
        return elevationText(meters: meters, locale: locale, sign: sign)
    }

    // MARK: - Semantic presentation helpers

    /// Compact one-decimal distance used in route rows and selected-route summaries.
    func routeDistanceSummary(meters: Double?, locale: Locale = .current) -> String {
        optionalDistanceText(meters: meters, maximumFractionDigits: 1, locale: locale)
    }

    /// Compact signed elevation used when a route summary displays gain alone.
    func routeGainSummary(meters: Double?, locale: Locale = .current) -> String {
        optionalElevationText(meters: meters, locale: locale, sign: "+")
    }

    /// Compact signed elevation used when a route summary displays loss alone.
    func routeLossSummary(meters: Double?, locale: Locale = .current) -> String {
        optionalElevationText(meters: meters, locale: locale, sign: "−")
    }

    /// Combined gain/loss text. Inputs stay in meters and are rounded only at
    /// the final whole-display-unit presentation step.
    func gainLossSummary(gainMeters: Double?, lossMeters: Double?, locale: Locale = .current) -> String? {
        var parts: [String] = []
        if let gainMeters, gainMeters.isFinite {
            parts.append(elevationText(meters: gainMeters, locale: locale, sign: "+"))
        }
        if let lossMeters, lossMeters.isFinite {
            parts.append(elevationText(meters: lossMeters, locale: locale, sign: "−"))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " / ")
    }

    /// Axis distances intentionally match compact route-summary precision.
    func graphAxisDistanceLabel(meters: Double, locale: Locale = .current) -> String {
        distanceText(meters: meters, maximumFractionDigits: 1, locale: locale)
    }

    /// Cursor distances keep up to two decimals for useful scrub feedback.
    func graphCursorDistanceLabel(meters: Double, locale: Locale = .current) -> String {
        distanceText(meters: meters, maximumFractionDigits: 2, locale: locale)
    }

    /// Whole-display-unit elevation axis label.
    func graphAxisElevationLabel(meters: Double, locale: Locale = .current) -> String {
        elevationText(meters: meters, locale: locale)
    }

    /// Whole-display-unit elevation cursor label.
    func graphCursorElevationLabel(meters: Double?, locale: Locale = .current) -> String {
        optionalElevationText(meters: meters, locale: locale)
    }

    /// Scale labels use adaptive compact precision while preserving the
    /// independent mi/km preference (they do not switch miles to feet).
    func scaleDistanceLabel(meters: Double, locale: Locale = .current) -> String {
        guard meters.isFinite else { return Self.missingValuePlaceholder }
        let value = abs(distanceValue(meters: meters))
        let digits = value < 10 ? 2 : value < 100 ? 1 : 0
        return distanceText(meters: meters, maximumFractionDigits: digits, locale: locale)
    }

    /// Numeric value used in a distance filter boundary. Two decimals avoids
    /// materially misleading imperial equivalents such as labeling 5 km as 3 mi.
    func distanceFilterValueLabel(meters: Double, locale: Locale = .current) -> String {
        distanceText(meters: meters, maximumFractionDigits: 2, locale: locale)
    }

    /// Numeric value used in an elevation-gain filter boundary.
    func gainFilterValueLabel(meters: Double, locale: Locale = .current) -> String {
        elevationText(meters: meters, locale: locale)
    }

    func distanceFilterUnderLabel(meters: Double, locale: Locale = .current) -> String {
        "Under \(distanceFilterValueLabel(meters: meters, locale: locale))"
    }

    func distanceFilterOverLabel(meters: Double, locale: Locale = .current) -> String {
        "Over \(distanceFilterValueLabel(meters: meters, locale: locale))"
    }

    func distanceFilterRangeLabel(lowerMeters: Double, upperMeters: Double, locale: Locale = .current) -> String {
        let lower = Self.decimalString(distanceValue(meters: lowerMeters), maximumFractionDigits: 2, locale: locale)
        let upper = Self.decimalString(distanceValue(meters: upperMeters), maximumFractionDigits: 2, locale: locale)
        return "\(lower)–\(upper) \(distance.symbol)"
    }

    func gainFilterUnderLabel(meters: Double, locale: Locale = .current) -> String {
        "Under \(gainFilterValueLabel(meters: meters, locale: locale))"
    }

    func gainFilterOverLabel(meters: Double, locale: Locale = .current) -> String {
        "Over \(gainFilterValueLabel(meters: meters, locale: locale))"
    }

    func gainFilterRangeLabel(lowerMeters: Double, upperMeters: Double, locale: Locale = .current) -> String {
        let lower = Self.decimalString(elevationValue(meters: lowerMeters).rounded(), maximumFractionDigits: 0, locale: locale)
        let upper = Self.decimalString(elevationValue(meters: upperMeters).rounded(), maximumFractionDigits: 0, locale: locale)
        return "\(lower)–\(upper) \(elevation.symbol)"
    }

    /// Spell-out helper for VoiceOver or export contexts where abbreviations
    /// are not appropriate.
    func distanceAccessibilityLabel(meters: Double?, locale: Locale = .current) -> String {
        guard let meters, meters.isFinite else { return Self.missingValuePlaceholder }
        let value = Self.decimalString(distanceValue(meters: meters), maximumFractionDigits: 2, locale: locale)
        return "\(value) \(distance.accessibilityName)"
    }

    /// Spell-out helper for VoiceOver or export contexts where abbreviations
    /// are not appropriate.
    func elevationAccessibilityLabel(meters: Double?, locale: Locale = .current) -> String {
        guard let meters, meters.isFinite else { return Self.missingValuePlaceholder }
        let rounded = elevationValue(meters: meters).rounded()
        let value = Self.decimalString(abs(rounded), maximumFractionDigits: 0, locale: locale)
        let sign = rounded < 0 ? "minus " : ""
        return "\(sign)\(value) \(elevation.accessibilityName)"
    }
}
