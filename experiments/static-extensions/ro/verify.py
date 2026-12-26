"""Offline Ro compatibility check. Never launch the Ro client or run its setup scripts."""

import argparse
import base64
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
REVISION = "d786250540e515a730e2e3c2edd0a32917393e6a"
SKILLS = ("ro", "ro-meeting")
# Reviewed policy and presentation fixtures only. No IPC, runtime or alert configuration.
SUITES = """
assigned assignment_notification candidates capacity_health case_access client_health
closed_work company_agent_ready company_refs company delegated_work departments
email_intake email_reply http_capacity infrastructure_health investigation_budget
local_client meeting meetings monitor_notice native_cli_options native_json_ownership
native_presentation notification recurrence review_supervisor self_work service_health
sync_features sync_policy system_health work_list work_notification work_refs work
""".split()


def snapshot(repo, sdk, work):
    if not (sdk / "temporal").is_dir():
        raise FileNotFoundError("Pass --sdk pointing to the local temporal-sdk-odin repository")
    archive = work / "sources.tar"
    with archive.open("wb") as out:
        subprocess.run(["git", "-C", repo, "archive", REVISION, "src", "tests",
                        *(f"skills/{name}/SKILL.md" for name in SKILLS)],
                       env=dict(os.environ, GIT_NO_LAZY_FETCH="1"), stdout=out, check=True)
    subprocess.run(["tar", "-xf", archive, "-C", work], check=True)
    (work / ".deps").mkdir()
    (work / ".deps/temporal-sdk-odin").symlink_to(sdk.resolve(), target_is_directory=True)
    (work / "build").mkdir()
    for name in SKILLS:
        data = (work / f"skills/{name}/SKILL.md").read_bytes()
        (work / f"build/{name}-skill.base64").write_bytes(base64.b64encode(data))
    shutil.copyfile(HERE / "selection.kvist", work / "tests/selection.kvist")
    (work / "probe").mkdir()
    shutil.copyfile(HERE / "selection_main.kvist", work / "probe/main.kvist")


def trial_sources(work):
    # Change only the bodies of the three selected operations.
    path = work / "src/work_list.kvist"
    source = path.read_text()
    start = source.index("    (for [entry input.entries]")
    end = source.index("\n    result))", start)
    path.write_text(source[:start] + """    (set! result.work_ids
      (keep (fn [entry: Entry] -> [id: string, include: bool]
              (return entry.work_id (matches? entry input.filters))) input.entries))""" + source[end:])
    path = work / "src/service_health.kvist"
    source = path.read_text()
    for items, ty, field in [("units", "Unit", "name"), ("hosts", "Host", "id")]:
        start = source.index("  (for [", source.index(f"[{items}: []{ty},"))
        end = source.index("\n", start)
        source = (source[:start] +
                  f"  (let [[item ok] (find (fn [x: {ty}] -> bool (= x.{field} {field})) {items})] item))" +
                  source[end:])
    path.write_text(source)


