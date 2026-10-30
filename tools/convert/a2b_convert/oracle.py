"""IOPE-2's independent all-pairs cost oracle: one Dijkstra per public origin, with its own integer cost function
written from the proposal's cost table (4.8.1), so a cost-table bug in the app cannot pass by agreeing with itself."""
import csv
import heapq
import math
import sqlite3
from collections import defaultdict
from contextlib import closing
from pathlib import Path

INDOOR_MM_PER_S, OUTDOOR_MM_PER_S = 1300, 1400
FIXED_MS = {"connector": 2500, "entrance": 10000, "ramp": 0}
ENTERING_MS = {"stair": 5000, "elevator": 40000}


def mm(v: float) -> int:
    """The pinned rounding rule shared with the app: halves round up, unlike round()."""
    return math.floor(v * 1000 + 0.5)


def walk_ms(length_mm: int, speed: int) -> int:
    return -(-length_mm * 1000 // speed)


def stored_mm(length_m: float, a: tuple, b: tuple) -> int:
    """No edge shorter than the straight line between its ends, rounded up."""
    squared = (mm(a[0]) - mm(b[0])) ** 2 + (mm(a[1]) - mm(b[1])) ** 2
    chord = math.isqrt(squared)
    return max(mm(length_m), chord + (chord * chord < squared))


def cost_ms(kind: str, transition_type: str | None, length: int, forward: bool, levels: tuple) -> int:
    """Cost of walking an edge from -> to (forward) or back; `levels` are the walked-from and walked-to levels."""
    match kind:
        case "corridor" | "lobby" | "connector" | "ramp":
            return walk_ms(length, INDOOR_MM_PER_S)
        case "outdoor" | "entrance_link":
            return walk_ms(length, OUTDOOR_MM_PER_S)
        case "spur":
            return 0
        case "transition" if transition_type in ENTERING_MS:
            return ENTERING_MS[transition_type] if forward else 0
        case "transition":
            return FIXED_MS[transition_type]
        case "stair":
            climb = int(levels[1] * 2) - int(levels[0] * 2)
            return (7500 * climb if climb > 0 else 5500 * -climb) + walk_ms(length, INDOOR_MM_PER_S)
        case "elevator":
            return 2500 * abs(int(levels[1] * 2) - int(levels[0] * 2)) + walk_ms(length, INDOOR_MM_PER_S)
    raise ValueError(f"no cost for edge kind {kind!r}")


def neighbours(con: sqlite3.Connection) -> dict[int, list[tuple[int, int]]]:
    """Public edges only, and an exit-only edge only from -> to."""
    nodes = {row[0]: row[1:] for row in con.execute("SELECT node_id, x, y, level FROM nodes")}
    out = defaultdict(list)
    for a, b, kind, transition_type, length_m, exit_only in con.execute(
            "SELECT from_node, to_node, kind, transition_type, length_m, exit_only FROM edges WHERE access = 'public'"):
        length = stored_mm(length_m, nodes[a][:2], nodes[b][:2])
        levels = nodes[a][2], nodes[b][2]
        out[a].append((b, cost_ms(kind, transition_type, length, True, levels)))
        if not exit_only:
            out[b].append((a, cost_ms(kind, transition_type, length, False, levels[::-1])))
    return out


def dijkstra(out: dict[int, list[tuple[int, int]]], origin: int) -> dict[int, int]:
    best, queue = {origin: 0}, [(0, origin)]
    while queue:
        g, u = heapq.heappop(queue)
        if g > best[u]:
            continue
        for v, c in out[u]:
            if g + c < best.get(v, math.inf):
                best[v] = g + c
                heapq.heappush(queue, (g + c, v))
    return best


def write_oracle(package: Path, out_csv: Path) -> None:
    """Every ordered pair of different public nodes (nodes with at least one public edge), sorted, with an empty
    cost where there is no route."""
    with closing(sqlite3.connect(f"file:{package}?mode=ro", uri=True)) as con:
        out = neighbours(con)
        public = sorted({n for row in con.execute("SELECT from_node, to_node FROM edges WHERE access = 'public'")
                         for n in row})
    with out_csv.open("w", newline="") as f:
        w = csv.writer(f, lineterminator="\n")
        w.writerow(["from_node", "to_node", "cost_ms"])
        for origin in public:
            best = dijkstra(out, origin)
            w.writerows((origin, goal, best.get(goal, "")) for goal in public if goal != origin)
