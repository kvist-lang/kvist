"""Compare generated packages, source maps and diagnostics on local Git snapshots."""

import argparse
import os
from pathlib import Path
import re
import subprocess
import tempfile


ROOT = Path(__file__).resolve().parents[3]
BREV_HTTP = "d9ffff321a6b11ac5f878c3ebecbe5e4d0b9bc7e"
PROJECTS = {
    "kvist-ui": ("d07e728ccbbd8b3a8d5ecf71239c41abc034846d", "examples/counter.kvist"),
    "kvist-http": ("b47b134cf9ad158b78788e42b5e33e7239ed1baa", "examples/http-server.kvist"),
    "statecharts": ("9e82885f0ae4669061aa5505b30db43537e83d19", "kvist-statecharts/examples/door.kvist"),
    "csvproof": ("01202629b259b2bc1be18e5e6c8c82b26d7b555e", "native/bridge/csvproof_bridge.kvist"),
    "eiendom": ("504ac594e9cb7b45e2c77cdad01e9e6fa9e4525e", "scenario.kvist"),
    "saftlint": ("0777b7b38436c8fcd5f1f2f9be449fe16a59b99a", "native/saftlint/main.kvist"),
    "temporal-sdk-odin": ("b081ec75326175c493375f2bfd78d64145e89562", "applications/kvist_hello_workflow/main.kvist"),
    "kraftradar": ("e1e2327cc708307f5e6d8db75529207ba9c5b4bc", "src/kraftradar_native.kvist"),
    "fiskeriradar": ("a664533796ee99bf02b06b8f19ca5a2519715ea1", "src/fiskeriradar_auth.kvist"),
    "mineralradar": ("be0887d6e068c3eaf85db7a9119029d989f64b0a", "src/mineralradar_native.kvist"),
    "varemerkeradar": ("9bcc8d12e7c50a40fe38258e058a287896420edd", "src/varemerkeradar.kvist"),
    "brev": ("e46f06f3eb960c874e6e7b163dafc4fd9a08b64a", "main.kvist"),
}
# Explicit test allowlist. Never start the applications or their normal build scripts.
TESTS = {
    "kvist-ui": {"tests/ui-tests.kvist": 4},
    "kraftradar": {"test/analytics_test.kvist": 3, "test/watch_test.kvist": 1},
    "mineralradar": {"test/auth_service_test.kvist": 31},
    "fiskeriradar": {"test/auth_service_test.kvist": 19},
    "varemerkeradar": {"test/matching_test.kvist": 6},
    "brev": {"tests/people-index-test.kvist": 9},
}


def git(repo, *args, data=None):
    env = dict(os.environ, GIT_NO_LAZY_FETCH="1", GIT_NO_REPLACE_OBJECTS="1")
    return subprocess.check_output(["git", "-C", repo, *args], input=data, env=env)


def snapshot(repos, repo, rev, dest):
    """Read only source files and compile-time assets. Never follow a checked-in link."""
    files = []
    for entry in git(repo, "ls-tree", "-rz", rev).split(b"\0"):
        if not entry:
            continue
        meta, path = entry.decode().split("\t", 1)
        mode, kind, oid = meta.split()
        if Path(path).is_absolute() or ".." in Path(path).parts:
            raise ValueError(f"Unexpected tree path {path}")
        if kind == "commit" and path.startswith("deps/"):
            sub = repo / path
            if not (sub / ".git").exists():
                sub = repos / ("kvist-" + sub.name)
            snapshot(repos, sub, oid, dest / path)
        elif mode in ("100644", "100755") and (
                path.endswith((".kvist", ".odin", ".sql")) or
                path.startswith(("resources/public/", "test/fixtures/dmf/")) or
                path == "test/fixtures/patentstyret_st97_contract.json"):
            files.append((path, oid))

    requests = "".join(oid + "\n" for _, oid in files)
    blobs = git(repo, "cat-file", "--batch", data=requests.encode())
    offset = 0
    for path, oid in files:
        end = blobs.index(b"\n", offset)
        header = blobs[offset:end].decode().split()
        if header[:2] != [oid, "blob"]:
            raise RuntimeError(f"Missing {path} at {repo} {rev}")
        offset = end + 1 + int(header[2])
        target = dest / path
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_bytes(blobs[end + 1:offset])
        offset += 1


