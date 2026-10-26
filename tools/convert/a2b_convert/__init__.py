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
    """Each stage reports every problem it finds; the build stops after the first stage with any (stage gating).
    Output is staged in build.tmp/ and replaces build/ only once the package has passed every check."""
    src = load.load(root)
    problems, warnings = validate.validate(src)
    if problems or not build:
        return Report(problems, warnings, "VCN-1")
    staging = root / "build.tmp"
    if staging.exists():
        shutil.rmtree(staging)   # a leftover that cannot be removed (a locked file) raises with its real cause
    staging.mkdir()
    try:
        floors, pairs, problems = align.align(src, staging)
        if problems:
            return Report(problems, warnings, "VCN-2")
        tables, problems = graph.derive(src, floors, pairs)
        if problems:
            return Report(problems, warnings, "VCN-3")
        write.write(staging / "a2b_map.sqlite", src, floors, tables, build_number)
        replace_build(staging, root / "build")
        return Report([], warnings, "package")
    finally:
        shutil.rmtree(staging, ignore_errors=True)


def replace_build(staging: Path, out: Path) -> None:
    """Swap the staged output in. The old build/ is set aside first and restored if the swap fails, so a failed
    rename (e.g. a locked file on a Windows drive) never leaves the team without a package."""
    previous = out.with_name("build.old")
    if previous.exists() and not out.exists():
        previous.rename(out)   # an earlier run died between its two renames: build.old/ is the last good package
    elif previous.exists():
        shutil.rmtree(previous)
    if out.exists():
        out.rename(previous)
    try:
        staging.rename(out)
    except OSError:
        if previous.exists():
            previous.rename(out)
        raise
    shutil.rmtree(previous, ignore_errors=True)
