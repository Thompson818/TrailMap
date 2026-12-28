#!/bin/sh
set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
MODEL="$ROOT/TrailMap/RouteModels.swift"
PRELUDE="$ROOT/data-pipeline/route_catalog/swift/route_package_prelude.swift"
MAIN="$ROOT/data-pipeline/route_catalog/swift/route_package_main.swift"
WORKDIR=${TMPDIR:-/tmp}/trailmap-route-package-validation
mkdir -p "$WORKDIR"
SOURCE="$WORKDIR/validate_route_package.swift"
BINARY="$WORKDIR/validate_route_package"

cat "$PRELUDE" "$MODEL" "$MAIN" > "$SOURCE"
swiftc "$SOURCE" -o "$BINARY"
exec "$BINARY" "$@"
