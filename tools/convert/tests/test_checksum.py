"""checksum_v1: the shipped vector hashes to the published value, which XCTest asserts too."""
from pathlib import Path

from fixtures.make_fixtures import make_checksum_vector

from a2b_convert.checksum import checksum

VECTORS = Path(__file__).parent / "vectors"
PUBLISHED = (VECTORS / "checksum_v1.sha256").read_text().split()[0]


def test_shipped_vector_matches_published_hash():
    assert checksum(VECTORS / "checksum_v1.sqlite") == PUBLISHED == "b81180dc1e90d747b51065ffcf01528d2495be107d567a0e0e6ef14051f8d355"


def test_vector_rebuilt_from_schema_matches(tmp_path):
    """Guards schema.sql: any column change alters the vector's hash."""
    make_checksum_vector(tmp_path / "v.sqlite")
    assert checksum(tmp_path / "v.sqlite") == PUBLISHED
