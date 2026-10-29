import Foundation

/// Pure functional calculator mapping preferences to effective weights and filter constraints (§4.8.11).
public enum WeightCalculator {
    /// Computes effective weights from a preference record.
    /// - Parameters:
    ///   - preference: The active user preference.
    ///   - transitEnabled: Whether Stretch Goal 1 transit options are enabled in app settings.
    /// - Returns: Fully resolved effective weights and filter flags.
    public static func compute(
        preference: Preference,
        transitEnabled: Bool = false
    ) -> EffectiveWeights {
        // Avoid Bus degrades to Balanced if Stretch Goal 1 transit is disabled
        let resolvedPreset: Preset = switch preference.preset {
        case .avoidBus: transitEnabled ? .avoidBus : .balanced
        case let other: other
        }

        // 1. Base weights from Table §4.8.11
        let (baseOutdoor, baseFloor, baseStair, baseBus): (Double, Double, Double, Double) = switch resolvedPreset {
        case .fastest:
            (0.0, 0.0, 0.0, 0.0)
        case .balanced:
            (1.0, 20.0, 5.0, 0.0)
        case .stayIndoors:
            (4.0, 20.0, 5.0, 0.0)
        case .avoidBus:
            (1.0, 20.0, 5.0, 300.0)
        }

        // 2. Modifiers: outdoor tolerance low doubles outdoor weight
        let outdoorMultiplier: Double = preference.outdoorTolerance == .low ? 2.0 : 1.0
        let effectiveOutdoor = baseOutdoor * outdoorMultiplier

        // 3. Modifiers: fewer floor changes triples floor weight
        let floorMultiplier: Double = preference.fewerFloorChanges ? 3.0 : 1.0
        let effectiveFloor = baseFloor * floorMultiplier

        // 4. Stay indoors implies outdoorFilter = .none unless the user set one explicitly
        let effectiveTolerance: OutdoorTolerance? = preference.outdoorTolerance ?? (resolvedPreset == .stayIndoors ? OutdoorTolerance.none : nil)

        // 5. Fastest with no modifiers yields baseline only and suppresses weather alternatives
        let isFastestPure = (preference.preset == .fastest && !preference.hasModifiers)

        return EffectiveWeights(
            outdoorWeight: effectiveOutdoor,
            floorWeightSeconds: effectiveFloor,
            stairWeightSeconds: baseStair,
            busPenaltySeconds: baseBus,
            outdoorFilter: effectiveTolerance,
            maxExtraSeconds: preference.maxExtraMinutes.map { Double($0 * 60) },
            baselineOnly: isFastestPure,
            suppressesWeatherTrigger: isFastestPure
        )
    }
}
