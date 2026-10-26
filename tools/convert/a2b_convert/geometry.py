"""Tolerances and attach rules shared by VCN-1 and VCN-3, so a point that passes R4 in validation attaches to the
same line in the graph."""
import numpy as np
import shapely
from shapely import Point, STRtree

from .load import Feature, FloorFile

# D6 tolerances, in metres. MERGE: points this close are one place (touching, splitting, node merging). ATTACH: an
# attach position may slide this far along its line onto a vertex (4.2.3). MAX: a point further than this from every
# hallway line is off the network (R4).
MERGE, ATTACH, MAX = 0.01, 0.5, 1.0


def geom_key(geom) -> tuple:
    return tuple((round(x, 3), round(y, 3)) for x, y in geom.coords)


def hallway_lines(floor_file: FloorFile) -> list[Feature]:
    """Valid lines in geometry order, so ties never depend on file order or QGIS feature ids."""
    valid = (line for line in floor_file.layers["hallways"] if line.geom is not None and line.geom.length > 0)
    return sorted(valid, key=lambda line: geom_key(line.geom))


def nearest(point: Point, geoms: np.ndarray, tree: STRtree) -> tuple[int | None, tuple[int, ...]]:
    """The line a point attaches to and every line tied with it within MERGE. Lines come from hallway_lines(), so the
    lowest index is the line whose geometry sorts first, which wins the tie."""
    candidates = tree.query(point, predicate="dwithin", distance=MAX)
    if not candidates.size:
        return None, ()
    distances = shapely.distance(geoms[candidates], point)
    tied = tuple(int(i) for i in np.sort(candidates[distances <= distances.min() + MERGE]))
    return tied[0], tied