def run(env, cwd, *cmd, shadow=False):
    p = subprocess.run(cmd, cwd=cwd, env=env, capture_output=True, text=True, timeout=180)
    log = p.stdout + p.stderr
    if shadow:
        errors = [line for line in log.splitlines() if "Error:" in line]
        if p.returncode and len(errors) == 2 and all(
                "people_index/index.kvist:" in line and "Cannot call a non-procedure: 'count'" in line
                for line in errors):
            return log
    elif not p.returncode:
        return log
    raise RuntimeError(f"Unexpected result from {cmd}\n{log[-4000:]}")


def verify(work, repos, name, compilers):
    project = work / name
    rev, entry = PROJECTS[name]
    snapshot(repos, repos / name, rev, project)
    if name == "brev":
        # Brev's prepare_source_deps.sh pins the unmodified Odin sources here.
        snapshot(repos, repos / "kvist-http", BREV_HTTP, project / "build/vendor/source/kvist-http")

    main = project / entry
    shadow = name == "brev" and rev == "e46f06f3eb960c874e6e7b163dafc4fd9a08b64a"
    baseline = None
    for mode, cli, env in compilers:
        out = work / "graphs" / name / mode
        out.mkdir(parents=True)
        log = run(env, project, cli, "compile", main, "--packages", "--ownership-audit",
                  "-o", out / "main.odin", "--map", out / "main.map")
        graph = {p.relative_to(out): p.read_bytes() for p in out.rglob("*") if p.is_file()}
        # Copied runtime sidecars have no generated map of their own.
        required = {Path("main.odin"), Path("main.map")}
        for code in graph:
            if code.name == "package.odin" and code.parent.name.startswith("kvp_"):
                required.add(Path("main.map.packages") / (code.parent.name + ".map"))
        if not required.issubset(graph):
            raise RuntimeError(f"{mode} did not emit code and source maps for {name}")
        if baseline is None:
            baseline = graph, log
        else:
            old, old_log = baseline
            changed = [str(f) for f in old.keys() | graph.keys() if old.get(f) != graph.get(f)]
            if changed or old_log != log:
                raise RuntimeError(f"{name} changed files {changed}, diagnostics changed {old_log != log}")
        run(env, project, cli, "check", main, shadow=shadow)

    if shadow:
        # This historical pin shadows count with an int parameter. Check the
        # unmodified diagnostic first, then qualify only in this temporary copy.
        index = project / "src/people_index/index.kvist"
        text = index.read_text().replace('(import mmap', '(import core "kvist:core")\n(import mmap')
        index.write_text(text.replace("(count account-name)", "(core.count account-name)"))
        print("brev matched both count shadowing errors, checking with core.count")

    for mode, cli, env in compilers:
        if shadow:
            run(env, project, cli, "check", main)
        if name == "statecharts":
            if run(env, project, cli, "run", main).strip() != "true":
                raise RuntimeError(f"{mode} failed to open the door")
        for path, expected in TESTS.get(name, {}).items():
            result = run(env, project, cli, "test", project / path, "--track-memory", "--ownership-audit")
            if not re.search(rf"Finished {expected} tests? in ", result):
                raise RuntimeError(f"{mode} expected {expected} tests in {name}/{path}\n{result[-1000:]}")
    packages = sum(path.suffix == ".odin" for path in graph)
    print(f"{name} {rev[:8]} matched {packages} Odin files, {log.count('warning[')} warnings, "
          f"{sum(TESTS.get(name, {}).values())} tracked tests per mode")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--repos", type=Path, required=True)
    parser.add_argument("--project", action="append", choices=PROJECTS)
    parser.add_argument("--legacy", type=Path)
    parser.add_argument("--default", type=Path)
    parser.add_argument("--experimental", type=Path)
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="kvist-corpus-") as directory:
        work = Path(directory).resolve()
        compilers = []
        for mode in ("legacy", "default", "experimental"):
            env = dict(os.environ, KVIST_ROOT=str(ROOT / "src/kvist"),
                       KVIST_CACHE_DIR=str(work / ("cache-" + mode)), TMPDIR=str(work) + os.sep)
            env.pop("KVIST_NO_COMPILE_CACHE", None)
            cli = getattr(args, mode)
            if not cli:
                cli = work / mode
                flags = {
                    "legacy": ["-define:KVIST_CORE_COLLECTIONS=false"],
                    "default": [],
                    "experimental": ["-define:KVIST_EXPERIMENTAL_EXTENSIONS=true"],
                }
                run(env, work, "odin", "build", ROOT / "src/cli/kvist", *flags[mode], "-out:" + str(cli))
            compilers.append((mode, cli.resolve(), env))
        for name in dict.fromkeys(args.project or PROJECTS):
            verify(work, args.repos.resolve(), name, compilers)


if __name__ == "__main__":
    main()
