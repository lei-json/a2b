import Foundation
import MapStore

public enum InstructionKind: Sendable, Hashable, Codable {
    case start, proceed, slightLeft, slightRight, turnLeft, turnRight, uTurn
    case stairsUp, stairsDown, elevator, exitBuilding, enterBuilding, takeConnector, arrive

    fileprivate var isTurn: Bool { [.slightLeft, .slightRight, .turnLeft, .turnRight, .uTurn].contains(self) }
}

/// A user-facing step. `edgeOccurrences` indexes the route's ordered half-edge list, so repeated edge IDs remain distinct.
public struct RouteInstruction: Sendable, Hashable, Codable {
    public let kind: InstructionKind
    public let text: String
    public let edgeOccurrences: [Int]
    /// Walked length until the next instruction, rounded to 5 m (4.8.4), so a screen and the text can't disagree.
    public let distanceM: Int
    /// Unrounded and summing to the route's `timeMS`, so "N min left" can't drift from the time on the summary.
    public let timeMS: Int
    public let floorLabel: String?
    /// The floor to draw; nil outdoors. Labels aren't unique across buildings.
    public let floorID: String?
    /// The nearest public room where this step ends. The package has no room or hallway names, so a number is what
    /// "I'm near 2010", "last confirmed" and "Fix my location" can say. Nil outdoors.
    public let landmark: Room?
}

