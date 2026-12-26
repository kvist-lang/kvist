"""Replay historical Ro entry edits against fixed imports. Never start Ro."""

import argparse
import json
import os
from pathlib import Path
from statistics import median
import subprocess
from tempfile import TemporaryDirectory

from verify import ROOT, snapshot

# Consecutive changes of this one file. The last version matches the pinned client.
ENTRY = "src/native_client/main.kvist"
STEPS = {
    "cold": "3ec78264ab12f29e1f46d7c8f2185b9d92569d36",
    "tui-read": "9bc71d47bed7b447e2bbecb91f37a687aabe1e8f",
    "tui-write": "601e64b9dc751323e605e278e6d0c08ac0b0f735",
    "actions": "ca92e667b0cba926e4107a8383ad8c5489de7037",
}


def trial(work, args, root, compiler, check_graph):
    snapshot(args.repo, args.sdk, work)
    env = dict(os.environ, KVIST_ROOT=str(root / "src/kvist"), KVIST_CACHE_DIR=str(work / "cache"),
               TMPDIR=str(work) + os.sep, GIT_NO_LAZY_FETCH="1")
    env.pop("KVIST_NO_COMPILE_CACHE", None)
    timing = work / "times.json"
    pinned = (work / ENTRY).read_bytes()

    def compile_graph(clean=False):
        with TemporaryDirectory(dir=work) as output:
            path = Path(output)
            command = [compiler, "compile", ENTRY, "--packages", "-o", path / "main.odin",
                       "--map", path / "main.map", "--timings-json", timing]
            result = subprocess.run(command, cwd=work, capture_output=True, timeout=180,
                                    env=dict(env, KVIST_NO_COMPILE_CACHE="1") if clean else env)
            if result.returncode:
                raise RuntimeError(result.stderr.decode(errors="replace")[-1600:])
            files = {p.relative_to(path): p.read_bytes() for p in path.rglob("*") if p.is_file()}
            if not files.get(Path("main.odin")) or not files.get(Path("main.map")):
                raise RuntimeError("Missing generated root or source map")
            return files, result.stderr

    for label, revision in [*STEPS.items(), ("embed", None), ("hit", None)]:
        if revision:
            (work / ENTRY).write_bytes(subprocess.check_output(
                ["git", "-C", args.repo, "show", f"{revision}:{ENTRY}"], env=env))
        elif label == "embed":
            if (work / ENTRY).read_bytes() != pinned:
                raise RuntimeError("Entry history no longer ends at the pinned source")
            # Change one byte of an embedded file while keeping its size and mtime.
            path = work / "build/ro-skill.base64"
            stamp = path.stat()
            data = path.read_bytes()
            path.write_bytes((b"A" if data[:1] != b"A" else b"B") + data[1:])
            os.utime(path, ns=(stamp.st_atime_ns, stamp.st_mtime_ns))

        graph = compile_graph()
        report = json.loads(timing.read_text())
        if report["cache_status"] != ("hit" if label == "hit" else "miss"):
            raise RuntimeError(f"Unexpected cache status at {label}")
        if label == "hit" and graph != previous:
            raise RuntimeError("Repeated compile changed output")
        if label == "embed" and graph[0] == previous[0]:
            raise RuntimeError("Stale macro expansion")
        if check_graph and label != "hit" and graph != compile_graph(clean=True):
            raise RuntimeError(f"Cached Odin, maps or diagnostics differ from a clean compile at {label}")
        previous = graph
        yield label, (int(report["imports_reused"]), report["packages_reused"], report["packages_emitted"],
                      report["dependency_discovery_ms"], report["frontend_ms"], report["total_ms"])


def measure(args, folder):
    variants = {"after": ROOT}
    if args.compare:
        variants = {"before": args.compare.resolve(), **variants}
    for label, root in variants.items():
        subprocess.run(["odin", "build", "src/cli/kvist", "-define:KVIST_EXPERIMENTAL_EXTENSIONS=true",
                        "-out:" + str(folder / label)], cwd=root, check=True)
    rows = {}
    for i in range(args.samples):
        for label in (reversed(variants) if i % 2 else variants):
            with TemporaryDirectory(dir=folder) as work:
                for step, row in trial(Path(work), args, variants[label], folder / label, i == 0):
                    rows.setdefault((label, step), []).append(row)
    print("compiler edit imports reused emitted discovery_ms frontend_ms total_ms")
    for (label, step), samples in rows.items():
        imports, reused, emitted, discovery, frontend, total = map(median, zip(*samples))
        print(label, step, f"{imports:g} {reused:g} {emitted:g} {discovery:.2f} {frontend:.2f} {total:.2f}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--repo", type=Path, default=Path.home() / "Projects/ro/ro-agent-ops")
    parser.add_argument("--sdk", type=Path, default=Path.home() / "Projects/temporal-sdk-odin")
    parser.add_argument("--compare", type=Path)
    parser.add_argument("--samples", type=int, default=3)
    args = parser.parse_args()
    if args.samples < 1:
        parser.error("--samples must be positive")
    with TemporaryDirectory(prefix="kvist-ro-edits-") as tmp:
        measure(args, Path(tmp).resolve())
