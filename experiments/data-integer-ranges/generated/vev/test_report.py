"""Exercise the warning report without building Kvist or checking out Vev."""

from pathlib import Path
import runpy
import unittest

HERE = Path(__file__).resolve().parent
ownership_report = runpy.run_path(str(HERE / "verify.py"))["ownership_report"]


class ReportTests(unittest.TestCase):
    def test_shared_positions(self):
        transfer = "KVO003/use-after-ownership-transfer"
        uncertain = "KVO008/automatic-cleanup-not-proven"
        log = [
            f"{HERE}/src/vev/a.kvist:5:2: warning[{transfer}]: field x",
            f"src/vev/a.kvist:5:2: warning[{transfer}]: field y",
            f"src/vev/a.kvist:5:2: warning[{uncertain}, conservative]: cleanup",
            f"src/vev_app/b.kvist:5:2: warning[{transfer}, conservative]: field z",
            "    ^",
        ]
        result = ownership_report(HERE, "\n".join(log))
        self.assertEqual(result, ownership_report(HERE, "\n".join(reversed(log))))
        self.assertEqual(result["total"], 4)
        self.assertEqual(result["locations"], 2)
        self.assertEqual(result["conservative"], 2)
        self.assertEqual(result["by_category"][transfer], dict(total=3, conservative=1, locations=2))
        self.assertEqual(result["by_category"][uncertain], dict(total=1, conservative=1, locations=1))
        self.assertEqual(result["warnings"][0]["location"], "src/vev/a.kvist:5:2")

    def test_guard_locations_do_not_collapse_field_diagnostics(self):
        warning = "src/vev/a.kvist:5:2: warning[KVO008/automatic-cleanup-not-proven, conservative]: "
        note = "src/vev/b.kvist:12:9: note: one cleanup path in close requires this condition to be "
        log = [warning + "field x", "    (close m)", "     ^", note + "true",
               warning + "field y", note + "false", warning + "field z"]
        report = ownership_report(HERE, "\n".join(log))
        self.assertEqual((report["total"], report["guarded_fields"], report["guard_locations"]), (3, 2, 1))
        x, y, z = report["warnings"]
        self.assertEqual(x["cleanup_guard"], dict(location="src/vev/b.kvist:12:9", procedure="close", required=True))
        self.assertFalse(y["cleanup_guard"]["required"])
        self.assertNotIn("cleanup_guard", z)
        for prefix in ([], [warning + "field x", "a:1:1: error: invalid"], log[:4]):
            with self.assertRaises(RuntimeError):
                ownership_report(HERE, "\n".join(prefix + [note + "true"]))

    def test_clean(self):
        result = ownership_report(HERE, "")
        self.assertEqual(result["total"], 0)
        self.assertEqual(result["by_category"], {})

    def test_only_upstream(self):
        for name in ("main.kvist", "reader/main.kvist", "src/vev_other/main.kvist",
                     "../src/vev/a.kvist", "src/vev/../../main.kvist"):
            with self.subTest(name=name), self.assertRaises(RuntimeError):
                ownership_report(HERE, f"{name}:1:2: warning[KVO002/unreleased-owned-local]: leak")
        with self.assertRaises(RuntimeError):
            ownership_report(HERE, "src/vev/a.kvist: warning[KVO002]")


if __name__ == "__main__":
    unittest.main()
