-- schema_version 1
CREATE TABLE manifest (key TEXT PRIMARY KEY, value TEXT NOT NULL);
-- keys: package_version, schema_version, coverage, crs, buildings (comma-separated),
--       built_at, source_commit, tool_version, node_count, edge_count, room_count, attribution, checksum

CREATE TABLE buildings (
  building_id         TEXT PRIMARY KEY,
  name                TEXT NOT NULL,
  center_x            REAL NOT NULL,     -- bbox centre of the building's hallway lines
  center_y            REAL NOT NULL,
  footprint           TEXT,              -- outline 'x y;x y;...', filled by CX-1 (S5)
  indoor_mapped       INTEGER NOT NULL CHECK (indoor_mapped IN (0,1)),
  destination_node_id INTEGER REFERENCES nodes);   -- CX-A2 (MVP); NULL until then

CREATE TABLE building_names (
  name_key    TEXT NOT NULL,
  building_id TEXT NOT NULL REFERENCES buildings,
  PRIMARY KEY (name_key, building_id));
CREATE INDEX building_names_key ON building_names(name_key);

CREATE TABLE floors (
  floor_id        TEXT PRIMARY KEY,      -- 'DOW-2'
  building_id     TEXT NOT NULL REFERENCES buildings,
  label           TEXT NOT NULL,
  level           REAL NOT NULL CHECK (level * 2 = CAST(level * 2 AS INTEGER)),  -- whole or half
  floor_height_m  REAL NOT NULL,
  floorplan_image TEXT NOT NULL,         -- 'DOW_2.png'
  image_left REAL NOT NULL, image_bottom REAL NOT NULL,
  image_right REAL NOT NULL, image_top REAL NOT NULL,
  UNIQUE (building_id, label));
CREATE INDEX floors_level ON floors(level);

CREATE TABLE nodes (
  node_id  INTEGER PRIMARY KEY,
  kind     TEXT NOT NULL CHECK (kind IN ('junction','attach','room','vertical',
                                         'connector','entrance','stop')),
  floor_id TEXT REFERENCES floors,       -- NULL only for outdoor nodes
  level    REAL,                         -- NULL only for outdoor nodes
  x REAL NOT NULL, y REAL NOT NULL,      -- rounded to 1 mm
  ref_id   TEXT,                         -- room_id, vlink_id, connector_id or entrance_id
  CHECK ((floor_id IS NULL) = (level IS NULL)));
CREATE INDEX nodes_floor ON nodes(floor_id);
CREATE INDEX nodes_kind  ON nodes(kind);
CREATE INDEX nodes_ref   ON nodes(ref_id);

CREATE TABLE edges (
  edge_id           INTEGER PRIMARY KEY,
  from_node         INTEGER NOT NULL REFERENCES nodes,  -- attach node for spur/transition
  to_node           INTEGER NOT NULL REFERENCES nodes,  -- feature node for spur/transition
  kind              TEXT NOT NULL CHECK (kind IN ('corridor','lobby','connector','outdoor',
                      'entrance_link','spur','stair','elevator','ramp','transition')),
  transition_type   TEXT CHECK (transition_type IN ('connector','entrance','stair','elevator','ramp')),
  ref_id            TEXT,                -- connector_id, vlink_id or entrance_id
  length_m          REAL NOT NULL,
  access            TEXT NOT NULL CHECK (access IN ('public','private','service')),
  step_free         INTEGER NOT NULL CHECK (step_free IN (0,1)),
  min_clear_width_m REAL,                -- NULL = not surveyed (never "wide")
  entry             TEXT NOT NULL CHECK (entry IN ('open','card_access')),
  covered           INTEGER NOT NULL CHECK (covered IN (0,1)),
  width_m           REAL NOT NULL,
  name              TEXT,
  shape             TEXT NOT NULL,       -- 'x y;x y;...' from from_node to to_node, 3 decimals
  start_bearing_deg REAL,                -- first segment, from -> to; NULL if < 1 cm or not flat
  end_bearing_deg   REAL,                -- last segment, from -> to; same NULL rule
  exit_only         INTEGER NOT NULL DEFAULT 0 CHECK (exit_only IN (0,1)),
  CHECK ((kind = 'transition') = (transition_type IS NOT NULL)),
  CHECK (exit_only = 0 OR kind = 'transition'));
CREATE INDEX edges_from      ON edges(from_node);
CREATE INDEX edges_to        ON edges(to_node);
CREATE INDEX edges_kind      ON edges(kind);
CREATE INDEX edges_step_free ON edges(step_free);

CREATE TABLE rooms (
  room_id      TEXT PRIMARY KEY,         -- 'GGBL-1571'
  building_id  TEXT NOT NULL REFERENCES buildings,
  floor_id     TEXT NOT NULL REFERENCES floors,
  room_number  TEXT NOT NULL,
  node_id      INTEGER NOT NULL REFERENCES nodes,
  space_type   TEXT NOT NULL,
  access       TEXT NOT NULL CHECK (access IN ('public','private')),
  display_name TEXT,
  suite_parent TEXT REFERENCES rooms);
CREATE INDEX rooms_number ON rooms(building_id, room_number);
CREATE INDEX rooms_node   ON rooms(node_id);

CREATE TABLE aliases (
  alias_key TEXT NOT NULL,
  room_id   TEXT NOT NULL REFERENCES rooms,
  source    TEXT NOT NULL CHECK (source IN ('traced','generated')),
  PRIMARY KEY (alias_key, room_id));
CREATE INDEX aliases_key ON aliases(alias_key);

CREATE TABLE connectors (
  connector_id TEXT PRIMARY KEY,
  join_type    TEXT NOT NULL CHECK (join_type IN ('doorway','bridge')),
  node_a       INTEGER NOT NULL REFERENCES nodes,   -- owning side's connector node
  node_b       INTEGER NOT NULL REFERENCES nodes,   -- far side's connector node
  floor_a      TEXT NOT NULL REFERENCES floors,
  floor_b      TEXT NOT NULL REFERENCES floors,
  level        REAL NOT NULL,
  name         TEXT,
  access       TEXT NOT NULL CHECK (access IN ('public','private')),
  step_free    INTEGER NOT NULL CHECK (step_free IN (0,1)),
  entry        TEXT NOT NULL CHECK (entry IN ('open','card_access')));

CREATE TABLE vertical_links (
  vlink_id    TEXT PRIMARY KEY,
  kind        TEXT NOT NULL CHECK (kind IN ('stair','elevator','ramp')),
  building_id TEXT NOT NULL REFERENCES buildings,
  access      TEXT NOT NULL CHECK (access IN ('public','private')),
  name        TEXT);

CREATE TABLE vertical_landings (
  vlink_id TEXT NOT NULL REFERENCES vertical_links,
  node_id  INTEGER NOT NULL REFERENCES nodes,       -- the 'vertical' landing node
  level    REAL NOT NULL,
  PRIMARY KEY (vlink_id, node_id));
CREATE INDEX vertical_landings_node ON vertical_landings(node_id);

CREATE TABLE entrances (
  entrance_id    TEXT PRIMARY KEY,
  node_id        INTEGER NOT NULL REFERENCES nodes,
  entrance_class TEXT NOT NULL CHECK (entrance_class IN
                   ('main','secondary','emergency_only','service')),
  step_free      INTEGER NOT NULL CHECK (step_free IN (0,1)),
  entry          TEXT NOT NULL CHECK (entry IN ('open','card_access')),
  lat REAL NOT NULL, lon REAL NOT NULL,
  name           TEXT);
CREATE INDEX entrances_node ON entrances(node_id);
