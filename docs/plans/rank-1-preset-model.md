# Implementation Plan: RANK-1 Preset Model & Effective Weights

## 1. Executive Summary & Acceptance Scenario

This plan details the implementation of **RANK-1: Preset Model**, a core Skeletal feature of the A2B routing and ranking system.

### Acceptance Criteria (Exhibit E-J: Scenario RANK-1)
```gherkin
Scenario: RANK-1 (S) Every preset and modifier maps to defined weights
  Given any preset with any combination of modifiers
  When the effective weights are computed
  Then they follow the published table and modifier rules
  And Avoid Bus is never applied unless bus trips (SG1) are enabled
  And Fastest with no modifiers yields the baseline as the only option, even when the weather would trigger alternatives (MVP).
```

---

## 2. Proposal Alignment & Subtask Verification

We have audited the 4 user-specified subtasks against [A2B_Technical_Implementation_Proposal.md](file:///Users/jasonlei/a2b/A2B_Technical_Implementation_Proposal.md) (§4.1.2, §4.3.1, §4.4.4, §4.5.2, §4.8.11):

| User Subtask | Proposal Mapping | Alignment Status & Clarifications |
| :--- | :--- | :--- |
| **1. Define presets & base weights** (`fastest`, `balanced`, `stay_indoors`, `avoid_bus`) | §4.4.4 `Preference.preset`, §4.8.11 Table | **Fully Aligned.** Base weights: `fastest` (0, 0, 0), `balanced` (1.0, 20s, 5s), `stay_indoors` (4.0, 20s, 5s), `avoid_bus` (1.0, 20s, 5s + 300s bus penalty). |
| **2. Define modifiers** (`outdoor_tolerance`, `fewer_floor_changes`, `max_extra_minutes`) | §4.4.4 `Preference`, §4.8.11 Modifiers | **Clarification Required.** Modifiers split into two functional roles: (1) **Weight adjustments** (`low` doubles outdoor weight; `fewer_floor_changes` triples floor weight), and (2) **Candidate filters** (`none` strips alternative routes with outdoor time; `max_extra_minutes` strips alternatives slower than fastest $+ N$ min). Modifiers never replace presets; baseline routes are exempt from modifier filters. |
| **3. Store each preference with lifetime** (`scope`, `expires_at`) | §4.4.4 `Preference`, §4.5.2 `temp_preferences`, §4.3.2 (M6 / `NLP-1–4`) | **Scope Pull-Forward.** In the 9-week roadmap, pure preset scoring is scheduled for Skeletal Step S11 (Week 1, "Depends on Nothing"), while preference persistence and lifetime pruning (`temp_preferences` in SwiftData) are formally scheduled under MVP Step M6 (`NLP-1–4`) and Step M10 (`NAV-2`). Incorporating the lifetime schema into the RANK-1 sprint now is recommended to prevent breaking API changes later, provided the storage interface is isolated from pure weight calculation. |
| **4. Unit-test all preset & modifier combinations** | §4.8.11, §4.9.4 | **Fully Aligned.** Exhaustive unit tests asserting the exact published weight matrix and boundary edge cases in XCTest. |

---

## 3. Technology Stack & Environment

Per [AGENTS.md](file:///Users/jasonlei/a2b/AGENTS.md) and [A2B_Technical_Implementation_Proposal.md §4.1.3](file:///Users/jasonlei/a2b/A2B_Technical_Implementation_Proposal.md#L283-L298):
* **Language & Runtime:** Swift 6.2+ targeting iOS 17+ (minimum deployment target for native SwiftData).
* **Storage:** Apple `SwiftData` backed by SQLite for `temp_preferences` and `settings`.
* **Testing:** Native `XCTest` test suite.
* **Architecture:** Flat, functional, immutable Swift types (`struct`, `enum`). Direct assignment and expressions over multi-line statements. No enterprise wrapper abstractions, DTOs, or third-party reactive frameworks.

---

## 4. Architectural Role & Integration Points

The preset model is the foundation for context-aware route selection:

```
[UI / User Input]
  │  (Preset buttons: Fastest, Balanced, Stay Indoors)
  │  (MVP: Typed NL -> NLP-1-4 preference interpreter)
  ▼
[PreferenceStore (SwiftData)] ──── Expiry Check (this_trip, today, until_changed)
  │
  ▼
[Preference] ─── (preset, modifiers, scope, expires_at)
  │
  ├───────────────────────────────────────────────────────┐
  ▼                                                       ▼
[WeightCalculator.compute(...)]                   [Trigger Evaluator]
  │ (applies modifier multipliers & transit gate)        │
  ▼                                                       ├─ If `fastest` + no modifiers:
[EffectiveWeights]                                        │    -> Suppress weather trigger
  │  ├── outdoorWeight                                    │    -> Return baseline_only
  │  ├── floorWeightSeconds                               │
  │  ├── stairWeightSeconds                               └─ If weather discomfort >= 0.5:
  │  ├── busPenaltySeconds                                     -> Auto-trigger Balanced
  │  └── filters: (outdoorFilter, maxExtraSeconds)
  ▼
[RANK-2 Alternative Generator & RANK-3 Scoring Engine]
  │ Score = walking_time
  │       + (outdoor_time * outdoorWeight * (1 + 2 * discomfort))
  │       + (floor_changes * floorWeight)
  │       + (stair_floors * stairWeight)
```

### What Counts as Successful Integration
1. **Mathematical Invariant:** For any given `Preference`, `EffectiveWeights` computes identical values to §4.8.11 under all execution paths.
2. **Transit Isolation:** If `settings.transit_enabled == false`, selecting `avoid_bus` degrades cleanly to `balanced` without bus penalties, ensuring Stretch Goal 1 features never pollute core execution.
3. **Trigger Invariant:** `preset == .fastest` with no modifiers sets `suppressesWeatherTrigger = true` and `baselineOnly = true`. Weather conditions $\ge 0.5$ discomfort will *not* trigger alternatives when this flag is active.
4. **Lifecycle Hygiene:** Expired preferences (`expires_at < Date()`) are automatically purged before trip planning and at app launch.

---

## 5. Data Structures & API Specification

### 5.1 Models (`Preference.swift`)

```swift
import Foundation
import SwiftData

public enum Preset: String, Codable, CaseIterable, Sendable {
    case fastest
    case balanced
    case stayIndoors = "stay_indoors"
    case avoidBus = "avoid_bus"
}

public enum OutdoorTolerance: String, Codable, CaseIterable, Sendable {
    case none
    case low
    case normal
}

public enum PreferenceScope: String, Codable, CaseIterable, Sendable {
    case thisTrip = "this_trip"
    case today
    case untilChanged = "until_changed"
}

public enum PreferenceSource: String, Codable, CaseIterable, Sendable {
    case presetButton = "preset_button"
    case typed
}

@Model
public final class PersistentPreference {
    @Attribute(.unique) public var prefId: String
    public var presetRaw: String
    public var maxExtraMinutes: Int?
    public var outdoorToleranceRaw: String?
    public var fewerFloorChanges: Bool
    public var scopeRaw: String
    public var expiresAt: Date?
    public var sourceRaw: String
    public var rawText: String?
    public var createdAt: Date

    public init(
        prefId: String = UUID().uuidString,
        preset: Preset,
        maxExtraMinutes: Int? = nil,
        outdoorTolerance: OutdoorTolerance? = nil,
        fewerFloorChanges: Bool = false,
        scope: PreferenceScope,
        expiresAt: Date? = nil,
        source: PreferenceSource,
        rawText: String? = nil,
        createdAt: Date = .now
    ) {
        self.prefId = prefId
        self.presetRaw = preset.rawValue
        self.maxExtraMinutes = maxExtraMinutes
        self.outdoorToleranceRaw = outdoorTolerance?.rawValue
        self.fewerFloorChanges = fewerFloorChanges
        self.scopeRaw = scope.rawValue
        self.expiresAt = expiresAt
        self.sourceRaw = source.rawValue
        self.rawText = rawText
        self.createdAt = createdAt
    }
}

public struct Preference: Equatable, Sendable {
    public let preset: Preset
    public let maxExtraMinutes: Int?
    public let outdoorTolerance: OutdoorTolerance?
    public let fewerFloorChanges: Bool
    public let scope: PreferenceScope
    public let expiresAt: Date?
    public let source: PreferenceSource
    public let rawText: String?

    public init(
        preset: Preset,
        maxExtraMinutes: Int? = nil,
        outdoorTolerance: OutdoorTolerance? = nil,
        fewerFloorChanges: Bool = false,
        scope: PreferenceScope = .thisTrip,
        expiresAt: Date? = nil,
        source: PreferenceSource = .presetButton,
        rawText: String? = nil
    ) {
        self.preset = preset
        self.maxExtraMinutes = maxExtraMinutes.map { max(0, min(15, $0)) }
        self.outdoorTolerance = outdoorTolerance
        self.fewerFloorChanges = fewerFloorChanges
        self.scope = scope
        self.expiresAt = expiresAt
        self.source = source
        self.rawText = rawText
    }

    public var hasModifiers: Bool {
        maxExtraMinutes != nil || outdoorTolerance != nil || fewerFloorChanges
    }
}
```

### 5.2 Effective Weights & Calculator (`WeightCalculator.swift`)

```swift
import Foundation

public struct EffectiveWeights: Equatable, Sendable {
    public let outdoorWeight: Double
    public let floorWeightSeconds: Double
    public let stairWeightSeconds: Double
    public let busPenaltySeconds: Double
    public let outdoorFilter: OutdoorTolerance?
    public let maxExtraSeconds: Double?
    public let baselineOnly: Bool
    public let suppressesWeatherTrigger: Bool
}

public enum WeightCalculator {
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

        // 4. Stay indoors implies outdoorTolerance = .none if not explicitly specified
        let effectiveTolerance: OutdoorTolerance? = preference.outdoorTolerance ?? (resolvedPreset == .stayIndoors ? .none : nil)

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
```

### 5.3 Lifetime Management (`PreferenceLifetime.swift`)

```swift
import Foundation

public enum PreferenceLifetime {
    public static func computeExpiration(scope: PreferenceScope, referenceDate: Date = .now, calendar: Calendar = .current) -> Date? {
        switch scope {
        case .thisTrip:
            return nil // Managed dynamically at navigation session end (NAV-1 / NAV-6)
        case .today:
            // End of local day: 23:59:59.999
            return calendar.date(bySettingHour: 23, minute: 59, second: 59, of: referenceDate)
        case .untilChanged:
            return nil // Never expires
        }
    }

    public static func isExpired(preference: Preference, currentDate: Date = .now) -> Bool {
        guard let expiresAt = preference.expiresAt else { return false }
        return currentDate > expiresAt
    }
}
```

---

## 6. Comprehensive Testing Plan (`XCTest`)

Unit tests must reside in `tests/test_rank1_preset.py` (for current Python toy/conversion fixtures) and `app/Tests/A2BTests/Ranking/Rank1PresetTests.swift` (when the Xcode app target is initialized).

### 6.1 Test Matrix: Base Presets Alone

| Test ID | Preset | Modifiers | Transit Enabled | Expected Outdoor | Expected Floor | Expected Stair | Expected Bus | Baseline Only | Suppress WX |
| :--- | :--- | :--- | :--- | :--- | :--- | :--- | :--- | :--- | :--- |
| `TEST-BP-01` | `fastest` | None | False | 0.0 | 0.0 s | 0.0 s | 0.0 s | **True** | **True** |
| `TEST-BP-02` | `balanced` | None | False | 1.0 | 20.0 s | 5.0 s | 0.0 s | False | False |
| `TEST-BP-03` | `stay_indoors` | None | False | 4.0 | 20.0 s | 5.0 s | 0.0 s | False (filter: none) | False |
| `TEST-BP-04` | `avoid_bus` | None | **True** | 1.0 | 20.0 s | 5.0 s | 300.0 s | False | False |
| `TEST-BP-05` | `avoid_bus` | None | **False** | 1.0 | 20.0 s | 5.0 s | **0.0 s** (degrades) | False | False |

### 6.2 Test Matrix: Presets with Modifiers

| Test ID | Preset | Modifiers | Expected Outdoor | Expected Floor | Expected Stair | Max Extra Sec |
| :--- | :--- | :--- | :--- | :--- | :--- | :--- |
| `TEST-MOD-01` | `balanced` | `outdoor_tolerance = low` | **2.0** ($1.0 \times 2$) | 20.0 s | 5.0 s | nil |
| `TEST-MOD-02` | `balanced` | `fewer_floor_changes = true` | 1.0 | **60.0 s** ($20.0 \times 3$) | 5.0 s | nil |
| `TEST-MOD-03` | `stay_indoors` | `outdoor_tolerance = low` | **8.0** ($4.0 \times 2$) | 20.0 s | 5.0 s | nil |
| `TEST-MOD-04` | `stay_indoors` | `fewer_floor_changes = true` | 4.0 | **60.0 s** ($20.0 \times 3$) | 5.0 s | nil |
| `TEST-MOD-05` | `stay_indoors` | `outdoor_tolerance = low`, `fewer_floor_changes = true`, `max_extra = 5` | **8.0** | **60.0 s** | 5.0 s | **300.0 s** |
| `TEST-MOD-06` | `fastest` | `outdoor_tolerance = low` | **0.0** ($0.0 \times 2$) | 0.0 s | 0.0 s | nil (BaselineOnly: False) |
| `TEST-MOD-07` | `fastest` | `fewer_floor_changes = true` | 0.0 | **0.0 s** ($0.0 \times 3$) | 0.0 s | nil (BaselineOnly: False) |
| `TEST-MOD-08` | `fastest` | `max_extra_minutes = 3` | 0.0 | 0.0 s | 0.0 s | **180.0 s** (BaselineOnly: False) |

### 6.3 Test Matrix: Scope & Lifetime

| Test ID | Scope | Initial Expiration Calculation | Check Time | Expected IsExpired |
| :--- | :--- | :--- | :--- | :--- |
| `TEST-LIFE-01` | `today` | 2026-10-29 23:59:59 local | 2026-10-29 20:00:00 local | **False** |
| `TEST-LIFE-02` | `today` | 2026-10-29 23:59:59 local | 2026-10-30 00:00:01 local | **True** |
| `TEST-LIFE-03` | `until_changed` | nil | 2026-12-31 23:59:59 local | **False** |
| `TEST-LIFE-04` | `this_trip` | nil | Active session | **False** (session ends -> invalidated) |

---

## 7. Sprint Execution Steps

1. **Step 1 (Branching & Environment):** Checked out `feature/rank-1-preset-model`.
2. **Step 2 (Implementation):**
   - Create core models `Preference`, `Preset`, `OutdoorTolerance`, `EffectiveWeights`.
   - Implement functional `WeightCalculator`.
   - Implement `PreferenceLifetime` helper.
3. **Step 3 (Unit Tests):**
   - Write comprehensive test suite asserting all cases in §6.
4. **Step 4 (Verification & Review):**
   - Verify that all calculations match Exhibit E-J scenario RANK-1.
   - Commit code and documentation with clear message formatting.
