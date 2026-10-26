"""CLI: python -m a2b_convert {validate,build} [--root DIR] [--build-number N]"""
import argparse
import sys
from pathlib import Path

from . import load, run


def main(argv=None) -> int:
    """Prints warnings, then every rejection as file:layer:fid: rule: message; exit code 1 on any rejection."""
    parser = argparse.ArgumentParser(prog="a2b_convert")
    parser.add_argument("command", choices=("validate", "build"))
    parser.add_argument("--root", type=Path, help="repository root (default: nearest folder with map/floors.csv)")
    parser.add_argument("--build-number", type=int, default=1, help="that day's build number for package_version")
    args = parser.parse_args(argv)
    if (root := args.root or load.find_root(Path.cwd())) is None:
        parser.error("no map/floors.csv above the current directory; pass --root")
    report = run(root, build=args.command == "build", build_number=args.build_number)
    for warning in report.warnings:
        print(f"warning: {warning}", file=sys.stderr)
    for problem in report.problems:
        print(problem, file=sys.stderr)
    if report.problems:
        print(f"{report.stage}: {len(report.problems)} rejection(s); nothing written", file=sys.stderr)
        return 1
    wrote = f"; wrote {root / 'build/a2b_map.sqlite'}" if args.command == "build" else ""
    print(f"{report.stage}: ok, {len(report.warnings)} warning(s){wrote}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
