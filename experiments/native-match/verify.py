"""Compare the private Event macro and native match with the same case reference."""

import argparse
import json
from itertools import product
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
    ('(Event :login _) 1 (Event :retry _) 2', 'needs a final _ arm'),
    ('(Event :retry 1) 1 (Event :retry 2) 2 (Event :retry 1) 3 _ 0', 'covered by an earlier :retry'),
    ('(Event :login (Account :active true)) 1 (Event :retry _) 2 '
     '(Event :login (Account :profile (Profile :role .Member) :active true)) 3 _ 0',
     'covered by an earlier :login'),
    ('(Event :login (Account :active true :profile (Profile :role .Member))) 1 '
     '(Event :login (Account :profile (Profile :role .Member) :active true)) 2 _ 0',
     'covered by an earlier :login'),
    ('(Event :login (Account :active true)) 1 (Event :retry _) 2 '
     '(Event :login (Account :active false)) 3 (Event :login _) 4 _ 0',
     'covered by earlier :login patterns together'),
    ('(Event :login (Account :active true :profile (Profile :role .Admin))) 1 '
     '(Event :login (Account :active false)) 2 '
     '(Event :login (Account :profile (Profile :role .Admin :name n))) 3 _ 0',
     'covered by earlier :login patterns together'),
    ('(Event :login (Account :active true :profile (Profile :verified true))) 1 '
     '(Event :login (Account :active false)) 2 '
     '(Event :login (Account :profile (Profile :verified false))) 3 (Event :login _) 4 _ 0',
     'covered by earlier :login patterns together'),
]


def truth_table(cli, entry, env, head):
    """An independent finite model, including an unknown enum discriminant."""
    flags = ("true", "false")
    roles = (".Admin", ".Member")
    values = list(product(flags, flags, (*roles, "other")))
    patterns = list(product((*flags, None), (*flags, None), (*roles, None)))

    def domain(pattern):
        return {v for v in values if all(p is None or p == x for p, x in zip(pattern, v))}

    def arm(pattern):
        a, b, role = pattern
        fields = f" :active {a}" if a else ""
        profile = (f" :verified {b}" if b else "") + (f" :role {role}" if role else "")
        if profile:
            fields += f" :profile (Profile{profile})"
        return f"(Event :login (Account{fields})) 1"

    prefixes = [
        [("true", None, None), ("false", None, None)],
        [("true", "true", None), ("false", None, None), (None, "false", None)],
        [("true", None, ".Admin"), ("false", None, ".Admin"), (None, "true", ".Member")],
        [(None, None, ".Admin"), (None, None, ".Member")],
    ]
    for prefix in prefixes:
        seen = set().union(*(domain(p) for p in prefix))
        for target in patterns:
            arms = " ".join(map(arm, [*prefix, target]))
            form = f"({head} v {arms} _ 0)"
            r = subprocess.run([cli, "macroexpand", entry, form], env=env,
                               text=True, capture_output=True, timeout=30)
            if domain(target) <= seen:
                if r.returncode <= 0 or "unreachable arm" not in r.stderr:
                    raise AssertionError((form, r.stderr))
            elif r.returncode:
                raise AssertionError((form, r.stderr))
    print(f"{len(prefixes) * len(patterns)} arm decisions agree with all {len(values)} inputs.")


def verify(cli, work, schema=HERE / "schema.kvist", env=None):
    entry = work / "main.kvist"
    head = "event-case" if schema else "match"
    if schema:
        for path in (HERE / "main.kvist", HERE / "patterns.kvist", schema):
            shutil.copyfile(path, work / path.name)
    else:
        # Keep the case implementation and all runtime expectations intact.
        # No planner helpers or handwritten schema are staged in this package.
        source = (HERE / "main.kvist").read_text(encoding="utf-8")
        entry.write_text(source.replace("(event-case ", "(match "), encoding="utf-8")
    subprocess.run([cli, "test", entry, "--track-memory", "--ownership-audit"],
                   check=True, env=env, timeout=180)

    def check(source, issue=None):
        (work / "probe.kvist").write_text(source, encoding="utf-8")
        result = subprocess.run([cli, "compile", entry],
                                text=True, capture_output=True, env=env)
        if issue is None:
            result.check_returncode()
        elif not (result.returncode > 0 and issue in result.stderr and "probe.kvist:" in result.stderr):
            raise RuntimeError(f"expected {issue!r} at the call site for {source}\n{result.stderr}")

    for arms, issue in CASES:
        check(f"(package tests)\n(defn probe [v: Event] -> int ({head} v {arms}))\n", issue)
    for body, issue in [('name', 'returned value depends on `storage`'), ('(text.clone name)', None)]:
        check(f'''(package tests)
(import text "core:strings")
(defn probe [] -> string
  (let [storage (text.clone "Ada") :defer event (login .Admin true storage)]
    ({head} event
      (Event :login (Account :profile (Profile :name name))) {body}
      _ "")))''', issue)
    (work / "probe.kvist").unlink()
    print(f"{len(CASES)} pattern diagnostics and both capture lifetimes checked")
    truth_table(cli, entry, env, head)
    if not schema:
        check_repl(cli, entry, env)


def check_repl(cli, entry, env):
    forms = [
        "(classify (Event :retry 7))",
        "(match (Event :retry 7) (Event :retry x) (+ x 10) _ 0)",
        "(match (Event :retry 7) (Event :bad _) 1 _ 0)",
        "(match (zero Event) (Event :login _) 1 _ 4)",
    ]
    requests = "".join(json.dumps(dict(id=str(i), op="eval", source=text)) + "\n"
                       for i, text in enumerate(forms))
    result = subprocess.run([cli, "repl", entry, "--protocol", "jsonl"], env=env,
                            text=True, input=requests, capture_output=True, timeout=180, check=True)
    events = [json.loads(line) for line in result.stdout.splitlines()]
    values = [e["text"].strip() for e in events if e["kind"] == "output"]
    done = [e for e in events if e["kind"] == "complete"]
    if values != ["17", "17", "4"] or [e["success"] for e in done] != [True, True, False, True]:
        raise AssertionError((values, done))
    column = 1 + forms[2].index(":bad")
    if f":<eval>:1:{column}: unknown Event variant :bad" not in done[2]["message"]:
        raise AssertionError(done[2])
    print("REPL matched a constructor, located the unknown tag and recovered.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("compiler", type=Path)
    cli = parser.parse_args().compiler.resolve()
    for name, schema in (("event-case", HERE / "schema.kvist"), ("match", None)):
        print(name, flush=True)
        with tempfile.TemporaryDirectory(prefix="kvist-patterns-") as directory:
            verify(cli, Path(directory), schema)
