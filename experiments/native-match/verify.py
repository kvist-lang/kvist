"""Check the private Event macro's diagnostics without running rejected code."""

import argparse
from pathlib import Path
import shutil
import subprocess
import tempfile


HERE = Path(__file__).resolve().parent
CASES = [
    ('(Event :retry 1) 0', 'needs a final _ arm'),
    ('(Event :missing _) 1 _ 2', 'unknown Event variant :missing'),
    ('(Event :login (Account :oops true)) 1 _ 2', 'unknown Account field :oops'),
    ('(Event :login (Account :active true :active false)) 1 _ 2', 'repeated field :active'),
    ('(Event :login (Account :profile (Profile :name x) :active x)) 1 _ 2', 'duplicate capture x'),
    ('(Event :retry "bad") 1 _ 2', 'expected int pattern'),
    ('(Event :login _) 1 (Event :login _) 2 _ 3', 'unreachable arm'),
    ('(Event :login _) 1 (Event :retry _) _ 3', 'expected a result'),
]


def verify(cli, work):
    for path in HERE.glob("*.kvist"):
        shutil.copyfile(path, work / path.name)
    entry = work / "main.kvist"
    subprocess.run([cli, "test", entry, "--track-memory", "--ownership-audit"], check=True)

    def check(source, issue=None):
        (work / "probe.kvist").write_text(source, encoding="utf-8")
        result = subprocess.run([cli, "compile", entry, "-o", work / "check.odin"],
                                text=True, capture_output=True)
        if issue is None:
            result.check_returncode()
        elif not (result.returncode > 0 and issue in result.stderr and "probe.kvist:" in result.stderr):
            raise RuntimeError(f"expected {issue!r} at the call site for {source}\n{result.stderr}")

    for arms, issue in CASES:
        check(f"(package tests)\n(defn probe [v: Event] -> int (event-case v {arms}))\n", issue)
    for body, issue in [('name', 'returned value depends on `storage`'), ('(text.clone name)', None)]:
        check(f'''(package tests)
(import text "core:strings")
(defn probe [] -> string
  (let [storage (text.clone "Ada") :defer event (login .Admin true storage)]
    (event-case event
      (Event :login (Account :profile (Profile :name name))) {body}
      _ "")))''', issue)
    print(f"{len(CASES)} pattern diagnostics and both capture lifetimes checked")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("compiler", type=Path)
    with tempfile.TemporaryDirectory(prefix="kvist-patterns-") as directory:
        verify(parser.parse_args().compiler.resolve(), Path(directory))
