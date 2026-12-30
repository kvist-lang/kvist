"""Check standard constructor matching and optionally replay the historical schema comparison."""

import argparse
import json
import os
from pathlib import Path
import runpy
import shutil
import subprocess
import tempfile


HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
verify_reference = runpy.run_path(str(HERE.parent / "verify.py"))["verify"]
TYPED = "-define:KVIST_EXPERIMENTAL_TYPED_MACROS=true"
SCHEMAS = {"standard": HERE.parent, "typed": HERE, "candidate": HERE / "candidate"}


def run(folder, env, *args, error=None, stdin=None):
    r = subprocess.run(args, cwd=folder, env=env, capture_output=True, input=stdin, text=True, timeout=180)
    log = r.stdout + r.stderr
    if error is not None:
        if r.returncode <= 0 or error not in r.stderr:
            raise AssertionError((args, error, log[-1800:]))
        return r.stderr
    if r.returncode or any(s in log for s in ("+++ leak", "[WARN ", "warning[KVO")):
        raise RuntimeError((args, log[-1800:]))
    return r.stdout if args[1] in ("compile", "macroexpand", "repl") else log


def cli_for(mode, work):
    folder = work / mode
    folder.mkdir()
    env = dict(os.environ, KVIST_ROOT=str(folder / "src/kvist"), KVIST_CACHE_DIR=str(folder / "cache"),
               TMPDIR=str(folder) + os.sep, GIT_CEILING_DIRECTORIES=str(work))
    for k in ("KVIST_NO_COMPILE_CACHE", "GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE"):
        env.pop(k, None)
    if mode == "current":
        shutil.copytree(ROOT / "src", folder / "src")
    else:
        # The earlier schema experiment changes the same internals that
        # now host the private planner. Replay it only on its original base.
        archive = subprocess.check_output(["git", "-C", ROOT, "archive",
                                           "859124568350da394ed1fc60164029444974cd68", "src"],
                                          env=dict(env, GIT_NO_LAZY_FETCH="1"))
        subprocess.run(["tar", "-xf", "-"], cwd=folder, input=archive, check=True)
        if mode == "candidate":
            run(folder, env, "git", "apply", HERE / "candidate/inspect.patch")
    cli = folder / "kvist"
    flags = [] if mode in ("standard", "current") else [TYPED]
    run(folder, env, "odin", "build", "src/cli/kvist", "-thread-count:3",
        "-warnings-as-errors", *flags, "-out:" + str(cli))
    return cli, env


def tracked(cli, env, app, expected, cache):
    log = run(app, env, cli, "test", "main.kvist", "--track-memory", "--ownership-audit",
              "--explain-cache")
    for text in (f"cache: {cache}:", f"Finished {expected} test", "Memory tracking is enabled"):
        if text not in log:
            raise AssertionError((text, log[:1200], log[-600:]))


def location(path, token):
    source = path.read_text()
    i = source.index(token)
    return f"{path.name}:{1 + source.count(chr(10), 0, i)}:{i - source.rfind(chr(10), 0, i)}:"


def check_edit(cli, env, app, filename, old, new, message, token, field=None, model_file="model.kvist"):
    # Only one declaration or macro changes. Preserve length and mtime, and
    # compare the package and single-file paths with a cold compilation.
    model = app / model_file
    source = model.read_text()
    stamp = model.stat()
    if source.count(old) != 1 or len(old) != len(new):
        raise AssertionError((old, new))

    def write(s):
        model.write_text(s)
        os.utime(model, ns=(stamp.st_atime_ns, stamp.st_mtime_ns))

    write(source.replace(old, new))
    try:
        expected = location(app / filename, token if cli.parent.name not in ("standard", "typed") else "(event-case")
        for flags in (("test", "main.kvist", "--explain-cache"), ("compile", "main.kvist")):
            for e in (env, dict(env, KVIST_NO_COMPILE_CACHE="1")):
                diagnostic = run(app, e, cli, *flags, error=message)
                if expected not in diagnostic:
                    raise AssertionError((expected, diagnostic))
                if field and location(model, field) + " note: field declared here" not in diagnostic:
                    raise AssertionError(diagnostic)
    finally:
        write(source)


