import hashlib, sqlite3, struct
from contextlib import closing

TABLES = ["buildings", "building_names", "floors", "nodes", "edges", "rooms",
          "aliases", "connectors", "vertical_links", "vertical_landings", "entrances"]

def _enc(v):
    if v is None:             return b"\x00"
    if isinstance(v, int):    return b"\x01" + struct.pack(">q", v)
    if isinstance(v, float):  return b"\x02" + struct.pack(">d", v)
    b = v.encode("utf-8");    return b"\x03" + struct.pack(">I", len(b)) + b

def checksum(path):
    # Closed explicitly: an open handle blocks renaming build.tmp/ on a Windows drive (WSL /mnt/c).
    with closing(sqlite3.connect(path)) as con:
        return _digest(con)

# Sort by the columns that identify each row so insertion order does not change the checksum.
def _digest(con):
    h = hashlib.sha256()
    for t in TABLES:
        info = con.execute(f"PRAGMA table_info({t})").fetchall()
        cols = [r[1] for r in info]
        pk = [r[1] for r in sorted((r for r in info if r[5]), key=lambda r: r[5])]
        name = t.encode("utf-8")
        h.update(b"T" + struct.pack(">I", len(name)) + name)
        for row in con.execute(f"SELECT {', '.join(cols)} FROM {t} ORDER BY {', '.join(pk)}"):
            h.update(b"R" + b"".join(_enc(v) for v in row))
    return h.hexdigest()
