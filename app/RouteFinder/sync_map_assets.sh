#!/usr/bin/env bash
# Copies the converter's output into the package so the app can bundle it. Run after `python -m a2b_convert build`;
# BundledAssetTests fails in CI when the copy no longer matches a fresh build.
set -euo pipefail
root="$(cd "$(dirname "$0")/../.." && pwd)"
resources="$root/app/RouteFinder/Sources/MapStore/Resources"
rm -rf "$resources/floorplans"
mkdir -p "$resources"
cp "$root/build/a2b_map.sqlite" "$resources/a2b_map.sqlite"
cp -R "$root/build/floorplans" "$resources/floorplans"
