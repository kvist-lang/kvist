"""Exercise pinned Kvist applications, offline and outside their checkouts."""

import argparse
from collections import Counter
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
REVISIONS = {
    "kimen": "c6d41d393d15fcc9f2c58adf1f8dd75b1a6f3ba4",
    "vev": "2dce405cecddb41ad7b87f5dd9276ca31c97fc1e",
}


def snapshot(repos, work, name):
    """Copy source files only. Do not run upstream scripts or copy local configuration."""
    rev = REVISIONS[name]
    repo = repos / name
    dest = work / name

    def git(*args):
        return subprocess.check_output(["git", "-C", repo, *args],
                                       env=dict(os.environ, GIT_NO_LAZY_FETCH="1"))

    paths = ["src"] if name == "kimen" else [
        "src/vev", "src/vev_cli", "deps/cli", "src/vev_tests/managed_ownership_test.kvist"
    ]
    for path in git("ls-tree", "-r", "--name-only", rev, "--", *paths).decode().splitlines():
        if path.endswith((".kvist", ".odin")):
            target = dest / path
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_bytes(git("show", f"{rev}:{path}"))
    return dest


def run(*cmd, cwd, env, status=0):
    p = subprocess.run(cmd, cwd=cwd, env=env, stdin=subprocess.DEVNULL, capture_output=True,
                       text=True, timeout=600)
    if p.returncode != status:
        lines = (p.stdout + p.stderr).splitlines()
        if len(lines) > 80:
            lines = lines[:20] + ["..."] + lines[-60:]
        raise RuntimeError(f"{cmd} returned {p.returncode}, expected {status}\n" + "\n".join(lines))
    return p


def kimen(binary, folder, invoke):
    (folder / "valid.kmap").write_text("env LABEL=const:sample\n")
    (folder / "invalid.kmap").write_text("env BROKEN\n")
    (folder / "duplicate.kmap").write_text("env LABEL=const:sample\nstdin const:a\nstdin const:b\n")
    warning = "duplicate.kmap:3: warning: duplicate stdin mapping\n"
    for flags, status, output, error in [
        (["--map", "valid.kmap", "--strict"], 0, "map ok: valid.kmap\n", ""),
        (["--map", "invalid.kmap"], 1, "", "invalid.kmap:1: invalid env mapping, expected lhs=value\n"),
        (["--map", "duplicate.kmap"], 0, "map ok: duplicate.kmap\n", warning),
        (["--strict", "--map", "duplicate.kmap"], 1, "", warning),
        (["--map", "duplicate.kmap", "--strict"], 1, "", warning),
    ]:
        p = invoke(binary, "map", "lint", *flags, status=status)
        if (p.stdout, p.stderr) != (output, error):
            raise RuntimeError(f"Unexpected lint result for {flags}: {p.stdout!r} {p.stderr!r}")


def vev(binary, invoke):
    """Each call opens the same new SQLite store. Check the persisted query and pull."""
    def command(name, *args):
        return invoke(binary, name, "app.db", *args).stdout.strip()

    tx = command("transact", '[{:db/id 1 :user/name "Ada"}]')
    query = command("query", "[:find ?name :where [?e :user/name ?name]]")
    pull = command("pull", "[:user/name]", "1")
    info = command("info")
    if (":ok true" not in tx or ':rows [{:values ["Ada"] :pulls []}]' not in query
            or pull != '{:user/name "Ada"}' or ":tx-ids [[:vev/entity 4611686018427387904]]" not in info):
        raise RuntimeError(f"Unexpected Vev output\n{tx}\n{query}\n{pull}\n{info}")
    return query, pull, info


def try_serializer(src):
    """Rewrite only the three container cases in the experimental copy."""
    path = src / "vev/edn_text.kvist"
    source = path.read_text()
    start = source.index("    .Vector\n", source.index("(defn value-serializable-text "))
    end = source.index('     (string-owned "nil")))', start)
    if source[start:end].count("(arr.push! owned-parts item-text)") != 3:
        raise RuntimeError("Expected three repeated fragment transfers")
    cases = '''    .Vector (serialize-items "[" (slice value.items) "]")
    .Set (serialize-items "#{" (slice value.items) "}")
    .Map (serialize-items "{" (slice value.items) "}")
'''
    # Keep the line numbers of unrelated diagnostics stable for comparison.
    padding = "\n" * (source[start:end].count("\n") - cases.count("\n"))
    helper = (HERE / "serialize-items.kvist").read_text()
    path.write_text(source[:start] + cases + padding + source[end:] + "\n" + helper)


