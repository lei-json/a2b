# IOPE-1: Endpoint resolution and typing

Implemented in the existing Swift package. `loadPackage` loads VCN-4's room directory, aliases, building names and outlines beside the routing graph. `EndpointResolver` consumes that graph and its `RouteSearch`; both must come from the same map package. No second directory generator, database schema, or route search is introduced.

## Text and room selection

`resolve(text:other:)` applies VCN-4's NFKC normalization, lowercasing, whole-word `room`/`rm` removal and space/dot/hyphen removal. It checks stored aliases and unchanged canonical IDs, then matches building/room parts in either order or a bare room number. The fallback compares existing building-name keys and room numbers; it does not create new aliases.

An input matching both a room and a building name returns `.ambiguous(rooms:buildingIDs:)`, preserving both meanings without choosing either. Room matches remain capped at eight, while building IDs identify the conflicting meanings. Different room IDs always remain separate candidates, including normalized-key collisions. More than one match returns at most eight rooms and never selects one automatically. Ordering is exact canonical identity first, then straight-line distance from the other endpoint when supplied, then room ID. `resolve(roomID:)` accepts an explicit user choice. No match returns `.notFound` (`not_found`).

Resolved rooms have exactly one type, `indoor_room`. Suite members retain their own room ID and `suiteParent`; routing uses the parent's node and private-access flag. The UI can use the parent ID to explain that the member is inside its parent. Floor labels and levels remain those in the existing directory/graph, never inferred from room numbers.

Building-only searches remain unresolved with a readable reason. The converter currently writes `entrance_class = main` as a placeholder, so that value does not establish verification. Unmapped buildings and room-number searches naming them also remain unresolved; verified destination selection is deferred. Unknown room numbers in mapped buildings return not found. For unmapped-building searches, the complete room-number part must match the converter's existing `ROOM_NUMBER` rule (`[A-Za-z0-9-]{1,10}`), including letter-prefixed numbers, in either order. A Swift/Python parity test checks that this rule stays identical; the raw number is checked before lookup punctuation removal can hide invalid length or characters. Explicit stored aliases still follow VCN-4 lookup normalization.

## Coordinates

`resolve(latitude:longitude:constraints:)` accepts WGS84 coordinates and converts to the package's EPSG:32617 (WGS84 / UTM zone 17N). Other package coordinate systems are refused. A fixed-zone ellipsoidal UTM series uses doubles without a runtime dependency. Tests compare North Campus reference points against the converter's pyproj to within 1 cm. Conversion accuracy does not imply GPS accuracy. Inputs must be finite, in the northern UTM latitude range, and within zone 17's longitude range.

For a coordinate inside or at most 10 m from any known building outline, return `.selectRoom(buildingIDs:)`. The UI offers rooms from those buildings, without claiming they are classrooms. Nearby buildings with selectable rooms are preserved rather than guessed. Buildings without any resolvable room choices are excluded from the picker; if none remain, return `.unresolved(.noSelectableRooms)` with an explanation, never an empty picker or an outdoor snap. This rule applies to either endpoint, including dropped pins passed to `resolve(point:constraints:)` in map metres.

Otherwise all directory buildings must have valid closed, nonzero-area outlines. Missing or malformed outlines return an unresolved result rather than risking a sidewalk snap. Outlines are assumed to be the converter's validated simple outer rings. Known nearby buildings can still prompt room selection when another outline is missing.

Outdoor points use RouteFinder's existing snapping and constraint fallback, with a 20 m maximum applied before millimetre tie-breaking. The limit is retained on the routing endpoint, so later route requests cannot silently snap farther, even with different constraints. Constraint fallback may resolve a nearby point but subsequently return a route failure explaining the constraint; it does not promise a usable route. Existing callers that omit the limit retain their previous snapping behavior. `buildingEndpoint()` is unchanged.

## Coverage and incomplete acceptance criteria

Operational outdoor coverage means a mapped eligible outdoor path is within 20 m after the building checks. The 20 m limit is provisional and needs recorded GPS walks. It neither verifies the walk from the raw coordinate to the path nor establishes a North Campus boundary. Known outlines only protect known buildings.

Remaining map-dependent work:

- Verified main public entrances and their connected routing nodes. Until then, never substitute another door or connector.
- Verified unmapped-building destinations and expanded CX-A2 building/outline data. Existing `destination_node_id` alone does not establish an entrance's verification policy.
- An explicit supported campus boundary for distinguishing outside-campus locations from locations without a nearby mapped path.
- Complete building outlines for proximity protection beyond today's mapped directory.

There is no UI in this package. Results expose room choices, IDs, types and readable unresolved reasons for callers. The resolver does not implement arrival detection or instruction rendering.

## Verification

`EndpointResolverTests.swift` covers normalization, aliases, both orders, missing text, ambiguous numbers and alias collisions, ordering and the eight-room cap, suite identity and routing, private rooms, missing suite locations, missing/invalid outlines, shared building proximity, the 10 m and 20 m boundaries, projection reference values, GPS building checks, bounded constraint fallback and route integration. Review regression tests also cover room/building-name conflicts, the converter's room-number grammar, empty pickers, deep interiors, concave outlines, GPS-to-outdoor routing, and destination/reroute/exclusion snapping limits. Legacy unlimited snapping and building endpoint node sets are checked explicitly. `MapStoreTests.swift` checks the newly loaded tables and resolves every room and alias in the real package. The existing full routing/oracle suite checks that route behavior, including building endpoints, remains intact.