extension RoutePath {
    /// `destination` names a suite member, which shares its parent's node; otherwise the room at the last node is named.
    public func instructions(in graph: MapGraph, destination: Room? = nil) -> [RouteInstruction] {
        let edges = Dictionary(uniqueKeysWithValues: graph.edges.map { ($0.edgeID, $0) })
        let nodes = Dictionary(uniqueKeysWithValues: graph.nodes.map { ($0.nodeID, $0) })
        let floors = Dictionary(uniqueKeysWithValues: graph.floors.map { ($0.floorID, $0) })
        let buildingNames = Dictionary(uniqueKeysWithValues: graph.directory.buildings.map { ($0.buildingID, $0.name) })
        func buildingName(_ id: String) -> String { buildingNames[id] ?? id }
        let publicDegree = Dictionary(grouping: graph.edges.filter {
            $0.access == .public && $0.kind != .spur && $0.kind != .transition
        }.flatMap { [($0.fromNode, $0), ($0.toNode, $0)] }, by: \.0)
            .mapValues(\.count)
        let landmarksByFloor = Dictionary(grouping: graph.directory.rooms.filter { !$0.isPrivate && $0.suiteParent == nil },
                                          by: \.floorID)

        func floor(_ nodeID: Int) -> Floor? { nodes[nodeID]?.floorID.flatMap { floors[$0] } }
        func bearing(_ edge: Edge, forward: Bool, arriving: Bool) -> Double? {
            let source = forward ? (arriving ? edge.endBearingDeg : edge.startBearingDeg)
                                 : (arriving ? edge.startBearingDeg : edge.endBearingDeg)
            return source.map { forward ? $0 : ($0 + 180).truncatingRemainder(dividingBy: 360) }
        }
        func turn(at nodeID: Int, incoming: (Edge, Bool), outgoing: (Edge, Bool)) -> InstructionKind? {
            guard publicDegree[nodeID, default: 0] >= 3,
                  let a = bearing(incoming.0, forward: incoming.1, arriving: true),
                  let b = bearing(outgoing.0, forward: outgoing.1, arriving: false) else { return nil }
            let raw = (b - a + 540).truncatingRemainder(dividingBy: 360) - 180
            let angle = abs(raw)
            guard angle >= 25 else { return nil }
            return switch (angle, raw > 0) {
            case (let value, false) where value <= 60: .slightLeft
            case (let value, true) where value <= 60: .slightRight
            case (let value, false) where value <= 150: .turnLeft
            case (let value, true) where value <= 150: .turnRight
            default: .uTurn
            }
        }
        /// The new building, its floor label and, when the label differs at the same level, the comparison that is the
        /// point of announcing a crossing: Dow floor 2 and GGBL floor 1 are the same level.
        func arrivalClause(_ new: Floor, comingFrom old: Floor?) -> String {
            let sameLevel = graph.floors.first { $0.buildingID == old?.buildingID && $0.level == new.level }.flatMap {
                $0.label == new.label ? nil : ", the same level as \(buildingName($0.buildingID)) floor \($0.label)"
            }
            return "\(buildingName(new.buildingID)), floor \(new.label)\(sameLevel ?? "")"
        }
        func leaving(_ old: Floor?) -> String { "Leave \(old.map { buildingName($0.buildingID) } ?? "the building")" }

        func step(_ index: Int, _ edge: Edge) -> (InstructionKind, String)? {
            let (from, to) = (nodeIDs[index], nodeIDs[index + 1])
            let (old, new) = (floor(from), floor(to))
            let crossing = old?.buildingID != new?.buildingID
            let door = edge.name.map { " through \($0)" } ?? ""
            switch (edge.kind, edge.transitionType) {
            // The door announces the crossing, because the link's far end already has the building's floor, which would
            // put "Enter" before the door. Entering is read from the nodes: `forward` says nothing about the map's outside.
            case (_, .entrance):
                return nodes[from]?.kind == .entrance
                    ? (.enterBuilding, new.map { "Enter \(buildingName($0.buildingID))\(door), floor \($0.label)" } ?? "Enter the building")
                    : (.exitBuilding, leaving(new) + door)
            case (.connector, _):
                let name = edge.name ?? "the connector"
                return (.takeConnector, crossing ? new.map { "Take \(name) into \(arrivalClause($0, comingFrom: old))" } ?? "Take \(name)" : "Take \(name)")
            case (.elevator, _):
                return (.elevator, "Take \(edge.name ?? "the elevator") to floor \(new?.label ?? "unknown")")
            case (.stair, _):
                let up = (new?.level ?? 0) > (old?.level ?? 0)
                return (up ? .stairsUp : .stairsDown, "Take \(edge.name ?? "the stairs") \(up ? "up" : "down") to floor \(new?.label ?? "unknown")")
            case (.entranceLink, _) where [index - 1, index + 1].contains { doorAt($0) }:
                return nil
            default:
                guard crossing else { return nil }
                return new.map { (.enterBuilding, "Enter \(arrivalClause($0, comingFrom: old))") } ?? (.exitBuilding, leaving(old))
            }
        }
        func doorAt(_ index: Int) -> Bool {
            halfEdges.indices.contains(index) && edges[halfEdges[index].edgeID]?.transitionType == .entrance
        }

        var drafts: [Draft] = []
        var run: [Int] = []
        func length(_ occurrences: [Int]) -> Int { occurrences.reduce(0) { $0 + segmentLengthsMM[$1] } }
        /// A turn's distance is the walk that follows it, so a run after a turn belongs to that turn.
        func flushRun() {
            guard !run.isEmpty else { return }
            if let last = drafts.indices.last, drafts[last].kind.isTurn {
                drafts[last].occurrences += run
                drafts[last].lengthMM += length(run)
            } else {
                let outdoors = edges[halfEdges[run[0]].edgeID].map { $0.kind == .outdoor || $0.kind == .entranceLink } ?? false
                drafts.append(Draft(kind: .proceed, text: "Continue along the \(outdoors ? "path" : "hallway")",
                                    occurrences: run, lengthMM: length(run)))
            }
            run = []
        }
        for index in halfEdges.indices {
            let half = halfEdges[index]
            guard let edge = edges[half.edgeID], nodeIDs.indices.contains(index + 1) else { continue }
            let turnKind = index > 0 ? edges[halfEdges[index - 1].edgeID].flatMap {
                turn(at: nodeIDs[index], incoming: ($0, halfEdges[index - 1].forward), outgoing: (edge, half.forward))
            } : nil
            if let (kind, text) = step(index, edge) {
                flushRun()
                let lengthMM = segmentLengthsMM[index]
                // One step per vertical leg: the search may return 1 → 3 → 5 where costs tie with 1 → 5.
                if kind == .elevator, let last = drafts.indices.last, drafts[last].kind == .elevator {
                    drafts[last].text = text
                    drafts[last].occurrences.append(index)
                    drafts[last].lengthMM += lengthMM
                } else {
                    drafts.append(Draft(kind: kind, text: text, occurrences: [index], lengthMM: lengthMM))
                }
            } else if let turnKind {
                flushRun()
                drafts.append(Draft(kind: turnKind, text: turnKind.instructionText, occurrences: [index],
                                    lengthMM: segmentLengthsMM[index]))
            } else {
                run.append(index)
            }
        }
        flushRun()

        func landmark(endingAt nodeID: Int) -> Room? {
            nodes[nodeID].flatMap { node in node.floorID.flatMap { landmarksByFloor[$0] }.flatMap { nearestRoom(to: node, among: $0, nodes: nodes) } }
        }
        let firstNode = nodeIDs.first ?? 0, lastNode = nodeIDs.last ?? 0
        let steps = Self.mergingShortSteps(drafts).map { draft -> RouteInstruction in
            let end = nodeIDs[(draft.occurrences.last ?? -1) + 1]
            // A walk up to a door ends on the entrance node, which carries the building's floor while standing outside.
            let outdoors = draft.occurrences.last.flatMap { edges[halfEdges[$0].edgeID] }
                .map { $0.kind == .outdoor || $0.kind == .entranceLink } ?? false
            let endFloor = outdoors ? nil : floor(end)
            let room = outdoors ? nil : landmark(endingAt: end)
            let toward = room.map(\.number).flatMap { number -> String? in
                draft.kind.isTurn ? " toward room \(number)" : draft.kind == .proceed ? " to room \(number)" : nil
            }
            return RouteInstruction(kind: draft.kind, text: draft.text + (toward ?? ""), edgeOccurrences: draft.occurrences,
                                    distanceM: Int((Double(draft.lengthMM) / 5000).rounded()) * 5,
                                    timeMS: draft.occurrences.reduce(0) { $0 + segmentTimesMS[$1] },
                                    floorLabel: endFloor?.label, floorID: endFloor?.floorID, landmark: room)
        }
        let rooms = Dictionary(grouping: graph.directory.rooms, by: \.roomID).compactMapValues(\.first)
        let target = destination ?? nodes[lastNode].flatMap { node in node.kind == .room ? node.refID.flatMap { rooms[$0] } : nil }
        let arrival = target.map { room in
            "Arrive at room \(room.number)\(room.suiteParent.flatMap { rooms[$0] }.map { ", inside \($0.number)" } ?? "")"
        } ?? buildingNames.first { id, _ in
            // CX-A2: a route to a building without an indoor map ends on the node pinned at its door.
            graph.directory.buildings.contains { $0.buildingID == id && !$0.indoorMapped && $0.destinationNodeID == lastNode }
        }.map { "Arrive at \($0.value)" } ?? "Arrive at your destination"
        return [RouteInstruction(kind: .start, text: "Start along the route", edgeOccurrences: [], distanceM: 0, timeMS: 0,
                                 floorLabel: floor(firstNode)?.label, floorID: floor(firstNode)?.floorID, landmark: landmark(endingAt: firstNode))]
            + steps
            + [RouteInstruction(kind: .arrive, text: arrival, edgeOccurrences: [], distanceM: 0, timeMS: 0,
                                floorLabel: floor(lastNode)?.label, floorID: floor(lastNode)?.floorID,
                                landmark: landmark(endingAt: lastNode))]
    }

