"""Check proposed core names against the declared symbols of tracked Kvist sources."""
import argparse
from pathlib import Path
import subprocess

NAMES = {"identity", "comp", "every-pred", "some-fn", "complement", "juxt",
         "partial", "constantly", "mapcat", "distinct-by"}


def check(compiler, repo):
    def git(*args):
        return subprocess.check_output(["git", *args], cwd=repo, text=True).strip()

    files = git("ls-files", "-z", "--", "*.kvist").rstrip("\0").split("\0")
    version = git("rev-parse", "--short", "HEAD")
    if git("status", "--porcelain", "--", "*.kvist"):
        version += " (working copy)"
    checked = hits = 0
    for file in filter(None, files):
        result = subprocess.run([compiler, "symbols", file], cwd=repo,
                                capture_output=True, text=True, timeout=60)
        if result.returncode:
            raise RuntimeError(f"{repo}/{file}: {result.stderr}")
        rows = result.stdout.splitlines()
        if not rows or not rows[0].startswith("kind\tname\t"):
            raise ValueError(f"unexpected symbols output for {repo}/{file}")
        checked += 1
        for row in rows[1:]:
            kind, name, line, *_ = row.split("\t")
            if name in NAMES:
                print(f"{repo.name}/{file}:{line} {kind} {name}")
                hits += 1
    print(f"{repo.name} {version}: {checked} files, {hits} matching symbols")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--compiler", required=True, type=Path)
    parser.add_argument("repositories", nargs="+", type=Path)
    options = parser.parse_args()
    for repo in options.repositories:
        check(options.compiler.resolve(), repo.resolve())
