"""Check single evaluation and error propagation in a Vev edit macro."""

import subprocess

from verify import SUITE, snapshot


VEV = "36bc6f14402f3a4a38b8868b955761e9721f6ced"
TRIALS = SUITE.parent.parent
KNOWN = "durable/pages/read.kvist:53:43: warning[KVO008/"


def once(text, old, new):
    if text.count(old) != 1:
        raise RuntimeError(f"Unexpected Vev source near {old!r}")
    return text.replace(old, new)


def main():
    with snapshot(VEV, __doc__) as (work, compiler, env):
        macro = work / TRIALS / "report/report.kvist"
        tests = work / TRIALS / "reports/errors.kvist"
        original, cases = macro.read_text(), tests.read_text()
        inline = once(cases, "calls 0 counter (addr calls)", "calls 0")
        inline = once(inline, "(counted owner counter)", "(counted owner (addr calls))")
        outer = once(original, """`(edit (let [~subject ~item]
             (Edit ~subject (v.tx [~subject ~field ~value ~@more]))))""",
                     """`(let [~subject ~item]
       (edit (Edit ~subject (v.tx [~subject ~field ~value ~@more]))))""")
        # Exercise the same caller without transferring an Edit record.
        # The macro produces a fresh array inside the second argument.
        start = outer.index("(defstruct Edit ")
        end = outer.index("(defmacro assoc ", start)
        reader = """(defn edit [subject: raw.Entity tx: []v.Change] -> [after: raw.Entity issue: v.Write-Error]
  (let [[db error] (with subject.db tx)]
    (when (!= error nil) (return subject error))
    (return (raw.entity db subject.id) nil)))

"""
        borrowed = once(outer[:start] + reader + outer[end:],
                        "(edit (Edit ~subject (v.tx [~subject ~field ~value ~@more])))",
                        "(edit ~subject (v.tx [~subject ~field ~value ~@more]))")
        generated = work / "reports.odin"
        for label, definition, consumer in (
            ("Baseline", original, cases),
            ("Address in the argument block", original, inline),
            ("Outer binding with try and destructuring", outer, inline),
            ("Borrow the transaction directly as a slice", borrowed, inline),
            ("Restored baseline", original, cases),
        ):
            macro.write_text(definition)
            tests.write_text(consumer)
            commands = (
                [compiler, "test", TRIALS / "reports/main.kvist", "--ownership-audit",
                 "--track-memory", "--generated", generated],
                ["odin", "test", generated, "-file", "-o:speed", "-warnings-as-errors",
                 "-define:ODIN_TEST_THREADS=1", "-define:ODIN_TEST_TRACK_MEMORY=true",
                 "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true", f"-out:{work / 'reports'}"],
            )
            for command in commands:
                result = subprocess.run(command, cwd=work, env=env, capture_output=True,
                                        text=True, timeout=180)
                log = result.stdout + result.stderr
                if (result.returncode or "Finished 18 tests in " not in log
                        or "All tests were successful" not in log or "Memory tracking is enabled" not in log
                        or any("warning[" in line and KNOWN not in line for line in log.splitlines())
                        or any(marker in log for marker in ("[WARN ", "+++ leak", "+++ bad free"))):
                    raise RuntimeError(f"{label} failed\n{log[:4000]}")
            print(f"{label} passed 18 tracked tests in each build")


if __name__ == "__main__":
    main()
