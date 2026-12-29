"""Run the repository's Datalog boundary and its formatter with an imported reader."""

import argparse
import os
from pathlib import Path
import shutil
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[3]
VEV = "2dce405cecddb41ad7b87f5dd9276ca31c97fc1e"


def check(work, repo, compiler=None):
    env = dict(os.environ, KVIST_ROOT=str(ROOT / "src/kvist"), KVIST_CACHE_DIR=str(work / "cache"),
               GIT_NO_LAZY_FETCH="1")

    def git(*args):
        return subprocess.check_output(["git", "-C", repo, *args], env=env)

    paths = git("ls-tree", "-r", "--name-only", VEV, "--", "src/vev", "src/vev_app")
    for name in paths.decode().splitlines():
        if name.endswith((".kvist", ".odin")):
            target = work / name
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_bytes(git("show", f"{VEV}:{name}"))

    benchmark = (ROOT / "benchmarks/data_consumers.kvist").read_text()
    setup = benchmark[benchmark.index("(def contact-schema"):benchmark.index("(defn profile-vev-transaction")]
    boundary = benchmark[benchmark.index("(defstruct Contact-Summary"):benchmark.index("(defn contact-card")]
    entry = (HERE / "main.kvist").read_text()
    marker = ";; The driver inserts the original transaction and typed boundary here."
    (work / "main.kvist").write_text(entry.replace(marker, setup + boundary))
    shutil.copytree(HERE / "reader", work / "reader")
    if not compiler:
        compiler = work / "kvist"
        subprocess.run(["odin", "build", ROOT / "src/cli/kvist", "-warnings-as-errors",
                        "-thread-count:2", f"-out:{compiler}"], cwd=work, env=env, check=True, timeout=180)
    p = subprocess.run([compiler, "run", "main.kvist", "--ownership-audit"], env=env, cwd=work,
                       text=True, capture_output=True, timeout=240)
    if p.returncode or p.stdout.strip() != "at [:contacts 0 :score]: 256 outside u8":
        raise RuntimeError(p.stdout + p.stderr[-3200:])
    warnings = [line for line in p.stderr.splitlines() if "warning[KVO" in line]
    for line in warnings:
        if "src/vev" not in line:
            raise RuntimeError(line)
    print(f"Vev {VEV[:8]} passed, including the original contact boundary ({len(warnings)} upstream warnings).")
    print(p.stdout.strip())


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--vev", type=Path, required=True)
    parser.add_argument("--compiler", type=lambda p: Path(p).resolve())
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="kvist-reader-vev-") as work:
        check(Path(work).resolve(), args.vev.resolve(), args.compiler)
