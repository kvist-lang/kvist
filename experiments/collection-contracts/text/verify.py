"""Compile only. Each unsafe example reads a string after deleting its owner."""

import argparse
import os
from pathlib import Path
import subprocess
import tempfile


CLIENT = """(package main)
(import lib "./lib")
(import strings "core:strings")
(defn main []
  (let [s (strings.clone "abc") v (lib.relay {reader}s "other" true "miss")]
    (delete s)
    (println v)))
"""

READER = """(package lib)
(defn read [a: {binder} b: {ty} hit: bool] -> [v: {ty} ok: bool]
  (return {owner} hit))
(defn relay [{callback}a: {binder} b: {ty} hit: bool other: {ty}] -> {ty}
  (or-else ({call} a b hit) other))
"""

KEYED = """(package lib)
(defstruct Title [id: int])
(defstruct Cost [id: int])
(defn- title [key: Title a: string b: string hit: bool] -> [v: string ok: bool]
  (return {owner} hit))
(defn- cost [key: Cost a: string b: string hit: bool] -> [v: int ok: bool]
  (return key.id hit))
(def field (overload title cost))
(defn relay [a: string b: string hit: bool other: string] -> string
  (or-else (field (Title 0) a b hit) other))
"""

CALLBACK = "$f: (fn [a: string b: string hit: bool] -> [v: string ok: bool]) "


def check(compiler, mode, packages):
    with tempfile.TemporaryDirectory(prefix="kvist-text-") as tmp:
        work = Path(tmp).resolve()
        client, reader = work / "main.kvist", work / "lib/lib.kvist"
        reader.parent.mkdir()
        static = mode == "callback"
        generic = mode == "generic"
        client.write_text(CLIENT.format(reader="lib.read " if static else ""))
        flags = ["--packages"] if packages else []
        env = dict(os.environ, KVIST_CACHE_DIR=str(work / "cache"),
                   KVIST_ROOT=str(Path(__file__).resolve().parents[3] / "src/kvist"))
        env.pop("KVIST_NO_COMPILE_CACHE", None)
        stamp = None
        observed = []
        for owner in "aabba":
            template = KEYED if mode == "keyed" else READER
            reader.write_text(template.format(
                binder="$T" if generic else "string", ty="T" if generic else "string",
                owner=owner, callback=CALLBACK if static else "", call="f" if static else "read"))
            if stamp is None:
                stamp = reader.stat()
            os.utime(reader, ns=(stamp.st_atime_ns, stamp.st_mtime_ns))
            result = subprocess.run(
                [compiler, "compile", client, *flags, "--ownership-audit", "-o", work / "main.odin"],
                cwd=work, env=env, capture_output=True, text=True, timeout=120)
            log = result.stderr + result.stdout
            warnings = [line for line in log.splitlines() if "warning[" in line]
            if result.returncode or any("main.kvist:7:14: warning[KVO005/" not in line for line in warnings):
                raise RuntimeError(log)
            observed.append(len(warnings))
        print(mode, "packages" if packages else "flat", observed)
        return observed


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--compiler", required=True, type=Path)
    parser.add_argument("--require-static", action="store_true", help=argparse.SUPPRESS)
    args = parser.parse_args()
    for mode in ("concrete", "generic", "callback", "keyed"):
        for packages in (False, True):
            observed = check(args.compiler.resolve(), mode, packages)
            if observed == [1, 1, 0, 0, 1]:
                continue
            raise SystemExit(f"{mode} failed to follow the selected owner")
