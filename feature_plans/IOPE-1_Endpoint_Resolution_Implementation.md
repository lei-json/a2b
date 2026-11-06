# IOPE-1: Endpoint resolution and typing

Implemented in the existing Swift package. `loadPackage` loads VCN-4's room directory, aliases, building names and outlines beside the routing graph. `EndpointResolver` consumes that graph and its `RouteSearch`; both must come from the same map package. No second directory generator, database schema, or route search is introduced.

## Text and room selection

`resolve(text:other:)` applies VCN-4's NFKC normalization, lowercasing, whole-word `room`/`rm` removal and space/dot/hyphen removal. It checks stored aliases and unchanged canonical IDs, then matches building/room parts in either order or a bare room number. The fallback compares existing building-name keys and room numbers; it does not create new aliases.

An input matching both a room and a building name returns `.ambiguous(rooms:buildingIDs:)`, preserving both meanings without choosing either. Room matches remain capped at eight, while building IDs identify the conflicting meanings. Different room IDs always remain separate candidates, including normalized-key collisions. More than one match returns at most eight rooms and never selects one automatically. Ordering is exact canonical identity first, then straight-line distance from the other endpoint when supplied, then room ID. `resolve(roomID:)` accepts an explicit user choice. No match returns `.notFound` (`not_found`).

Exactly two endpoint types remain: `indoor_room` and `outdoor_point`. Rooms in buildings with indoor maps resolve as `indoor_room`. Suite members retain their own room ID and `suiteParent`; routing uses the parent's node and private-access flag. The UI can use the parent ID to explain that the member is inside its parent. Floor labels and levels remain those in the existing directory/graph, never inferred from room numbers.

Building destinations use `resolve(text:other:from:constraints:)` or an explicit `resolve(buildingID:from:constraints:)` choice. `from` is the resolved starting `Endpoint`; the optional `other` coordinate continues to order ambiguous room choices only. A missing origin returns `starting_point_required`. Room/building conflicts and multiple building matches remain explicit choices rather than automatic selections.

All marked entrances are assumed publicly usable. Selection considers entrance nodes belonging to the building, never general connectors or `destination_node_id`. The placeholder `entrance_class = main` has no role. One search minimizes walked millimetres to any eligible entrance using the existing graph, origin snapping, temporary edges and route filters. It uses neither straight-line distance nor travel-time costs. Equal-distance choices are deterministic through node-ID and sorted edge ordering. Distance selection uses a zero heuristic, so time penalties and zero-length doorway crossings cannot bias the choice.

Eligibility checks the doorway transition even though reaching its outside node counts as arrival: exit-only, non-public, blocked, non-step-free and too-narrow doors are excluded under the applicable restrictions. Every route edge must also pass the normal restrictions. No eligible or reachable entrance returns `no_reachable_marked_entrance`; relaxed diagnostic routes are never used for selection. Unknown widths retain the existing routing policy of passing the width filter; this is not verified wheelchair accessibility. Snapped outdoor edges preserve their one-way direction.

A selected destination has type `outdoor_point`, a singleton entrance node and the doorway edge ID. Alternatives, ranking and rerouting receive that same endpoint; they cannot select another entrance. Later searches recheck doorway eligibility and fail explicitly if it becomes unusable. They may choose different paths to the fixed entrance using their usual travel-time costs. `buildingEndpoint()` remains a legacy routing API with connector-inclusive semantics; IOPE-1 does not use it for entrance selection.

An origin on an indoor graph node in the destination building returns `.alreadyThere(buildingID:)`, including buildings without entrances. An entrance node is outside even though it carries a building floor ID. Rerouting a selected destination from inside its building returns `destinationReached`; baseline routing returns `samePlace`. GPS proximity alone does not establish that someone is inside; existing coordinate protection still prompts room selection.

Stored rooms in buildings without indoor maps resolve to the building's selected entrance with type `outdoor_point` and `noIndoorDirections = true`, retaining the stored room identity. Building-qualified room numbers without stored room records use the same fallback, without inventing a room record. The complete number must match the converter's `ROOM_NUMBER` rule (`[A-Za-z0-9-]{1,10}`), in either order. Unknown numbers in mapped buildings still return not found. No entrance is invented for an unmapped building. A Swift/Python parity test preserves the room-number grammar.

## Coordinates