def edited(cli, env, schema):
    mode = cli.parent.name
    app = cli.parent / "edited"
    app.mkdir()
    for p in (HERE / "edited/main.kvist", HERE / "edited/model.kvist",
              HERE.parent / "patterns.kvist", schema):
        shutil.copyfile(p, app / p.name)
    if mode == "standard":
        run(app, env, cli, "compile", "main.kvist", error="unknown Account field :badge")
        return

    tracked(cli, env, app, 1, "miss")
    check_edit(cli, env, app, "main.kvist", "level:", "rankx:", "unknown Badge field :level", ":level")
    check_edit(cli, env, app, "main.kvist", "Guest", "Other", "expected Role pattern", ".Guest", "role:")
    tracked(cli, env, app, 1, "hit")

    shutil.copyfile(HERE / "edited/notes.kvist", app / "notes.kvist")
    if mode == "typed":
        run(app, env, cli, "compile", "main.kvist", error="unknown Event variant :note")
        return
    tracked(cli, env, app, 2, "miss")
    check_edit(cli, env, app, "notes.kvist", "note:", "text:", "unknown Event variant :note", ":note")
    tracked(cli, env, app, 2, "hit")


def imported(cli, env, schema, packaged):
    app = cli.parent / ("packaged" if packaged else "imported")
    shutil.copytree(HERE / "imported", app)
    planner = app / "planner" if packaged else app
    macro = "p.payload-case" if packaged else "payload-case"
    if packaged:
        planner.mkdir()
        for caller in app.glob("*.kvist"):
            source = caller.read_text().replace("(package tests)", '(package tests)\n(import p "./planner")')
            caller.write_text(source.replace("(payload-case ", "(p.payload-case "))
    for p in (HERE.parent / "patterns.kvist", schema):
        source = p.read_text()
        if packaged:
            source = source.replace("(package tests)", "(package planner)")
            source = source.replace("(defmacro- payload-case ", "(defmacro payload-case ")
        (planner / p.name).write_text(source)

    tracked(cli, env, app, 3, "miss")
    code = run(app, env, cli, "compile", "main.kvist")
    call = f"({macro} m.Alias-Reply x (m.Alias-Reply :received (m.Alias-Record :value v)) v _ 0)"
    result = run(app, env, cli, "macroexpand", "main.kvist", call)
    if "m__Alias-Record " not in result or ".value" not in result:
        raise AssertionError(result)
    check_edit(cli, env, app, "main.kvist", "value:", "other:", "field :value", ":value",
               model_file="model/model.kvist")
    check_edit(cli, env, app, "main.kvist", "Critical", "Critikal", "expected m.Alias-Level pattern at .Critical",
               ".Critical", "level:", model_file="model/model.kvist")
    check_edit(cli, env, app, "delivery.kvist", "Urgent", "Prompt", "expected m.Alias-Priority pattern at .Urgent",
               ".Urgent", "priority:", model_file="model/delivery.kvist")
    check_edit(cli, env, app, "jobs.kvist", "Normal Busy", "Normal Idle", "expected Status pattern at .Busy",
               ".Busy", "status:", model_file="jobs.kvist")
    if packaged:
        # Editing the imported private planner must invalidate untouched callers.
        check_edit(cli, env, app, "main.kvist", "(count p) 3", "(count p) 4",
                   "expected a constructor pattern for Local-Reply", "(Local-Reply :received",
                   model_file="planner/patterns.kvist")
    tracked(cli, env, app, 3, "hit")

    if packaged:
        shutil.copyfile(HERE / "packaged/caller.kvist", app / "caller.kvist")
        shutil.copyfile(HERE / "packaged/planner.kvist", planner / "conflicts.kvist")
        tracked(cli, env, app, 4, "miss")
        packaged_repl(cli, env, app)
        for probe, expected in [
            ("(p.expand-cases Task x [])", "private or undefined"),
            ("(p.guessed Task)", "requires a visible type"),
            ("(p.fabricated Task)", "type.member-type expects a declared member"),
            ("(p.payload-case p.Task x _ 0)", "private or undefined"),
        ]:
            run(app, env, cli, "macroexpand", "main.kvist", probe, error=expected)

    # A private union is valid in its own package. A public declaration
    # may mention a private type, but matching must not inspect that type.
    shutil.copyfile(HERE / "inferred/private.kvist", app / "model/private.kvist")
    for ty, error in [
        ("m.Private", "private or undefined"),
        ("m__Private", "requires a visible type"),
        ("m.Alias-Private", "requires a visible type"),
        ("m.Exposed", "member type is private or unavailable"),
        ("m.Wrapped", "member type is private or unavailable"),
    ]:
        probe = f"({macro} {ty} x ({ty} :received _) 1 _ 0)"
        message = run(app, env, cli, "macroexpand", "main.kvist", probe, error=error)
        if ty in ("m.Exposed", "m.Wrapped") and "note: member declared here" not in message:
            raise AssertionError(message)
    (app / "forged.kvist").write_text("""(package tests)
(defmacro- made-up [T: Type] (type.member-type (vector 'field T)))
(defn fake [] (made-up Local-Reply))
""")
    run(app, env, cli, "compile", "main.kvist", error="type.member-type expects a declared member")
    print(f"{app.name} aliases, declaration edits, private names and a fabricated row checked.")
    return code, result


