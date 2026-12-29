"""Compare the current compiler with a private checked reader implementation."""

import os
from pathlib import Path
import shutil
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]


def compare(work, checked):
    work.mkdir()
    shutil.copytree(ROOT / "src", work / "src")
    env = dict(os.environ, KVIST_ROOT=str(work / "src/kvist"),
               KVIST_CACHE_DIR=str(work / "cache"), GIT_CEILING_DIRECTORIES=str(work.parent))
    for key in ("GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE"):
        env.pop(key, None)

    def run(*args):
        result = subprocess.run(args, cwd=work, env=env, text=True, timeout=180,
                                stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        print(result.stdout, end="", flush=True)
        result.check_returncode()
        if "[WARN " in result.stdout or "+++ leak" in result.stdout:
            raise RuntimeError("unexpected memory tracking warning")

    print(work.name, flush=True)
    if checked:
        run("git", "apply", HERE / "checked.patch")
    cli = work / "kvist"
    run("odin", "build", "src/cli/kvist", "-warnings-as-errors", "-thread-count:2", f"-out:{cli}")
    for file in ("main.kvist", "width/main.kvist"):
        source = (HERE / file).read_text()
        marker = "(def checked? false)"
        if source.count(marker) != 1:
            raise ValueError(f"missing unique reader expectation in {file}")
        target = work / file
        target.parent.mkdir(exist_ok=True)
        target.write_text(source.replace(marker, "(def checked? true)") if checked else source)
    run(cli, "test", "main.kvist", "--track-memory", "--ownership-audit", "--generated", "tests.odin")
    run(HERE.parent / "verify-width.sh", cli, work / "width/main.kvist")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(prefix="kvist-checked-") as temp:
        for name in ("standard", "checked"):
            compare(Path(temp).resolve() / name, name == "checked")
