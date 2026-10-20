"""A2B map conversion: floor GeoPackages -> SQLite map package (VCN-1 to VCN-3)."""
import shutil
from pathlib import Path
from typing import NamedTuple

from . import align, graph, load, validate, write
from .load import Problem


class Report(NamedTuple):
    problems: list[Problem]
    warnings: list[Problem]
    stage: str          # the stage that rejected, or the last one run


def run(root: Path, *, build: bool = True, build_number: int = 1) -> Report:
    """Each stage reports every problem it finds; the build stops after the first stage with any (stage gating)."""
    src = load.load(root)
    problems, warnings = validate.validate(src)
    if problems or not build:
        return Report(problems, warnings, "VCN-1")
    stage, out = root / "build.tmp", root / "build"
    shutil.rmtree(stage, ignore_errors=True)
    stage.mkdir()
    try:
        floors, pairs, problems = align.align(src, stage)
        if problems:
            return Report(problems, warnings, "VCN-2")
        tables, problems = graph.derive(src, floors, pairs)
        if problems:
            return Report(problems, warnings, "VCN-3")
        write.write(stage / "a2b_map.sqlite", src, floors, tables, build_number)
        shutil.rmtree(out, ignore_errors=True)
        stage.rename(out)
        return Report([], warnings, "package")
    finally:
        shutil.rmtree(stage, ignore_errors=True)
