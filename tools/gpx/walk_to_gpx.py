"""Turns a walk from the app's --log-walk into a GPX route, so Xcode can run LocationFeed.live() without walking.

The package has no metres-to-latitude conversion, so this stays outside the app. Run it with the tools/convert environment:
    python tools/gpx/walk_to_gpx.py walk.jsonl app/A2B/MainTrip.gpx
"""
import json
import sys
from datetime import datetime, timedelta, timezone

from pyproj import Transformer

# Swift's default Date encoding counts seconds from this moment.
SWIFT_EPOCH = datetime(2001, 1, 1, tzinfo=timezone.utc)

to_lat_lon = Transformer.from_crs("EPSG:32617", "EPSG:4326", always_xy=True)
with open(sys.argv[1]) as walk, open(sys.argv[2], "w") as gpx:
    gpx.write('<?xml version="1.0"?>\n<gpx version="1.1" creator="A2B">\n')
    for line in walk:
        fix = json.loads(line)
        lon, lat = to_lat_lon.transform(fix["point"]["x"], fix["point"]["y"])
        time = SWIFT_EPOCH + timedelta(seconds=fix["sampledAt"])
        gpx.write(f'  <wpt lat="{lat:.7f}" lon="{lon:.7f}"><time>{time:%Y-%m-%dT%H:%M:%SZ}</time></wpt>\n')
    gpx.write("</gpx>\n")