def evaluate(cli, env, app, forms):
    req = "".join(json.dumps(dict(id=str(i), op="eval", source=f)) + "\n"
                  for i, f in enumerate(forms))
    raw = run(app, env, cli, "repl", "main.kvist", "--protocol", "jsonl", stdin=req)
    events = [json.loads(line) for line in raw.splitlines()]
    values = [e["text"].strip() for e in events if e["kind"] == "output"]
    completed = [e for e in events if e["kind"] == "complete"]
    return values, completed, events


def packaged_repl(cli, env, app):
    forms = [
        "(p.payload-case Task (Task :queued (Job .Busy 8)) (Task :queued (Pending :status .Busy :size v)) (* v 2) _ 0)",
        "(p.payload-case Task (Task :queued (Job .Busy 8)) (Task :queued (Pending :status .Stale)) 0 _ 1)",
        "(duration (Task :queued (Job .Busy 7)))",
    ]
    values, completed, events = evaluate(cli, env, app, forms)
    if values != ["16", "7"] or [e["success"] for e in completed] != [True, False, True]:
        raise AssertionError((values, completed))
    error, note = next(e["diagnostics"] for e in events if e["kind"] == "diagnostics" and e["id"] == "1")
    if (error["severity"] != "error" or error["column"] != 1 + forms[1].index(".Stale")
            or error["end_column"] - error["column"] != len(".Stale")
            or "expected Status pattern at .Stale" not in error["message"]):
        raise AssertionError(error)
    origin = f"{Path(note['source_path']).name}:{note['line']}:{note['column']}:"
    if note["severity"] != "note" or origin != location(app / "jobs.kvist", "status:"):
        raise AssertionError(note)


def interactive(cli, env, app):
    forms = ["(classify (Event :retry 7))",
             "(event-case (Event :retry 7) (Event :retry x) (+ x 10) _ 0)",
             "(event-case (Event :retry 7) (Event :bad _) 1 _ 0)",
             "(classify (zero Event))"]
    values, completed, _ = evaluate(cli, env, app, forms)
    if values != ["17", "17", "4"] or [e["success"] for e in completed] != [True, True, False, True]:
        raise AssertionError((values, completed))
    column = forms[2].index(":bad") + 1 if cli.parent.name == "candidate" else 1
    if f":<eval>:1:{column}:" not in completed[2]["message"]:
        raise AssertionError(completed[2])


