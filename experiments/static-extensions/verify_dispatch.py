"""Check the conveyor CLI, tracked file handling and two static receiver types."""

import json
import re


def test_dispatch(compiler, work, app, run):
    root = app / "dispatch"
    generated = work / "dispatch-tests.odin"
    run(compiler, "test", root / "tests/main.kvist", "--track-memory",
        "--ownership-audit", "--generated", generated)
    receivers = re.findall(r"plan__load_bang__kvist_mapping_\d+ :: proc\(parcels: ([^,]+),",
                           generated.read_text())
    assert any(t.startswith("[]") and t.endswith("belt__Parcel") for t in receivers), receivers
    assert any(t.endswith("belt__Belt") for t in receivers), receivers

    main = root / "main.kvist"
    # Belt owns its registrations. A redundant entry import, even if
    # loaded before plan, must produce the same manifest as plan alone.
    original = main.read_text()
    assert '(import belt "belt")' not in original
    main.write_text(original.replace('(package main)', '(package main)\n(import belt "belt")'))
    try:
        control = work / "direct-cli"
        run(compiler, "build", main, "--out", control, "--ownership-audit")
        direct = run(control, root / "sample.edn").stdout
        assert direct == (root / "sample.txt").read_text()
    finally:
        main.write_text(original)
    binary = work / "dispatch-cli"
    sample = root / "sample.edn"
    run(compiler, "build", main, "--out", binary, "--ownership-audit")
    first = run(binary, sample).stdout
    assert first == (root / "sample.txt").read_text()
    next_file = work / "next.edn"
    next_file.write_text(first)
    second = run(binary, next_file).stdout
    expected = first.replace(":status :ready", ":status :sent").replace(
        ":loaded [104 102] :deferred [106 101]", ":loaded [106 101] :deferred []")
    assert second == expected
    next_file.write_text(second)
    assert run(binary, next_file).stdout == second.replace(
        ":loaded [106 101] :deferred [] :kg 12", ":loaded [] :deferred [] :kg 0")

    assert run(binary, failure="Usage:").returncode == 2
    failures = [
        ("{", "unterminated"),
        (sample.read_text().replace(":id 106", ":id 104"), "row 6: duplicate :id"),
        (sample.read_text().replace(":cursor 3", ":cursor 6"), "invalid :cursor"),
        (sample.read_text().replace(":status :hold", ":status :other"), "row 5: invalid :status"),
    ]
    checks = [(sample, 0), (next_file, 0)]
    for i, (doc, message) in enumerate(failures):
        path = work / f"dispatch-error-{i}.edn"
        path.write_text(doc)
        result = run(binary, path, failure=message)
        assert result.returncode == 1 and not result.stdout
        checks.append((path, 1))

    # Run the file reader and writer under the allocator without calling os.exit.
    tracked = root / "tracked.kvist"
    body = main.read_text().split("(defn main []")[0].replace(
        "(package main)", '(package tests)\n(import t "kvist:test")')
    body += "(t.deftest dispatch-files\n" + "".join(
        f"  (t.is (= {status} (run {json.dumps(str(path))})))\n"
        for path, status in checks) + ")\n"
    tracked.write_text(body)
    try:
        run(compiler, "test", tracked, "--track-memory", "--ownership-audit")
    finally:
        tracked.unlink()
    print("Conveyor and slice loading, successive manifests, errors and tracked file handling passed.")
