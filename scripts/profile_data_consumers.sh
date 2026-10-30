#!/usr/bin/env sh
set -eu
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
export KVIST_ROOT="$ROOT/src/kvist"
probe_dir=$(mktemp -d)
trap 'rm -rf "$probe_dir"' EXIT INT TERM
compiler=${KVIST_BENCH_COMPILER:-"$probe_dir/kvist"}
if [ -z "${KVIST_BENCH_COMPILER:-}" ]; then
    odin build "$ROOT/src/cli/kvist" -o:speed -out:"$compiler"
fi
python3 "$ROOT/scripts/prepare_data_consumers.py" "$ROOT" "$probe_dir" "${KVIST_VEV_ROOT:-$ROOT/../vev}" "${KVIST_HTML_ROOT:-$ROOT/../kvist-html}"
"$compiler" "$probe_dir/consumers.kvist" -o "$probe_dir/consumers.odin"
python3 "$ROOT/scripts/profile_data_consumers.py" "$probe_dir/consumers.odin"
if [ -n "${KVIST_PROFILE_ODIN:-}" ]; then
    python3 - "$probe_dir/consumers.odin" "$KVIST_PROFILE_ODIN" <<'PY'
import sys
from pathlib import Path
source, target = map(Path, sys.argv[1:])
target.write_text(source.read_text().replace(source.name + '.packages/', target.name + '.packages/'))
PY
    if [ -d "$probe_dir/consumers.odin.packages" ]; then
        mkdir -p "$KVIST_PROFILE_ODIN.packages"
        cp -R "$probe_dir/consumers.odin.packages/." "$KVIST_PROFILE_ODIN.packages/"
    fi
fi
odin build "$probe_dir/consumers.odin" -file -o:none -out:"$probe_dir/consumers"
printf 'phase\toperation\tkind\tsize\tcalls\n'
profile_status=0
for phase in transaction edn query map-query pull html-32 html-256 template typed-contact; do
    if "$probe_dir/consumers" "$phase"; then
        printf 'consumer phase %s passed\n' "$phase" >&2
    else
        phase_status=$?
        printf 'consumer phase %s failed (%s)\n' "$phase" "$phase_status" >&2
        profile_status=1
    fi
done
exit "$profile_status"