`resolve(latitude:longitude:constraints:)` accepts WGS84 coordinates and converts to the package's EPSG:32617 (WGS84 / UTM zone 17N). Other package coordinate systems are refused. A fixed-zone ellipsoidal UTM series uses doubles without a runtime dependency. Tests compare North Campus reference points against the converter's pyproj to within 1 cm. Conversion accuracy does not imply GPS accuracy. Inputs must be finite, in the northern UTM latitude range, and within zone 17's longitude range.

For a coordinate inside or at most 10 m from any known building outline, return `.selectRoom(buildingIDs:)`. The UI offers rooms from those buildings, without claiming they are classrooms. Nearby buildings with selectable rooms are preserved rather than guessed. Buildings without any resolvable room choices are excluded from the picker; if none remain, return `.unresolved(.noSelectableRooms)` with an explanation, never an empty picker or an outdoor snap. This rule applies to either endpoint, including dropped pins passed to `resolve(point:constraints:)` in map metres.

Otherwise all directory buildings must have valid closed, nonzero-area outlines. Missing or malformed outlines return an unresolved result rather than risking a sidewalk snap. Outlines are assumed to be the converter's validated simple outer rings. Known nearby buildings can still prompt room selection when another outline is missing.

Outdoor points use RouteFinder's existing snapping and constraint fallback, with a 20 m maximum applied before millimetre tie-breaking. The limit is retained on the routing endpoint, so later route requests cannot silently snap farther, even with different constraints. Constraint fallback may resolve a nearby point but subsequently return a route failure explaining the constraint; it does not promise a usable route. Existing callers that omit the limit retain their previous snapping behavior. `buildingEndpoint()` is unchanged.

## Coverage and incomplete acceptance criteria

Operational outdoor coverage means a mapped eligible outdoor path is within 20 m after the building checks. The 20 m limit is provisional and needs recorded GPS walks. It neither verifies the walk from the raw coordinate to the path nor establishes a North Campus boundary. Known outlines only protect known buildings.

Remaining map-dependent work:

- Additional marked entrances: the current source has four connected GGBL entrances and no DOW entrance. DOW building destinations remain unresolved from outside, despite its indoor connector.
- Expanded CX-A2 building directory, entrance and outline data. The converter currently emits directory buildings from traced indoor floor files; unmapped-building fallback is supported when such records and entrances are supplied, but the current real package has no unmapped-building acceptance example.
- An explicit supported campus boundary for distinguishing outside-campus locations from locations without a nearby mapped path.
- Complete building outlines for proximity protection beyond today's mapped directory.

There is no UI in this package. Results expose room choices, IDs, types and readable unresolved reasons for callers. The resolver reports already-inside destinations; live navigation arrival detection remains in RouteSearch. Instruction rendering is outside this package.

## As-you-type search

`suggestions(for:includingEntrances:limit:)` matches room numbers, aliases and building names by prefix, because `resolve(text:)` matches whole keys and returns `notFound` while someone is typing. Shorter keys rank first, so a complete room number beats the longer ones it prefixes. Entrances appear only when picking a start, named after the nearest public room, because the package has no entrance names. `resolve(fix:)` gives a start from a live fix and refuses one worse than 20 m. `UnresolvedReason.message` is written for students and mentions no map zones or coordinates.

## Verification

`EndpointResolverTests.swift` covers normalization, aliases, both orders, missing text, ambiguous numbers and alias collisions, ordering and the eight-room cap, suite identity and routing, private rooms, missing suite locations, missing/invalid outlines, shared building proximity, the 10 m and 20 m boundaries, projection reference values, GPS building checks, bounded constraint fallback and route integration. Review regression tests also cover room/building-name conflicts, the converter's room-number grammar, empty pickers, deep interiors, concave outlines, GPS-to-outdoor routing, and destination/reroute/exclusion snapping limits. Legacy unlimited snapping and building endpoint node sets are checked explicitly. `MapStoreTests.swift` checks the newly loaded tables and resolves every room and alias in the real package. The existing full routing/oracle suite checks that route behavior, including building endpoints, remains intact.

`BuildingResolutionTests.swift` checks shortest walked distance against geometric proximity and fastest travel time, doorway step-free/width/exclusion/exit-only restrictions, disconnected entrances, missing origins, DOW without entrances, unmapped-room fallback and flags, stable ties, outside versus inside arrival, fixed entrance alternatives/rerouting, and the exhaustive two-type endpoint contract. Ranking receives paths to the fixed endpoint without changes to its scoring policy.
