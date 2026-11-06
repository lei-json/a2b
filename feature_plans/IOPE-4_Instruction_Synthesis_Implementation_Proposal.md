# IOPE-4 Route Instruction Synthesis: Design and Implementation

Completed · Nov 5, 2026

## Summary

IOPE-4 is implemented as `InstructionSynthesizer.instructions(for:in:)` in the RouteFinder package. It consumes a generated `RoutePath` and its `MapGraph`, then emits an ordered list that begins with `.start` and ends with `.arrive`. Every route half-edge occurrence is assigned to exactly one instruction through its index in `RoutePath.halfEdges`; this remains unambiguous when an edge is repeated or split by endpoint snapping.

## Output model

`RouteInstruction` carries a semantic `InstructionKind`, display text, route-edge occurrence indexes, distance in metres rounded to 5 m, unrounded time, an optional floor label and floor ID, and a room-number landmark. The occurrence indexes reference the ordered route half-edges rather than edge IDs, since split segments and repeated traversals can share an edge ID.

`InstructionKind` includes start and arrival, merged progress, angle-classified turns, stairs and elevator, entrance, building entry and exit, and connector crossing. Building-change wording is attached to the step for the edge that crosses the building boundary. This avoids adding a second step that would claim the same route edge.

## Route coverage and merged runs

The synthesizer walks `RoutePath.halfEdges` once, in order. It assigns each occurrence to a special instruction when the edge represents a connector, entrance, stair, or elevator; to a building-change instruction when the traversed nodes cross between a building and outdoors or between buildings; to a turn instruction at a junction; or to a continuing hallway run otherwise. Adjacent continuing edges are accumulated and emitted as one `.proceed` step. The start and arrive steps do not claim edges, so the emitted occurrences cover precisely the path's ordered edge indexes once.

Distances use the route's stored segment lengths, not whole source-edge lengths. This preserves the right distance when endpoint snapping split a map edge.

## Merging, rounding and landmarks

A run after a turn belongs to that turn, because a step's distance is the walk until the next instruction. A proceed or turn step under 5 m then merges into the next step (4.8.4): a short walk reads “In a few steps, turn right”, and a short turn stays in the text as “Turn right, then turn left”, because dropping a turn would misdirect. Announcements (doors, connectors, stairs, elevators) never merge away. Distances round to 5 m after merging, from the unrounded lengths. `timeMS` stays unrounded and the steps sum to the route's `timeMS`.

The package has no room, hallway or entrance names, so each indoor step carries the nearest public, non-suite room on its floor to where the step ends as `landmark`. Walking steps name it in their text. The arrival step names the destination room, and a suite member's parent.

## Turn classification

The graph's edge bearings describe the first and last shape segments in stored edge direction. The synthesizer uses the incoming edge's final-segment bearing and outgoing edge's first-segment bearing, reversing each bearing by 180° when the route traverses that edge backward. It classifies the absolute signed change only when at least three public incident edges meet at the node after spur and transition edges are excluded:

| Absolute angle | Instruction |
| --- | --- |
| Under 25° | Continue; merge with the straight run |
| 25° through 60° | Bear slightly left or right |
| Over 60° through 150° | Turn left or right |
| Over 150° | Make a U-turn |

Positive bearing changes are right turns and negative changes are left turns. Nodes with fewer than three eligible edges remain hallway bends and do not receive turn wording.

## Building and feature announcements

For each traversed occurrence, the source and destination node floors determine whether the route enters or leaves a building. Leaving a building produces an exit announcement. Entering names the building and destination floor label. If the source building has a floor at the destination's same numeric level with a different label, the entry text adds “the same level as {building} floor {label}.” The human-readable building name comes from the map directory, with the ID used when no directory name exists.

Connector edges generate one “take the connector” step that names the building and floor on the far side in one sentence. Connector transition stubs are not separately announced, preventing a single crossing from generating repeated connector instructions. A door is one step: the entrance transition says “Enter” or “Leave”, and its entrance link is part of the outdoor walk. Stair and elevator edges generate direction and floor steps, and consecutive elevator edges are one ride; transition stubs into a vertical feature are not announced as additional stairs or elevators.

## Source layout

| File | Responsibility |
| --- | --- |
| `app/RouteFinder/Sources/RouteFinder/Instructions.swift` | Public instruction types and route-to-instruction synthesis, including coverage indexes, merged runs, turn angles, building changes, and feature wording. |
| `app/RouteFinder/Sources/MapStore/MapGraph.swift` | Existing source of edge bearings and geometry, node floors, floor labels/levels, and directory building names consumed by the synthesizer. |
| `app/RouteFinder/Sources/RouteFinder/RouteFinder.swift` | Existing source of ordered route half-edges and segment lengths consumed by the synthesizer. |

## Verification

`InstructionTests.swift` checks real output for the trips to DOW-2001, DOW-2114 and others: walking order, one-sentence crossings, merging, rounding, coverage of every edge once, times summing to the route's, and no internal IDs in text. The implementation maps the acceptance criteria directly to route-order traversal, explicit start/arrive kinds, profile-aware building announcements, and junction-only angle bands.
