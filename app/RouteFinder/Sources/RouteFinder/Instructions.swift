import MapStore

public enum InstructionKind: Sendable, Hashable {
    case start, proceed, slightLeft, slightRight, turnLeft, turnRight, uTurn
    case stairsUp, stairsDown, elevator, entrance, exitBuilding, enterBuilding, takeConnector, arrive
}

/// A user-facing step. `edgeOccurrences` indexes the route's ordered half-edge list, so repeated edge IDs remain distinct.
public struct RouteInstruction: Sendable, Hashable {
    public let kind: InstructionKind
    public let text: String
    public let edgeOccurrences: [Int]
    public let distanceM: Int
    public let floorLabel: String?
}

public enum InstructionSynthesizer {
    public static func instructions(for route: RoutePath, in graph: MapGraph) -> [RouteInstruction] {
        let edges = Dictionary(uniqueKeysWithValues: graph.edges.map { ($0.edgeID, $0) })
        let nodes = Dictionary(uniqueKeysWithValues: graph.nodes.map { ($0.nodeID, $0) })
        let floors = Dictionary(uniqueKeysWithValues: graph.floors.map { ($0.floorID, $0) })
        let buildingNames = Dictionary(uniqueKeysWithValues: graph.directory.buildings.map { ($0.buildingID, $0.name) })
        func buildingName(_ id: String) -> String { buildingNames[id] ?? id }
        let publicDegree = Dictionary(grouping: graph.edges.filter {
            $0.access == .public && $0.kind != .spur && $0.kind != .transition
        }.flatMap { [($0.fromNode, $0), ($0.toNode, $0)] }, by: \.0)
            .mapValues(\.count)

        func floor(_ nodeID: Int) -> Floor? { nodes[nodeID]?.floorID.flatMap { floors[$0] } }
        func distance(_ occurrence: Int) -> Double { Double(route.segmentLengthsMM[occurrence]) / 1000 }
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
        func buildingChange(from source: Int, to destination: Int) -> (String, String?, InstructionKind)? {
            let old = floor(source), new = floor(destination)
            guard old?.buildingID != new?.buildingID else { return nil }
            guard let new else { return ("Leave \(old.map { buildingName($0.buildingID) } ?? "the building")", nil, .exitBuilding) }
            let comparison = graph.floors.first {
                $0.buildingID == old?.buildingID && $0.level == new.level
            }
            let sameLevel = comparison.flatMap {
                $0.label == new.label ? nil : "the same level as \(buildingName($0.buildingID)) floor \($0.label)"
            }
            let suffix = sameLevel.map { ", \($0)" } ?? ""
            return ("Enter \(buildingName(new.buildingID)), floor \(new.label)\(suffix)", new.label, .enterBuilding)
        }
        func special(_ edge: Edge, forward: Bool, from: Int, to: Int) -> (InstructionKind, String, String?)? {
            switch edge.transitionType {
            case .connector:
                return nil
            case .entrance:
                return (.entrance, "Pass through\(edge.name.map { " \($0)" } ?? " the entrance")", nil)
            case .stair, .elevator:
                return nil
            case .ramp, nil:
                if edge.kind == .connector {
                    return (.takeConnector, "Take connector\(edge.name.map { " \($0)" } ?? "")", nil)
                }
                guard edge.kind == .stair || edge.kind == .elevator else { return nil }
                let up = (floor(to)?.level ?? 0) > (floor(from)?.level ?? 0)
                return edge.kind == .elevator
                    ? (.elevator, "Take\(edge.name.map { " \($0)" } ?? " the elevator") to floor \(floor(to)?.label ?? "unknown")", floor(to)?.label)
                    : (up ? .stairsUp : .stairsDown, "Take\(edge.name.map { " \($0)" } ?? " the stairs") \(up ? "up" : "down")", floor(to)?.label)
            }
        }

        var result = [RouteInstruction(kind: .start, text: "Start along the route", edgeOccurrences: [], distanceM: 0, floorLabel: nil)]
        var run: [Int] = []
        func flushRun() {
            guard !run.isEmpty else { return }
            let meters = Int(run.reduce(0.0) { $0 + distance($1) }.rounded())
            result.append(RouteInstruction(kind: .proceed, text: "Continue along the hallway", edgeOccurrences: run,
                                           distanceM: meters, floorLabel: nil))
            run = []
        }
        for index in route.halfEdges.indices {
            let half = route.halfEdges[index]
            guard let edge = edges[half.edgeID], route.nodeIDs.indices.contains(index + 1) else { continue }
            let (from, to) = (route.nodeIDs[index], route.nodeIDs[index + 1])
            let change = buildingChange(from: from, to: to)
            let feature = special(edge, forward: half.forward, from: from, to: to)
            let turnKind = index > 0 ? edges[route.halfEdges[index - 1].edgeID].flatMap {
                turn(at: from, incoming: ($0, route.halfEdges[index - 1].forward), outgoing: (edge, half.forward))
            } : nil
            if let feature {
                flushRun()
                let addition = change.map { " \($0.0)" } ?? ""
                result.append(RouteInstruction(kind: feature.0, text: feature.1 + addition,
                                               edgeOccurrences: [index], distanceM: Int(distance(index).rounded()),
                                               floorLabel: change?.1 ?? feature.2))
            } else if let change {
                flushRun()
                result.append(RouteInstruction(kind: change.2, text: change.0, edgeOccurrences: [index],
                                               distanceM: Int(distance(index).rounded()), floorLabel: change.1))
            } else if let turnKind {
                flushRun()
                result.append(RouteInstruction(kind: turnKind, text: turnKind.instructionText,
                                               edgeOccurrences: [index], distanceM: Int(distance(index).rounded()), floorLabel: nil))
            } else {
                run.append(index)
            }
        }
        flushRun()
        result.append(RouteInstruction(kind: .arrive, text: "Arrive at your destination", edgeOccurrences: [], distanceM: 0,
                                       floorLabel: route.nodeIDs.last.flatMap { floor($0)?.label }))
        return result
    }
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
