#!/usr/bin/env sh

set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
export KVIST_ROOT="$ROOT/src/kvist"
tmp_dir=$(mktemp -d)
trap 'rm -rf "$tmp_dir"' EXIT INT TERM

compiler=${KVIST_BENCH_COMPILER:-"$tmp_dir/kvist"}
if [ -z "${KVIST_BENCH_COMPILER:-}" ]; then
    odin build "$ROOT/src/cli/kvist" -o:speed -out:"$compiler"
fi
"$compiler" "$ROOT/benchmarks/data_map_lookup.kvist" -o "$tmp_dir/data-map-lookup.odin"
odin build "$tmp_dir/data-map-lookup.odin" -file -o:speed \
    -define:KVIST_DATA_MAP_INDEX_THRESHOLD="${KVIST_BENCH_MAP_INDEX_THRESHOLD:-32}" \
    -out:"$tmp_dir/data-map-lookup"
"$tmp_dir/data-map-lookup" "$@"