def inferred(cli, env, schema, packaged):
    app = cli.parent / ("inferred-planner" if packaged else "inferred-local")
    app.mkdir()
    shutil.copytree(HERE / "imported/model", app / "model")
    shutil.copyfile(HERE / "inferred/private.kvist", app / "model/private.kvist")
    shutil.copytree(HERE / "inferred/api", app / "api")
    subject = (HERE / "inferred/subjects.kvist").read_text()
    planner = app
    if packaged:
        planner = app / "planner"
        planner.mkdir()
        subject = subject.replace("(package tests)", '(package tests)\n(import p "./planner")')
        subject = subject.replace("(subject-case ", "(p.subject-case ").replace("(payload-case ", "(p.payload-case ")
    for path in (HERE.parent / "patterns.kvist", schema):
        source = path.read_text()
        if packaged:
            source = source.replace("(package tests)", "(package planner)")
            for name in ("payload-case", "subject-case"):
                source = source.replace(f"(defmacro- {name} ", f"(defmacro {name} ")
        (planner / path.name).write_text(source)

    entry = app / "main.kvist"
    entry.write_text(subject)
    tracked(cli, env, app, 2, "miss")
    code = run(app, env, cli, "compile", "main.kvist")
    body = code.split("visible_only :: proc", 1)[1].split("\n}", 1)[0]
    if "case int:" not in body or "Hidden" in body or "secret" in body:
        raise AssertionError(body)
    macro = "p.subject-case" if packaged else "subject-case"
    for form, error in [
        ("(with-replacement value (MACRO value _ 0))", "type.subject needs a direct parameter"),
        ("(with-fresh (MACRO value _ 0))", "type.subject needs a direct parameter"),
        ("(let [value 1] (MACRO value _ 0))", "type.subject needs a direct parameter"),
        ("(let [value: int 1] (let [a 2] (MACRO value _ 0)))", "type.subject needs a direct parameter"),
        ("(let [a 1] (let [value a] (MACRO value _ 0)))", "type.subject needs a direct parameter"),
        ("(let [local value] (MACRO local _ 0))", "type.subject needs a direct parameter"),
        ("(let [f (fn [value: int] -> int (MACRO value _ 0))] (f 2))", "type.subject needs a direct parameter"),
        ("(loop [value 1] (MACRO value _ 0))", "type.subject needs a direct parameter"),
        ("(MACRO (m.hidden-value) _ 0)", "type.subject needs a direct parameter"),
        ("(MACRO value (m.Exposed :received data) 1 _ 0)", "member type is private or unavailable"),
        ("(MACRO value (m.Exposed :missing _) 1 _ 0)", "unknown m.Exposed variant"),
    ]:
        entry.write_text(subject + "\n(defn bad [value: m.Exposed] -> int " + form.replace("MACRO", macro) + ")\n")
        run(app, env, cli, "compile", "main.kvist", error=error)
    entry.write_text(subject)
    tracked(cli, env, app, 2, "hit")
    print(f"{app.name} inferred a re-exported alias and left a private payload opaque.")


def compare(work):
    results = {}
    for mode, directory in SCHEMAS.items():
        cli, env = cli_for(mode, work)
        schema = directory / "schema.kvist"
        if mode == "candidate":
            selectors = (directory / "selectors.kvist").read_text().removeprefix("(package tests)")
            combined = cli.parent / "schema.kvist"
            combined.write_text(schema.read_text() + selectors)
            schema = combined
        app = cli.parent / "event"
        app.mkdir()
        print(mode, flush=True)
        verify_reference(cli, app, schema, env)
        odin = run(app, env, cli, "compile", "main.kvist")
        call = "(event-case (observed e) (Event :login (Account :active true)) 1 _ 0)"
        expansion = run(app, env, cli, "macroexpand", "main.kvist", call)
        if expansion.count("(observed e)") != 1 or "describe_pattern :: proc" not in odin:
            raise AssertionError(expansion)
        results[mode] = (odin, expansion)
        interactive(cli, env, app)
        # Combining boolean arms must point at the later, unreachable arm.
        overlap = ("(event-case v (Event :login (Account :active true)) 1 "
                   "(Event :login (Account :active false)) 2 (Event :login _) 3 _ 0)")
        diagnostic = run(app, env, cli, "macroexpand", "main.kvist", overlap,
                         error="covered by earlier :login patterns together")
        if mode == "candidate" and f":<eval>:1:{1 + overlap.rindex('(Event :login')}:" not in diagnostic:
            raise AssertionError(diagnostic)
        if mode == "typed":
            run(app, env, cli, "macroexpand", "main.kvist", "(enum-values Event)",
                error="type.variants expects a defenum declaration")
        if mode == "candidate":
            unreachable = ("(event-case v (Event :login (Account :active true)) 1 "
                           "(Event :retry _) 2 (Event :login (Account :active true)) 3 _ 0)")
            diagnostic = run(app, env, cli, "macroexpand", "main.kvist", unreachable, error="unreachable")
            if f":<eval>:1:{1 + unreachable.rindex('(Event :login')}:" not in diagnostic:
                raise AssertionError(diagnostic)
            shutil.copyfile(directory / "second.kvist", app / "second.kvist")
            tracked(cli, env, app, 4, "miss")
            local = imported(cli, env, schema, packaged=False)
            remote = imported(cli, env, schema, packaged=True)
            for packaged in (False, True):
                inferred(cli, env, schema, packaged)
            if local != remote:
                raise AssertionError("Moving the planner changed expansion or generated Odin")
            print("Identical expansion and Odin for the local and imported pattern macro.")
            (app / "probe.kvist").write_text('''(package tests)
(defmacro- fabricated [x: Form] (error-at (symbol "wrong") "bad"))
(defn probe [] -> int (fabricated wrong))''')
            run(app, env, cli, "compile", "main.kvist", error="error-at needs a caller form")
        edited(cli, env, schema)
        print(f"{mode} schema checks passed", flush=True)
    if len(set(results.values())) != 1:
        raise AssertionError("The three implementations disagree on expansion or generated Odin")
    print("Identical Event expansion and generated Odin across all three builds.")


