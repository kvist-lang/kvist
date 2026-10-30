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
python3 - "$ROOT" "$probe_dir" "${KVIST_VEV_ROOT:-$ROOT/../vev}" <<'PY'
import json, sys
from pathlib import Path
root, out, vev = map(Path, sys.argv[1:])
workload = out / 'workload'
workload.mkdir()
(workload / 'consumer.kvist').write_text((out / 'consumers.kvist').read_text().replace('(package main)', '(package consumer)'))
source = (root / 'benchmarks/data_consumer_bench.kvist').read_text()
source = source.replace('"__CONSUMERS__"', json.dumps(str(workload)))
source = source.replace('"__VEV_APP__"', json.dumps(str((vev / 'src/vev_app').resolve())))
(out / 'bench.kvist').write_text(source)
PY
"$compiler" "$probe_dir/bench.kvist" -o "$probe_dir/bench.odin"
if [ -n "${KVIST_CONSUMER_BENCH_ODIN:-}" ]; then
    python3 - "$probe_dir/bench.odin" "$KVIST_CONSUMER_BENCH_ODIN" <<'PY'
import shutil, sys
from pathlib import Path
source, target = map(Path, sys.argv[1:])
target.write_text(source.read_text().replace(source.name + '.packages/', target.name + '.packages/'))
packages = Path(str(source) + '.packages')
if packages.exists():
    shutil.copytree(packages, str(target) + '.packages', dirs_exist_ok=True)
PY
fi
odin build "$probe_dir/bench.odin" -file -o:speed -out:"$probe_dir/bench"
if [ -n "${KVIST_CONSUMER_BENCH_OUT:-}" ]; then
    cp "$probe_dir/bench" "$KVIST_CONSUMER_BENCH_OUT"
fi
printf 'phase\tmode\tsample\trepetitions\telapsed_ns\theap_allocations\theap_bytes\theap_baseline\theap_peak\theap_after_operation\theap_after_teardown\ttemp_allocations\ttemp_bytes\n'
python3 - "$probe_dir/bench" "${1:-7}" <<'PY'
import subprocess, sys
binary, samples = sys.argv[1], int(sys.argv[2])
if samples < 1:
    raise SystemExit('samples must be positive')
for phase in ['transaction', 'edn', 'query', 'map-query', 'pull', 'html-32', 'html-256', 'template']:
    reps = 1 if phase == 'transaction' else 1000
    for mode in ['timing', 'allocations']:
        for sample in range(samples):
            subprocess.run([binary, phase, mode, str(reps if mode == 'timing' else 1), str(sample)], check=True)
PY
