"""Check declaration-driven code generation, graph invalidation and a live REPL."""

import argparse
import csv
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile


HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]


def run(*command, stdin=None, error=None):
    result = subprocess.run(command, text=True, input=stdin, capture_output=True, timeout=180)
    log = result.stdout + result.stderr
    if error is None:
        if result.returncode or "warning[KVO" in log:
            raise RuntimeError(f"Failed {command}\n{log}")
    elif not result.returncode or error not in log:
        raise RuntimeError(f"Expected {error!r} from {command}\n{log}")
    return result


def check_tests(cli, work):
    source = work / "tests/main.kvist"
    for status in ("miss", "hit"):
        result = run(cli, "test", source, "--track-memory", "--ownership-audit", "--explain-cache")
        if f"cache: {status}" not in result.stderr or "Finished 4 tests" not in result.stdout + result.stderr:
            raise RuntimeError(result.stdout + result.stderr)

    code, mapping = work / "tests.odin", work / "tests.map"
    run(cli, "compile", source, "-o", code, "--map", mapping, "--ownership-audit")
    output = code.read_text()
    src = source.read_bytes()
    spans = [tuple(map(int, line.split())) for line in mapping.read_text().splitlines()[1:]]

    def procedure(name, prefix):
        match = re.search(rf"^{name} :: (proc\(row: User\) -> Data \{{.*?^\}})", output, re.M | re.S)
        if not match:
            raise RuntimeError(f"Missing {name} in {code}")
        first = output.count("\n", 0, match.start()) + 1
        last = first + match[0].count("\n")
        locations = [(start, end) for a, b, start, end in spans if (a, b) == (first, last)]
        if len(locations) != 1 or not src[slice(*locations[0])].startswith(prefix):
            raise RuntimeError(f"Unexpected mapping for {name} at {first}-{last}: {locations}")
        if name == "user_to_data":
            for a, b, start, end in spans:
                if first <= a <= b <= last and (start, end) != locations[0]:
                    raise RuntimeError(f"Generated {a}-{b} mapped outside the request")
        # Number temporary bindings in order of use within each procedure.
        slots = {}
        return re.sub(r"kvist_thread_\d+", lambda m: str(slots.setdefault(m[0], len(slots))), match[1])

    if procedure("user_to_data", b"(derive codec.to-data User user-to-data)") != procedure(
            "handwritten", b"(defn handwritten"):
        raise RuntimeError("Generated code differs from the handwritten procedure")
    print("Four tracked tests passed cold and warm. Procedure bodies match and source spans point to the caller.")


def check_tools(cli, source):
    request = "(derive codec.to-data m.User user-to-data)"
    line = source.read_text().splitlines().index(request) + 1
    column = request.index("user-to-data") + 1
    lookup = run(cli, "lookup", source, "user-to-data").stdout
    rows = list(csv.DictReader(lookup.splitlines(), delimiter="\t"))
    if len(rows) != 1 or rows[0]["name"] != "user-to-data" or rows[0]["kind"] != "proc" or (
        int(rows[0]["line"]), int(rows[0]["column"]), Path(rows[0]["file"]).resolve()
    ) != (line, column, source.resolve()):
        raise RuntimeError(lookup)
    location = run(cli, "xref", source, "user-to-data").stdout
    if f"main.kvist:{line}:{column}\tproc\tuser-to-data" not in location:
        raise RuntimeError(location)
    form = run(cli, "macroexpand", source, "(derive codec.to-data m.User convert)").stdout.strip()
    if form != "(defn convert [row: m.User] -> Data {:id row.id :name row.name})":
        raise RuntimeError(form)
    print("lookup and xref point to the declared name. macroexpand uses the caller's imported type.")