def check_constructors(work, cli, env):
    app = work / "constructors"
    app.mkdir()
    shutil.copyfile(HERE / "constructors/main.kvist", app / "main.kvist")
    shutil.copytree(HERE / "imported/model", app / "model")
    shutil.copyfile(HERE / "inferred/private.kvist", app / "model/private.kvist")
    tracked(cli, env, app, 3, "miss")
    odin = run(app, env, cli, "compile", "main.kvist")
    if odin.count("observed(decision, visits)") != 1 or "__kvist_match_type" in odin or "#partial switch" not in odin:
        raise AssertionError("expected one evaluation and a native type switch")
    check_edit(cli, env, app, "main.kvist", "Urgent", "Latest",
               "expected m.Alias-Priority pattern at .Urgent", ".Urgent", "priority:",
               model_file="model/delivery.kvist")
    for pattern, message, token in [
        ("(Decision :delay n) n", "needs a final _ arm", "(match"),
        ("(Decision :delay n) n (Reply :timed-out n) n _ 0",
         "expected a constructor pattern for Decision", "(Reply"),
        ("(m.Alias-Reply :absent _) 1 _ 0", "unknown m.Alias-Reply variant :absent", ":absent"),
        ("(Decision :delay _) 1 (Decision :delay 2) 2 _ 0", "unreachable arm", "(Decision :delay 2)"),
        ("(m.Exposed :received _) 1 _ 0", "member type is private or unavailable", "(match"),
    ]:
        call = f"(match value {pattern})"
        diagnostic = run(app, env, cli, "macroexpand", "main.kvist", call, error=message)
        if f":<eval>:1:{1 + call.index(token)}:" not in diagnostic or "__kvist_patterns" in diagnostic:
            raise AssertionError(diagnostic)
    # A bare payload could be assigned to a union. Another union could
    # even permit the exact same type switch. Neither is the requested type.
    probe = app / "probe.kvist"
    for ty in ("int", "Other"):
        probe.write_text(f"""(package tests)
(defn bad [value: {ty}] -> int
  (match value (Reply :timed-out n) n _ 0))
""")
        diagnostic = run(app, env, cli, "compile", "main.kvist",
                         error=f"match expects a subject of type Reply, got {ty}")
        if diagnostic.count("probe.kvist:3:") != 1:
            raise AssertionError(diagnostic)
    probe.write_text("""(package tests)
(defn bad [value: Data] -> int
  (match value (kind :unknown _) 1 _ 0))
""")
    run(app, env, cli, "compile", "main.kvist", error="unknown Data kind in match pattern")
    probe.unlink()
    tracked(cli, env, app, 3, "hit")
    print("Constructor match checked actual subject types, captures, ordering, visibility and Data dispatch.")


    # When only Odin can determine the type, the invalid switch must
    # remain uninstantiated. Check both a good and a bad specialization.
    generic = """(package tests)
(defn generic [value: $T] -> int
  (match value (Reply :timed-out n) n _ 0))
(defn apply-generic [] -> int (generic {value}))
"""
    probe.write_text(generic.format(value="(m.Reply :timed-out 4)"))
    run(app, env, cli, "test", "main.kvist", "--track-memory")
    probe.write_text(generic.format(value="(int 4)"))
    diagnostic = run(app, env, cli, "test", "main.kvist", "--track-memory", error="match expects a subject of type Reply")
    if "probe.kvist:3:" not in diagnostic or diagnostic.count("Error:") != 1:
        raise AssertionError(diagnostic)
    print("A mismatched Odin specialization gives one diagnostic at the match.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--compiler", type=Path, help="existing standard Kvist executable")
    parser.add_argument("--library", type=Path, default=ROOT / "src/kvist")
    parser.add_argument("--historical", action="store_true", help="also replay three schemas on 85912456")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="kvist-patterns-") as tmp:
        work = Path(tmp).resolve()
        if args.compiler:
            cli = args.compiler.resolve()
            env = dict(os.environ, KVIST_ROOT=str(args.library.resolve()), KVIST_CACHE_DIR=str(work / "cache"),
                       TMPDIR=str(work))
            env.pop("KVIST_NO_COMPILE_CACHE", None)
        else:
            cli, env = cli_for("current", work)
        check_constructors(work, cli, env)
        if args.historical:
            compare(work)
