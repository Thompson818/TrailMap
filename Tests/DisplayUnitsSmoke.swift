import Foundation

@main struct DisplayUnitsSmoke {
    private static func makeSuite(_ name: String) -> UserDefaults {
        let suite = "TrailMap.DisplayUnitsSmoke.\(name).\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else { fatalError("suite unavailable") }
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }

    static func main() {
        let locale = Locale(identifier: "en_US_POSIX")

        do {
            let defaults = makeSuite("fresh")
            let units = DisplayUnits.load(from: defaults)
            precondition(units == DisplayUnits(distance: .miles, elevation: .feet))
            precondition(defaults.string(forKey: DisplayUnits.distancePreferenceKey) == "miles")
            precondition(defaults.string(forKey: DisplayUnits.elevationPreferenceKey) == "feet")
        }

        do {
            let defaults = makeSuite("legacy-metric")
            defaults.set(true, forKey: DisplayUnits.legacyMetricScaleKey)
            let units = DisplayUnits.load(from: defaults)
            precondition(units == DisplayUnits(distance: .kilometers, elevation: .meters))
        }

        do {
            let defaults = makeSuite("independent")
            defaults.set(true, forKey: DisplayUnits.legacyMetricScaleKey)
            defaults.set(DisplayDistanceUnit.miles.rawValue, forKey: DisplayUnits.distancePreferenceKey)
            let units = DisplayUnits.load(from: defaults)
            precondition(units.distance == .miles, "an explicit distance choice must not be overwritten")
            precondition(units.elevation == .meters, "the absent elevation preference should migrate independently")

            defaults.set(DisplayElevationUnit.feet.rawValue, forKey: DisplayUnits.elevationPreferenceKey)
            DisplayUnits.migrateLegacyMetricScaleIfNeeded(in: defaults)
            precondition(defaults.string(forKey: DisplayUnits.elevationPreferenceKey) == "feet")
            precondition(defaults.string(forKey: DisplayUnits.distancePreferenceKey) == "miles")
        }

        do {
            let defaults = makeSuite("one-shot")
            defaults.set(true, forKey: DisplayUnits.legacyMetricScaleKey)
            precondition(DisplayUnits.load(from: defaults).distance == .kilometers)
            defaults.removeObject(forKey: DisplayUnits.distancePreferenceKey)
            precondition(DisplayUnits.load(from: defaults).distance == .miles,
                         "post-migration absence falls back without reseeding or rewriting")
            precondition(defaults.object(forKey: DisplayUnits.distancePreferenceKey) == nil)
        }

        let imperial = DisplayUnits(distance: .miles, elevation: .feet)
        let metric = DisplayUnits(distance: .kilometers, elevation: .meters)
        let mixed = DisplayUnits(distance: .miles, elevation: .meters)

        precondition(imperial.routeDistanceSummary(meters: 5_000, locale: locale) == "3.1 mi")
        precondition(metric.routeDistanceSummary(meters: 5_000, locale: locale) == "5 km")
        precondition(mixed.routeDistanceSummary(meters: 5_000, locale: locale) == "3.1 mi")
        precondition(imperial.distanceFilterValueLabel(meters: 5_000, locale: locale) == "3.11 mi")
        precondition(imperial.distanceFilterRangeLabel(lowerMeters: 5_000, upperMeters: 15_000, locale: locale) == "3.11–9.32 mi")
        precondition(metric.distanceFilterRangeLabel(lowerMeters: 5_000, upperMeters: 15_000, locale: locale) == "5–15 km")
        precondition(imperial.gainLossSummary(gainMeters: 300, lossMeters: 250, locale: locale) == "+984 ft / −820 ft")
        precondition(metric.gainLossSummary(gainMeters: 300, lossMeters: 250, locale: locale) == "+300 m / −250 m")
        precondition(mixed.gainLossSummary(gainMeters: 300, lossMeters: 250, locale: locale) == "+300 m / −250 m")
        precondition(imperial.graphCursorDistanceLabel(meters: 1_234, locale: locale) == "0.77 mi")
        precondition(imperial.graphAxisElevationLabel(meters: 1_234, locale: locale) == "4,049 ft")
        precondition(metric.graphAxisElevationLabel(meters: 1_234, locale: locale) == "1,234 m")
        precondition(imperial.graphCursorElevationLabel(meters: nil, locale: locale) == DisplayUnits.missingValuePlaceholder)
        precondition(imperial.scaleDistanceLabel(meters: 100, locale: locale) == "0.06 mi")
        precondition(metric.scaleDistanceLabel(meters: 100, locale: locale) == "0.1 km")
        precondition(imperial.distanceValue(meters: 1_609.344) == 1)
        precondition(imperial.elevationValue(meters: 1) > 3.28)

        print("display-units smoke OK")
    }
}