def check_rejection(cli, work, source, model):
    problem = "to-data cannot encode field name"
    request = "(derive codec.to-data m.User user-to-data)"
    line = source.read_text().splitlines().index(request) + 1
    declaration = model.read_text().splitlines()[1]
    field = "name: []string"
    column = declaration.index(field) + 1
    result = run(cli, "frontend-check", source, error=problem)
    for expected in (f"main.kvist:{line}:1: while expanding macro codec.to-data",
                     f"model.kvist:2:{column}: note: field declared here",
                     f"  {declaration}\n  {' ' * (column - 1)}^"):
        if expected not in result.stderr:
            raise RuntimeError(result.stderr)

    context = work / "diagnostics/main.kvist"
    context.parent.mkdir()
    context.write_text('(package main)\n(import codec "../codec")\n(import m "../model")\n')
    batch = "(defstruct Article [codes: []int])\n(derive codec.to-data Article convert)"
    requests = {"import": request, "batch": batch, "store": "(defstruct Draft [codes: []int])",
                "retained": "(derive codec.to-data Draft convert)"}
    stdin = "".join(json.dumps(dict(id=key, op="eval", source=text, source_path="draft.kvist",
                                   line=20, column=3)) + "\n" for key, text in requests.items())
    result = run(cli, "repl", context, "--protocol", "jsonl", stdin=stdin)
    events = [json.loads(raw) for raw in result.stdout.splitlines()]
    diagnostics = {e["id"]: e["diagnostics"] for e in events if e["kind"] == "diagnostics"}
    for key, origin, row, col, end, request_line, request_col in [
        ("import", str(model.resolve()), 2, column, column + len(field), 20, 3),
        ("batch", "draft.kvist", 20, 23, 35, 21, 1),
        ("retained", "<session>", 1, 19, 31, 20, 3),
    ]:
        primary, note = diagnostics[key]
        if (primary["severity"], primary["source_path"], primary["line"], primary["column"]) != (
                "error", "draft.kvist", request_line, request_col):
            raise RuntimeError(primary)
        path = note["source_path"]
        if key == "import":
            path = str(Path(path).resolve())
        if (note["severity"], path, note["line"], note["column"], note["end_line"],
                note["end_column"]) != ("note", origin, row, col, row, end):
            raise RuntimeError(note)
    print("CLI and REPL errors identify both the request and the field in the model, editor or session.")


def check_edits(cli, work):
    source = work / "app/main.kvist"
    model = work / "model/model.kvist"
    codec = work / "codec/codec.kvist"
    original = '{:id 7 :name "Ada"}\nWrite'
    cmd = [cli, "run", source, "--explain-cache", "--ownership-audit"]

    def verify(status, expected):
        result = run(*cmd)
        if f"cache: {status}" not in result.stderr or result.stdout.strip() != expected:
            raise RuntimeError(f"Expected {status}, {expected!r}\n{result.stdout}{result.stderr}")

    verify("miss", original)
    verify("hit", original)
    check_tools(cli, source)
    for path, old, new, expected in [
        (model, "name:", "nick:", '{:id 7 :nick "Ada"}\nWrite'),
        (model, "Write", "Print", '{:id 7 :name "Ada"}\nPrint'),
        (codec, "(keyword key)", '(keyword (str "api/" key))', '{:api/id 7 :api/name "Ada"}\nWrite'),
        (model, "name: string", "name: []string", None),
        (model, "defstruct User", "defstruct- User", None),
    ]:
        before = path.read_bytes()
        if before.count(old.encode()) != 1:
            raise RuntimeError(f"Expected one {old!r} in {path}")
        stamp = path.stat()
        path.write_bytes(before.replace(old.encode(), new.encode()))
        os.utime(path, ns=(stamp.st_atime_ns, stamp.st_mtime_ns))
        if new == "defstruct- User":
            run(cli, "frontend-check", source, error="source package member is private or undefined: m.User")
            # A clean context lets us test the interactive request itself.
            imports = work / "imports.kvist"
            imports.write_text('(package main)\n(import codec "codec")\n(import m "model")\n')
            run(cli, "macroexpand", imports, "(derive codec.to-data m.User convert)",
                error="source package member is private or undefined: m.User")
            run(cli, "macroexpand", imports, "(derive codec.to-data m__User convert)",
                error="derive requires a visible defstruct or defenum")
        elif expected is None:
            check_rejection(cli, work, source, model)
        else:
            verify("miss", expected)
            verify("hit", expected)
        path.write_bytes(before)
        verify("hit", original)
    print("Imported field, enum and library edits invalidate warm results.")


