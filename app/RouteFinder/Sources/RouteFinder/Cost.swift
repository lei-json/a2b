import MapStore

/// The pinned rounding rule shared with the Python oracle: halves always round up, because Swift's `.rounded()` and
/// Python's `round()` treat them differently.
func millimetres(_ metres: Double) -> Int { Int((metres * 1000 + 0.5).rounded(.down)) }
func decimetres(_ metres: Double) -> Int { Int((metres * 10 + 0.5).rounded(.down)) }

/// Integer square roots, so straight lines in millimetres agree with Python to the millimetre.
func squareRoot(_ n: Int) -> Int {
    var root = Int(Double(n).squareRoot())
    while root * root > n { root -= 1 }
    while (root + 1) * (root + 1) <= n { root += 1 }
    return root
}

func squareRootUp(_ n: Int) -> Int {
    let root = squareRoot(n)
    return root * root < n ? root + 1 : root
}

func squaredDistance(_ ax: Int, _ ay: Int, _ bx: Int, _ by: Int) -> Int { (ax - bx) * (ax - bx) + (ay - by) * (ay - by) }

let indoorMMPerS = 1300
let outdoorMMPerS = 1400

func walkingMS(_ lengthMM: Int, mmPerS: Int) -> Int { (lengthMM * 1000 + mmPerS - 1) / mmPerS }

/// Rounded down at the fastest speed in the table, while every cost rounds up: that keeps the heuristic consistent.
func estimateMS(_ straightMM: Int) -> Int { straightMM * 1000 / outdoorMMPerS }

/// Proposal 4.8.1 in whole milliseconds. `climb` is the half-levels walked up (negative walking down); `forward` is
/// from → to, which for a transition means entering the feature.
func standardCost(_ kind: Edge.Kind, _ transitionType: Edge.TransitionType?, lengthMM: Int, forward: Bool,
                  climb: Int) -> Int {
    switch kind {
    case .corridor, .lobby, .connector, .ramp: walkingMS(lengthMM, mmPerS: indoorMMPerS)
    case .outdoor, .entranceLink: walkingMS(lengthMM, mmPerS: outdoorMMPerS)
    case .spur: 0
    case .transition:
        switch transitionType {
        case .connector: 2500
        case .entrance: 10000
        case .stair: forward ? 5000 : 0
        case .elevator: forward ? 40000 : 0
        case .ramp, nil: 0
        }
    case .stair: (climb > 0 ? 7500 * climb : -5500 * climb) + walkingMS(lengthMM, mmPerS: indoorMMPerS)
    case .elevator: 2500 * abs(climb) + walkingMS(lengthMM, mmPerS: indoorMMPerS)
    }
}

/// Which search found a path. `description` is the label proposal 4.4.2 stores: standard, all-indoor, …, penalty-k.
public enum SearchLabel: Sendable, Hashable, CustomStringConvertible, Codable {
    case standard, allIndoor, mostlyOutdoor, excludeStairs
    case penalty(Int)

    /// The targeted searches, in the fixed order RANK-2's alternatives run them.
    static let targeted: [SearchLabel] = [.allIndoor, .excludeStairs, .mostlyOutdoor]

    public var description: String {
        switch self {
        case .standard: "standard"
        case .allIndoor: "all-indoor"
        case .mostlyOutdoor: "mostly-outdoor"
        case .excludeStairs: "exclude-stairs"
        case .penalty(let round): "penalty-\(round)"
        }
    }
}

/// Changes costs for one search without touching the index, and can only raise them, so the heuristic stays a
/// lower bound under every profile.
struct CostProfile: Sendable {
    static let excludableKinds: Set<Edge.Kind> = [.outdoor, .entranceLink, .stair]
    static let scaledKinds: Set<Edge.Kind> = [.corridor, .lobby, .ramp, .stair, .elevator]
    static let penaltyThousandths = [1000, 1500, 2250, 3375]
    static let standard = CostProfile(label: .standard)

    let label: SearchLabel
    /// Thousandths per edge position; empty means no penalties.
    let penalty: [Int]
    let excludedKinds: Set<Edge.Kind>
    let excludesOutdoorExposure: Bool
    let restrictedBuildings: Set<String>?
    /// When set, indoor kinds belonging to none of these buildings cost 4 times as much.
    let endpointBuildings: Set<String>?
    let surcharge: [Edge.TransitionType: Int]

    init(label: SearchLabel, penalty: [Int] = [], excludedKinds: Set<Edge.Kind> = [],
         excludesOutdoorExposure: Bool = false,
         endpointBuildings: Set<String>? = nil, restrictedBuildings: Set<String>? = nil,
         surcharge: [Edge.TransitionType: Int] = [:]) {
        precondition(excludedKinds.isSubset(of: Self.excludableKinds),
                     "excluding spurs or transitions would silently make every room unreachable")
        self.label = label
        self.penalty = penalty
        self.excludedKinds = excludedKinds
        self.excludesOutdoorExposure = excludesOutdoorExposure
        self.restrictedBuildings = restrictedBuildings
        self.endpointBuildings = endpointBuildings
        self.surcharge = surcharge
    }

    /// The profile a label names. Penalty rounds need the earlier routes, so they are built in alternativeRoutes, and
    /// a penalty label picked for a reroute means standard costs.
    init(_ label: SearchLabel, originBuilding: String?, destinationBuilding: String?) {
        switch label {
        case .allIndoor: self.init(label: label, excludesOutdoorExposure: true)
        case .mostlyOutdoor:
            let endpointBuildings = Set([originBuilding, destinationBuilding].compactMap { $0 })
            self.init(label: label, endpointBuildings: endpointBuildings, restrictedBuildings: endpointBuildings,
                      surcharge: [.connector: 60000])   //TODO: Fix this. Indoor connectors shouldn't add cost
        case .excludeStairs: self.init(label: label, excludedKinds: [.stair])
        case .standard, .penalty: self = .standard
        }
    }

    /// True also for profiles that only exclude kinds, such as all-indoor: their costs are the standard ones.
    var keepsStandardCosts: Bool { penalty.isEmpty && endpointBuildings == nil && surcharge.isEmpty }

    /// Both factors are whole thousandths and the product is rounded up once.
    func cost(_ half: Half, _ edge: EdgeFacts) -> Int {
        let penaltyFactor = penalty.isEmpty ? 1000 : penalty[half.edge]
        let scaling = endpointBuildings.map { buildings in
            Self.scaledKinds.contains(edge.kind) && !(edge.building.map(buildings.contains) ?? false) ? 4000 : 1000
        } ?? 1000
        let scaled = penaltyFactor == 1000 && scaling == 1000
            ? half.cost : (half.cost * penaltyFactor * scaling + 999_999) / 1_000_000
        return scaled + (edge.transitionType.flatMap { surcharge[$0] } ?? 0)
    }
}
