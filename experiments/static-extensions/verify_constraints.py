"""Exercise independent protocol parameters and static callback selection."""

import re


def test_constraints(compiler, work, app, run):
    root = app / "constraints"
    main = root / "main.kvist"
    algorithms = root / "algorithms/algorithms.kvist"
    adapter = app / "access/adapter/adapter.kvist"
    output = work / "constraints.odin"
    client = main.read_text()
    library = algorithms.read_text()
    registration = adapter.read_text()

    def check():
        run(compiler, "test", main, "--track-memory", "--ownership-audit", "--generated", output)

    def reject(path, source, message):
        original = path.read_text()
        assert source != original
        try:
            path.write_text(source)
            result = run(compiler, "frontend-check", main, failure=message)
            assert str(path) + ":" in result.stderr, result.stderr
            return result.stderr
        finally:
            path.write_text(original)

    check()
    code = output.read_text()
    for member, first, second in [
        ("invoice_cost", "rows", "amounts"),
        ("invoice_for", "amounts", "rows"),
        ("add_cost", "amounts", "amounts"),
    ]:
        assert re.search(r"combine_first__kvist_mapping_\d+\(\w+\.pricing__" + member +
                         rf", {first}, {second}\)", code)
    assert re.search(r"nth_batch\(xs, 0\), \w+\.coll__nth_fixed\(ys, 0\)", code)
    assert re.search(r"nth_fixed\(xs, 0\), \w+\.adapter__nth_batch\(ys, 0\)", code)
    assert re.search(r"choose_at__kvist_mapping_\d+ :: proc\(.*\) -> \(left: .*Invoice, right: int\)", code)
    assert "coll__nth_data(ys," in code
    for name, prefix in [("since", "[]"), ("forwarded", "[]"), ("since_buffer", "[dynamic]")]:
        assert re.search(name + r"__kvist_mapping_\d+ :: proc\(xs: " +
                         re.escape(prefix) + r"\w+\.billing__Invoice,", code)

    for before, after, message in [
        ("$D $Y", "$C $Y", "protocol variable $C must be introduced once"),
        ("$D $Y", "$D $X", "protocol variable $X must be introduced once"),
        ("$D $Y", "$X $Y", "protocol variable $X must be introduced once"),
        ("$D $Y", "$D $D", "distinct receiver and item"),
        ("$D $Y", "$D $Y $Z", "expected a protocol parameter"),
        ("x: X", "x: $X", "protocol variable $X must be introduced once"),
    ]:
        reject(algorithms, library.replace(before, after, 1), message)
    reject(algorithms, library + """
(defn concrete [xs: []int, ys: []int] -> int 0)
(def ambiguous (overload at-count concrete))
""", "a protocol overload requires one protocol receiver")

    call = "pricing.cost rows amounts"
    for args in ("(adapter.Feed 1) amounts", "rows (adapter.Feed 1)"):
        error = reject(main, client.replace(call, "pricing.cost " + args),
                       "expected Indexed receiver, got Feed")
        line, marker = error.splitlines()[1:3]
        assert marker.index("^") == line.index("(adapter.Feed"), error
    reject(main, client.replace(call, "pricing.cost rows rows"), "accepts (Invoice, Invoice)")

    # The operation still exists, but an external method alone cannot
    # satisfy the second, explicitly constrained parameter.
    target = "(experimental-extend-protocol ops.Indexed domain.Batch [nth nth-batch])"
    try:
        assert target in registration
        adapter.write_text(registration.replace(target, "(experimental-extend ops.nth nth-batch)"))
        result = run(compiler, "frontend-check", main, failure="expected Indexed receiver, got Batch")
        assert "pricing.cost amounts rows" in result.stderr, result.stderr
    finally:
        adapter.write_text(registration)
    check()
    print("Independent protocol receivers, static binary callbacks and managed results passed.")
