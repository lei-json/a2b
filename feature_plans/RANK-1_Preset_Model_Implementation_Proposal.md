# Feature Guide: RANK-1 Preset Model & Effective Weights

## 1. What Part of the App Is This?

This feature is part of **Context-Aware Route Ranking** (Module `RANK-1`), which belongs to Stage 2 (Planning a Trip) and Stage 3 (Reviewing the Route).

In A2B, routing has two distinct halves:
1. **The Route Finder (`IOPE`):** Finds physical walking paths through hallways, doorways, and outdoor sidewalks.
2. **The Ranking Engine (`RANK`):** Decides which routes to show the user and in what order.

`RANK-1` is the foundation of the Ranking Engine. It takes what the user selected (such as tapping "Stay Indoors" or typing "I'm carrying heavy bags") and translates it into clear mathematical weights and filtering rules. Later stages use these weights to score candidate routes and explain trade-offs (like `"+1 min, all indoors"`).

---

## 2. Why Does This Feature Exist?

Finding a classroom on North Campus isn't just about finding the single shortest line. During Michigan winters or heavy rain:
- A student might prefer walking through connected indoor corridors (Dow, GGBL, EECS, BBB) even if it takes 1 or 2 minutes longer.
- Another student running late to an exam might want the absolute fastest route across the sidewalk, ignoring the cold.
- A student with an injury might want to avoid extra stairs and elevators.

`RANK-1` defines:
- The base presets users can choose.
- The fine-tuning adjustments (modifiers) that can be added on top.
- How long those choices stay active before resetting.

---

## 3. How It Works (Architecture & Implementation)

All code for this feature lives in [`app/Sources/A2B/Ranking/`](file:///Users/jasonlei/a2b/app/Sources/A2B/Ranking/):

```
app/Sources/A2B/Ranking/
├── Preference.swift          # Data structures for user preferences & local storage
├── EffectiveWeights.swift    # The resulting numbers and filters passed to the router
├── WeightCalculator.swift    # The calculator that converts preferences into weights
└── PreferenceLifetime.swift  # Rules for when preferences expire (midnight, trip end)
```

### 3.1 The 4 Base Presets

A user always starts with one base preset:

| Preset | Outdoor Penalty | Floor Change Penalty | Stair Penalty | Behavior |
| :--- | :--- | :--- | :--- | :--- |
| **`Fastest`** | 0 | 0 seconds | 0 seconds | Pure walking time. If tapped with no extra adjustments, it shows only the baseline route and blocks bad weather from popping up alternative suggestions. |
| **`Balanced`** | 1.0 | 20 seconds | 5 seconds | Everyday balance. A reasonable compromise between staying warm and saving time. This is also the preset used when bad weather triggers automatic indoor suggestions. |
| **`Stay Indoors`** | 4.0 | 20 seconds | 5 seconds | Heavily discourages outdoor walking. Automatically filters out alternative routes that make you step outside. |
| **`Avoid Bus`** | 1.0 | 20 seconds | 5 seconds | Used only when bus trips are turned on (Stretch Goal 1). Adds a 5-minute (300-second) penalty to bus options so the app only suggests the bus when it saves significant walking. If bus trips are turned off in settings, this safely behaves like Balanced. |

### 3.2 Modifiers (Adjustments on Top)

Modifiers let users fine-tune a preset. Modifiers **never replace** the preset; they apply on top of it:

1. **Low Outdoor Tolerance (`outdoor_tolerance = low`):**
   - Doubles the preset's outdoor penalty ($2 \times$). For example, Balanced becomes 2.0, and Stay Indoors becomes 8.0.
2. **Fewer Floor Changes (`fewer_floor_changes = true`):**
   - Triples the penalty for stairs and elevators ($3 \times 20 = 60$ seconds).
3. **Max Extra Minutes (`max_extra_minutes = N`):**
   - Sets a hard limit: drops any alternative route that takes more than $N$ minutes longer than the fastest route (clamped between 0 and 15 minutes).

### 3.3 Weights vs. Filters

The calculator outputs two kinds of controls in [`EffectiveWeights`](file:///Users/jasonlei/a2b/app/Sources/A2B/Ranking/EffectiveWeights.swift):
- **Scoring Weights:** Numbers like `outdoorWeight` and `floorWeightSeconds` that feed into the route scoring formula:
  $$\text{Score} = \text{walking time} + (\text{outdoor time} \times \text{outdoor weight} \times (1 + 2 \times \text{discomfort})) + (\text{floor changes} \times \text{floor weight}) + (\text{stairs} \times \text{stair weight})$$
- **Candidate Filters:** Rules like `outdoorFilter = none` and `maxExtraSeconds = 180`. These discard alternative routes that violate the user's constraints.
- **Fail-Soft Rule:** The baseline route is **never** filtered out. Even if the baseline has outdoor steps or is slightly slow, the app always guarantees the user has at least one valid route to their classroom.

### 3.4 How Long Preferences Last (Lifetime)

To avoid confusing users when weather or seasons change, preferences have an explicit lifetime:
- **`This Trip`:** Cleared as soon as the user arrives at their destination or ends the trip.
- **`Today`:** Automatically expires at 23:59:59 (local Ann Arbor midnight) on the day it was set.
- **`Until Changed`:** Stays active until the user manually picks a different option.

Expired preferences are automatically pruned before planning a new trip and when opening the app.

---

## 4. How We Test This

All tests live in [`app/Tests/A2BTests/Rank1PresetTests.swift`](file:///Users/jasonlei/a2b/app/Tests/A2BTests/Rank1PresetTests.swift) and run with `swift test`.

Tests check:
1. **Published Weight Invariants:** Every preset alone matches the numbers published in the project proposal (§4.8.11).
2. **Bus Gating Invariant:** `Avoid Bus` only applies its 300-second penalty when the transit setting is enabled. When disabled, it degrades cleanly to `Balanced` with 0 bus penalty.
3. **Fastest Invariant:** `Fastest` without modifiers sets `baselineOnly = true` and `suppressesWeatherTrigger = true`. If modifiers are added (such as `max_extra_minutes = 2`), it allows alternative route searching while keeping base weights at 0.
4. **Modifier Multipliers:** Checks that `low` outdoor tolerance doubles outdoor penalty, `fewer_floor_changes` triples floor penalty, and `max_extra_minutes` converts to seconds and clamps between 0 and 15.
5. **Midnight Expiry:** Checks that a preference scoped to `today` is valid before midnight and marked expired at 12:00:01 AM the next day.
6. **Data Storage & JSON Encoding:** Confirms that preferences can be serialized to JSON and converted to/from database records without losing information.