def check_transaction_expansions(compiler, fixture, work, env, typed=False):
    def head(macro):
        return macro if typed else f"derive {macro} vev.Tx-Data"

    def expand(op, status=0):
        query = f'({head("attribute-check")} inspect "{op}")'
        return run(compiler, "macroexpand", fixture, query, cwd=work, env=env, status=status)

    for op, expected in (
        (":db/add", '(and (= item.op ":db/add") (vev.attr-name-valid? item.a))'),
        (":db/retractEntity", '(= item.op ":db/retractEntity")'),
    ):
        form = expand(op).stdout.strip()
        if form != f"(defn inspect [item: vev.Tx-Data] -> bool {expected})":
            raise RuntimeError(f"unexpected attribute check for {op}: {form}")
    if "unknown Vev transaction operation" not in expand(":db/unknown", 1).stderr:
        raise RuntimeError("missing diagnostic for an unknown transaction operation")

    def fixed(op, attr, status=0):
        query = f'({head("fixed-attribute")} inspect "{op}" "{attr}")'
        return run(compiler, "macroexpand", fixture, query, cwd=work, env=env, status=status)

    form = fixed(":db/add", ":user/name").stdout.strip()
    if form != '(defn inspect [item: vev.Tx-Data] -> bool (and (= item.op ":db/add") (= item.a ":user/name")))':
        raise RuntimeError(f"unexpected fixed attribute check: {form}")
    for attr in ("", ":", "name"):
        if "invalid Vev attribute name" not in fixed(":db/add", attr, 1).stderr:
            raise RuntimeError(f"missing attribute diagnostic for {attr!r}")
    if "does not take an attribute" not in fixed(":db/retractEntity", ":user/name", 1).stderr:
        raise RuntimeError("an operation without an attribute must reject specialization")


