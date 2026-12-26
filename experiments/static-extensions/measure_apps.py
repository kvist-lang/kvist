"""Compare native allocation requests on identical inputs in isolated Ro and Vev copies."""

import argparse
import os
from pathlib import Path
import shutil
import subprocess
from tempfile import TemporaryDirectory

from applications.verify import snapshot as vev_snapshot, try_serializer
from ro.verify import snapshot as ro_snapshot, trial_sources

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]


def measure(work, args):
    env = dict(PATH=os.environ["PATH"], HOME=str(work), TMPDIR=str(work) + os.sep,
               KVIST_ROOT=str(ROOT / "src/kvist"), KVIST_CACHE_DIR=str(work / "cache"))
    compiler = args.experimental
    if compiler is None:
        compiler = work / "kvist"
        subprocess.run(["odin", "build", ROOT / "src/cli/kvist", "-out:" + str(compiler),
                        "-define:KVIST_EXPERIMENTAL_EXTENSIONS=true"], check=True, env=env)
    ro = work / "ro"
    ro.mkdir()
    ro_snapshot(args.repos / "ro/ro-agent-ops", args.repos / "temporal-sdk-odin", ro)
    vev = vev_snapshot(args.repos, work, "vev")
    for app, fixture, expected in ((ro, "ro/measure-selection.kvist", 8),
                                   (vev, "applications/measure-serialization.kvist", 4)):
        main = app / "measure/main.kvist"
        main.parent.mkdir()
        shutil.copyfile(HERE / fixture, main)
        for variant in ("loop", "collections"):
            if variant == "collections":
                if app == ro:
                    trial_sources(app)
                else:
                    try_serializer(app / "src")
            result = subprocess.run([compiler, "run", main], cwd=app, capture_output=True, text=True,
                                    env=env, timeout=240)
            rows = result.stdout.splitlines()
            if result.returncode or len(rows) != expected:
                raise RuntimeError(f"{app.name} {variant}: {result.stderr[-1400:]} {result.stdout[-300:]}")
            for row in rows:
                print(variant, row, flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--repos", type=Path, default=Path.home() / "Projects")
    parser.add_argument("--experimental", type=lambda s: Path(s).resolve())
    with TemporaryDirectory(prefix="kvist-alloc-") as directory:
        measure(Path(directory).resolve(), parser.parse_args())
