"""Exports the OSM building outlines to a file the app draws under the paths, so they have something to sit against.

Display only: the map package's buildings feed GPS start resolution, where nine more outlines would turn fixes near
them into "Choose a room". Run it with the tools/convert environment:
    python tools/basemap/export_buildings.py map/plans/osm_buildings.gpkg app/A2B/A2B/Buildings.json
"""
import json
import sys

from osgeo import ogr

source = ogr.Open(sys.argv[1])
layer = source.GetLayer("building")
assert layer.GetSpatialRef().GetAuthorityCode(None) == "32617", "the app draws in EPSG:32617 map metres"
buildings = []
for feature in layer:
    geometry = feature.GetGeometryRef()
    polygons = [geometry] if geometry.GetGeometryType() == ogr.wkbPolygon else [geometry.GetGeometryRef(i) for i in range(geometry.GetGeometryCount())]
    rings = [[[round(x, 2), round(y, 2)] for x, y, *_ in polygon.GetGeometryRef(0).GetPoints()] for polygon in polygons]
    # Short names only: the full names don't fit at the zoom where labels show, and unnamed outlines need none.
    buildings.append({"label": feature.GetField("short_name"), "rings": rings})
with open(sys.argv[2], "w") as out:
    json.dump(buildings, out, separators=(",", ":"))
print(f"{len(buildings)} buildings")