def verify(work, args):
    sources = {app: snapshot(args.repos, work, app) for app in args.app or REVISIONS}
    baseline = {}
    transcripts = {}
    env = dict(os.environ, KVIST_ROOT=str(ROOT / "src/kvist"), TMPDIR=str(work) + os.sep)
    env.pop("KVIST_NO_COMPILE_CACHE", None)
    for mode in ("default", "experimental"):
        compiler = getattr(args, mode)
        env["KVIST_CACHE_DIR"] = str(work / ("cache-" + mode))
        if compiler is None:
            compiler = work / mode
            enabled = str(mode == "experimental").lower()
            flags = ["-define:KVIST_EXPERIMENTAL_EXTENSIONS=" + enabled]
            if (args.derive or args.build_call) and mode == "experimental":
                flags.append("-define:KVIST_EXPERIMENTAL_DERIVATION=true")
                if args.build_call:
                    flags.append("-define:KVIST_EXPERIMENTAL_BUILD_CALL=true")
            run("odin", "build", ROOT / "src/cli/kvist", "-out:" + str(compiler),
                *flags, cwd=ROOT, env=env)

        def build(label, action, source, *flags, compare=None):
            p = run(compiler, action, source, "--ownership-audit", *flags, cwd=work, env=env)
            warnings = Counter(line for line in p.stderr.splitlines() if "warning[KVO" in line)
            for warning in warnings:
                if "data_edn.kvist:" in warning and "warning[KVO005/" in warning and "`flat`" in warning:
                    raise RuntimeError(f"Vev transfers its complete relation buffer: {warning}")
            if mode == "default":
                baseline[label] = warnings
            elif label in baseline or compare:
                extra = warnings - baseline[compare or label]
                if extra:
                    raise RuntimeError(f"Additional diagnostics from {label}: {list(extra)[:5]}")
            print(f"{mode} {label} passed ({sum(warnings.values())} ownership warnings)", flush=True)
            return p.stdout + p.stderr

        def test(label, path, count, compare=None):
            log = build(label, "test", path, "--track-memory", compare=compare)
            if f"Finished {count} tests" not in log or "Memory tracking is enabled" not in log:
                raise RuntimeError(f"{label} did not run {count} tracked tests\n{log[-1000:]}")
            return Counter(line for line in log.splitlines() if "warning[KVO" in line)

        def sandbox(name):
            folder = work / (name + "-" + mode)
            folder.mkdir()
            # The applications receive no inherited credentials, user config or command search path.
            clean = {"HOME": str(folder), "TMPDIR": str(folder) + os.sep}
            return folder, lambda *cmd, **kwargs: run(*cmd, cwd=folder, env=clean, **kwargs)

        if "kimen" in sources:
            main = sources["kimen"] / "src/main.kvist"
            folder, invoke = sandbox("lint")
            binary = folder / "kimen"
            build("kimen", "build", main, "--out", binary)
            kimen(binary, folder, invoke)
            if mode == "experimental":
                original = main.read_text()
                start = original.index("(defn arg-flag?")
                end = original.index("(defn arg-value", start)
                main.write_text(original[:start] + (HERE / "arg-flag.kvist").read_text() + "\n" + original[end:])
                graph = folder / "find.odin"
                binary = folder / "kimen-find"
                build("kimen-find", "build", main, "--out", binary, "--generated", graph, compare="kimen")
                if not re.search(r"arg_flag_p :: proc\(.*?__find__kvist_mapping_\d+__kvist_capture_", graph.read_text(), re.S):
                    raise RuntimeError("Expected a specialized find with a captured argument")
                kimen(binary, folder, invoke)

        if "vev" in sources:
            src = sources["vev"] / "src"
            folder, invoke = sandbox("database")
            binary = folder / "vevdb"
            build("vev", "build", src / "vev_cli/main.kvist", "--out", binary)
            transcripts[mode] = vev(binary, invoke)
            if transcripts[mode] != transcripts["default"]:
                raise RuntimeError("Vev query, pull or metadata differed between modes")
            tests = src / "vev_tests"
            test("managed-ownership", tests / "managed_ownership_test.kvist", 12)
            if mode == "experimental":
                fixture = tests / "relations.kvist"
                shutil.copyfile(HERE / fixture.name, fixture)
                test("relations", fixture, 2, compare="managed-ownership")
                if args.derive:
                    shutil.copytree(ROOT / "experiments/derivation/codec", src / "codec")
                    fixture = tests / "derive.kvist"
                    shutil.copyfile(HERE / fixture.name, fixture)
                    test("derivation", fixture, 2, compare="managed-ownership")
                if args.build_call:
                    fixture = tests / "tx-attributes.kvist"
                    shutil.copyfile(HERE / fixture.name, fixture)
                    check_transaction_expansions(compiler, fixture, work, env)
                    test("tx-attributes", fixture, 3, compare="managed-ownership")
                fixture = tests / "serialization.kvist"
                shutil.copyfile(HERE / fixture.name, fixture)
                original = test("serialization", fixture, 2, compare="managed-ownership")
                try_serializer(src)
                mapped = test("mapped-serialization", fixture, 2, compare="managed-ownership")
                if mapped - original or any("edn_text.kvist:" in w and "item_text" in w for w in mapped):
                    raise RuntimeError("Mapped serializer introduced a warning or kept a duplicate transfer")
    print("All application checks passed.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--repos", type=Path, required=True, help="Directory of local Git repositories")
    parser.add_argument("--app", action="append", choices=REVISIONS, help="Run one application only")
    parser.add_argument("--derive", action="store_true", help="Also derive Vev encoders and labels")
    parser.add_argument("--build-call", action="store_true", help="Specialize Vev transaction attribute checks")
    for mode in ("default", "experimental"):
        parser.add_argument("--" + mode, type=lambda p: Path(p).resolve())
    args = parser.parse_args()
    if (args.derive or args.build_call) and args.app and "vev" not in args.app:
        parser.error("--derive and --build-call require Vev")
    with tempfile.TemporaryDirectory(prefix="kvist-applications-") as tmp:
        verify(Path(tmp).resolve(), args)