    /// 4.8.4: a step under 5 m merges into the next one, which matters with tap-to-advance, where each is a tap. Turns
    /// stay in the text, because dropping one would misdirect. Announcements never merge away.
    private static func mergingShortSteps(_ drafts: [Draft]) -> [Draft] {
        var merged: [Draft] = []
        var pending: Draft?
        for (position, draft) in drafts.enumerated() {
            var next = draft
            if let short = pending {
                let rest = next.text.prefix(1).lowercased() + next.text.dropFirst()
                next.text = short.kind == .proceed ? (next.kind.isTurn ? "In a few steps, \(rest)" : next.text) : "\(short.text), then \(rest)"
                next.occurrences = short.occurrences + next.occurrences
                next.lengthMM += short.lengthMM
                pending = nil
            }
            let mergeable = next.kind == .proceed || next.kind.isTurn
            if mergeable, next.lengthMM < 5000, position < drafts.count - 1 {
                pending = next
            } else if next.kind == .proceed, next.lengthMM < 5000, let last = merged.indices.last {
                merged[last].occurrences += next.occurrences
                merged[last].lengthMM += next.lengthMM
            } else {
                merged.append(next)
            }
        }
        return merged
    }

    private struct Draft {
        let kind: InstructionKind
        var text: String
        var occurrences: [Int]
        var lengthMM: Int
    }
}

/// The package has no names, so a nearby room number is how a place gets told apart.
func nearestRoom(to node: Node, among rooms: [Room], nodes: [Int: Node]) -> Room? {
    func distance(_ room: Room) -> Double { nodes[room.nodeID].map { hypot($0.x - node.x, $0.y - node.y) } ?? .infinity }
    return rooms.min { (distance($0), $0.number) < (distance($1), $1.number) }
}

private extension InstructionKind {
    var instructionText: String {
        switch self {
        case .slightLeft: "Bear slightly left"
        case .slightRight: "Bear slightly right"
        case .turnLeft: "Turn left"
        case .turnRight: "Turn right"
        case .uTurn: "Make a U-turn"
        default: "Continue"
        }
    }
}