def check_repl(cli, work, from_file=False):
    context = work / "session.kvist"
    context.write_text('(package main)\n(import codec "codec")\n')
    requests = [
        ("define", "(defstruct Draft [id: i64])"),
        ("derive", "(derive codec.to-data Draft draft-to-data)"),
        ("before", "(count (draft-to-data (Draft 8)))"),
        ("invalid", "(defstruct Draft [id: []int])"),
        ("recover", "(count (draft-to-data (Draft 8)))"),
        ("redefine", "(defstruct Draft [id: i64, active?: bool])"),
        ("after", "(count (draft-to-data (Draft 8 true)))"),
    ]
    if from_file:
        context.write_text(context.read_text() + "".join(form + "\n" for _, form in requests[:2]))
        requests = requests[2:]
    stdin = "".join(json.dumps(dict(id=key, op="eval", source=form)) + "\n" for key, form in requests)
    result = run(cli, "repl", context, "--protocol", "jsonl", stdin=stdin)
    events = [json.loads(line) for line in result.stdout.splitlines()]
    for key, _ in requests:
        responses = [event for event in events if event["id"] == key]
        completed = [event for event in responses if event["kind"] == "complete"]
        if key == "invalid":
            if len(completed) != 1 or completed[0]["success"]:
                raise RuntimeError(f"Expected rejection after a bad edit: {completed}")
            primary, note = next(event["diagnostics"] for event in responses if event["kind"] == "diagnostics")
            if (primary["line"], primary["column"]) != (4 if from_file else 3, 1):
                raise RuntimeError(primary)
            if "(derive codec.to-data Draft draft-to-data)" not in completed[0]["message"]:
                raise RuntimeError(completed[0]["message"])
            if from_file:
                if Path(primary["source_path"]).resolve() != context.resolve():
                    raise RuntimeError(primary)
            elif primary["source_path"] != "<session>":
                raise RuntimeError(primary)
            if (note["line"], note["column"]) != (1, 19) or note.get("source_path"):
                raise RuntimeError(note)
            continue
        if len(completed) != 1 or not completed[0]["success"]:
            raise RuntimeError(f"Failed REPL request {key}: {completed}\n{result.stderr}")
        expected = {"before": "1", "recover": "1", "after": "2"}.get(key)
        output = "".join(event["text"] for event in responses if event["kind"] == "output")
        if expected and output.strip() != expected:
            raise RuntimeError(f"Expected {key} = {expected}, got {output!r}")
    origin = "context file" if from_file else "prompt"
    print(f"Redefining the struct updated the function derived in the {origin}.")


def check(work, compiler):
    for folder in ("app", "codec", "model", "tests"):
        shutil.copytree(HERE / folder, work / folder)
    os.environ.update(KVIST_ROOT=str(ROOT / "src/kvist"), KVIST_CACHE_DIR=str(work / "cache"),
                      TMPDIR=str(work) + os.sep)
    os.environ.pop("KVIST_NO_COMPILE_CACHE", None)
    if not compiler:
        compiler = work / ("kvist.exe" if os.name == "nt" else "kvist")
        run("odin", "build", ROOT / "src/cli/kvist", "-define:KVIST_EXPERIMENTAL_DERIVATION=true",
            "-out:" + str(compiler))
    check_tests(compiler, work)
    check_edits(compiler, work)
    check_repl(compiler, work)
    check_repl(compiler, work, from_file=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--compiler", type=lambda p: Path(p).resolve(), help="prebuilt experimental CLI")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="kvist-derive-") as temp:
        check(Path(temp).resolve(), args.compiler)