def check(args, work):
    snapshot(args.repo, args.sdk, work)
    (work / "home").mkdir()
    env = dict(PATH=os.environ["PATH"], HOME=str(work / "home"), TMPDIR=str(work) + os.sep,
               KVIST_ROOT=str(ROOT / "src/kvist"))

    def run(*cmd, **extra):
        p = subprocess.run(cmd, cwd=work, env=dict(env, **extra), capture_output=True, timeout=180)
        if p.returncode:
            raise RuntimeError(f"{cmd} failed\n" + (p.stdout + p.stderr).decode(errors="replace")[-1800:])
        return p

    def text_size(binary):
        # Mach-O segment and file sizes include padding, debug data and
        # sections that contain no executable instructions.
        sections = run("size", "-m", binary).stdout
        match = re.search(rb"Section __text: (\d+)", sections)
        if not match:
            raise RuntimeError("Missing Mach-O __text section")
        return int(match[1])

    def measure_selection(label):
        source = work / "build/selection.odin"
        binary = work / "build/selection"
        run(compiler, "compile", "probe/main.kvist", "-o", source)
        run("odin", "build", source, "-file", "-out:" + str(binary), "-no-threaded-checker")
        if run(binary).stdout.strip() != b"visible 3 true":
            raise RuntimeError(f"{label}: selection result differs")
        size = f", {text_size(binary)} __text bytes" if args.link else ""
        print(f"{label} selection: {source.stat().st_size} Odin bytes{size}")
        return source.read_bytes()

    def compile_cli(label):
        path = work / f"build/{label}.odin"
        p = run(compiler, "compile", "src/native_client/main.kvist", "-o", path)
        if args.link:
            run("odin", "build", path, "-file", "-out:" + str(work / f"build/{label}"),
                "-no-threaded-checker", "-minimum-os-version:15.5",
                "-extra-linker-flags:-framework Security -framework SystemConfiguration -framework IOKit -liconv -lresolv",
                LIBRARY_PATH=str((args.repo / ".deps/ro-link").resolve()))
        size = f", {text_size(work / 'build' / label)} __text bytes" if args.link else ""
        print(f"{label}: {path.stat().st_size} Odin bytes, {p.stderr.count(b'warning[')} warnings{size}")
        return path.read_bytes(), p.stderr

    def test(name, tracked=False):
        flags = ["--track-memory", "--ownership-audit"] if tracked else []
        p = run(compiler, "test", "tests/" + name + ".kvist", *flags)
        match = re.search(rb"Finished (\d+) tests? in ", p.stdout + p.stderr)
        if not match:
            raise RuntimeError(f"Test count missing for {name}")
        return int(match[1])

    # The same top-level read-file macro shape used by the installer.
    probe = work / "embed.kvist"
    for mode in ("default", "experimental"):
        compiler = getattr(args, mode)
        env["KVIST_CACHE_DIR"] = str(work / ("cache-" + mode))
        if compiler is None:
            compiler = work / mode
            run("odin", "build", ROOT / "src/cli/kvist", "-out:" + str(compiler),
                "-define:KVIST_EXPERIMENTAL_EXTENSIONS=" + str(mode == "experimental").lower())
        built = compile_cli(mode), measure_selection(mode)
        if mode == "default":
            reference = built
        elif built != reference:
            raise RuntimeError("Enabling core collections changed the unmodified CLI or its diagnostics")
        for name in SKILLS:
            path = f"skills/{name}/SKILL.md"
            probe.write_text(f'''(package main)
(import fmt "core:fmt")
(defmacro embedded []
  (let [text (read-file "{path}")] `(def Document: string ~text)))
(embedded)
(defn main [] (fmt.print Document))
''')
            if run(compiler, "run", probe).stdout != (work / path).read_bytes():
                raise RuntimeError(f"Embedded bytes differ for {name}")
        suites = ["work_list", "service_health"] if args.quick else SUITES
        count = sum(test(n + "_test") for n in suites)
        print(f"{mode}: {count} upstream tests, {test('selection', True)} tracked selections, both UTF-8 files exact")

    trial_sources(work)
    original, selection = reference
    trial, diagnostics = compile_cli("trial")
    changed = measure_selection("trial")
    if diagnostics != original[1]:
        raise RuntimeError("Trial introduced different client diagnostics")
    if trial == original[0] or changed == selection:
        raise RuntimeError("Expected rewritten selection code")
    print(f"keep/find: client {len(trial)-len(original[0]):+d}, selection {len(changed)-len(selection):+d} Odin bytes")
    count = sum(test(n + "_test") for n in ("work_list", "service_health"))
    print(f"keep/find: {count} upstream tests, {test('selection', True)} tracked selections")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--repo", type=Path, default=Path.home() / "Projects/ro/ro-agent-ops")
    parser.add_argument("--sdk", type=Path, default=Path.home() / "Projects/temporal-sdk-odin")
    parser.add_argument("--default", type=lambda s: Path(s).resolve())
    parser.add_argument("--experimental", type=lambda s: Path(s).resolve())
    parser.add_argument("--link", action="store_true", help="Link using existing macOS native archives")
    parser.add_argument("--quick", action="store_true", help="Limit unchanged suites to selection and health")
    with tempfile.TemporaryDirectory(prefix="kvist-ro-") as tmp:
        check(parser.parse_args(), Path(tmp).resolve())
