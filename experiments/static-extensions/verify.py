"""Build the experimental compiler and exercise isolated copies of the examples."""

import csv
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import time

from verify_constraints import test_constraints
from verify_dispatch import test_dispatch
from verify_native import compile_graph, test_application_edits, test_generated_calls, test_native_edits

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
COLLECTION = "(def Collection (experimental-protocol map filter reduce map-indexed every?))"


def run(*args, failure=None, env=None):
    p = subprocess.run(args, cwd=ROOT, env=env, text=True, capture_output=True, timeout=90)
    if failure is None:
        if p.returncode:
            raise RuntimeError(p.stdout + p.stderr)
    elif p.returncode == 0 or failure not in p.stderr:
        raise AssertionError(f"expected {failure!r}, got {p.returncode}\n{p.stdout}{p.stderr}")
    return p


def reverse_imports(source):
    lines = source.splitlines(keepends=True)
    imports = [i for i, line in enumerate(lines) if line.startswith("(import ")]
    lines[imports[0]:imports[-1]+1] = reversed([lines[i] for i in imports])
    return "".join(lines)


def test_packages(compiler, work, app):
    main = app / "main.kvist"
    original = main.read_text()
    generated = work / "main.odin"

    def check(**kwargs):
        return run(compiler, "test", main, "--track-memory", "--ownership-audit",
                   "--explain-cache", "--generated", generated, **kwargs)

    assert "cache: miss" in check().stderr
    output = generated.read_text()
    assert re.search(r"same_by_p\(kvp_\w+\.users__user_id,", output)
    assert re.search(r"same_by_p\(kvp_\w+\.customerids__customer_id,", output)
    assert "same_by_p(external_id, a, b)" in output
    assert re.search(r"c := kvp_\w+\.batches__map_batch\(serial, batch\)", output)
    assert "delete(kvist_place^)" in output and "(&c, &kvist_owner_" in output
    assert re.search(r"map_batch\(\(proc\(kvp_\w+\.billing__Invoice\) -> Document\)\(render_invoice\), batch\)", output)
    assert re.search(r"ops__base__map_slice\(\(proc\(int\) -> string\)\(render_number\), numbers\)", output)
    assert re.search(r"\^\[dynamic\]Document, .*delete\(kvist_place\^\).*\(&documents,", output)
    assert re.search(r"kvist_data_release\(kvist_item\).*delete\(kvist_values\).*\(&rows,", output)
    assert "incremented := (proc(" in output and "transformed := (proc(" in output
    assert "batches__filter_batch(pred, xs)" in output
    assert "batches__reduce_batch(step, init, xs)" in output
    assert "batches__indexed_batch(f, xs)" in output
    assert "batches__every_batch_p(pred, xs)" in output
    assert re.search(r"report__numbered__kvist_mapping_\d+\(invoice_label, batch\)", output)
    assert re.search(r"report__numbered__kvist_mapping_\d+ :: proc\(.*billing__Batch\) -> \[dynamic\]Document ", output)
    assert re.search(r"report__numbered__kvist_mapping_\d+ :: proc\(.*items: kvp_shared.Data\) -> kvp_shared.Data ", output)
    assert re.search(r"report__valid_p__kvist_mapping_\d+ :: proc\(.*billing__Batch\) -> bool ", output)
    assert re.search(r"report__matching__kvist_mapping_\d+\(large_invoice_p, batch\)", output)
    assert re.search(r"report__summarize__kvist_mapping_\d+\(digit, 4, numbers\)", output)
    assert re.search(r"report__summarize__kvist_mapping_\d+\(any_large_p, false, numbers\)", output)
    assert re.search(r"report__summarize__kvist_mapping_\d+\(last_item, seed, values\)", output)
    composed = re.findall(r"report__summarize_matching__kvist_mapping_\d+ :: proc\(.*?\n\}", output, re.S)
    assert len(composed) == 3
    assert all("__select__" in body and "__fold__" in body and "(&selected," in body for body in composed)
    assert sum("delete(kvist_place^)" in body for body in composed) == 2
    assert sum("kvist_data_release(kvist_place^)" in body for body in composed) == 1
    assert re.search(r"report__rows__kvist_mapping_\d+\(render_invoice, batch\)", output)
    assert re.search(r"\^\[dynamic\]Document, .*delete\(kvist_place\^\).*\(&forwarded,", output)
    assert re.search(r"report__rows__kvist_mapping_\d+\(render_number, xs\)", output)
    assert re.search(r"report__rows__kvist_mapping_\d+\(kvp_\w+\.report__next_id, xs\)", output)
    assert re.search(r"__project__kvist_mapping_\d+ :: proc\(\$f: proc\(x: int\) -> string, xs: \[\]int\)", output)
    assert "batches__map_batch(f, xs)" in output
    assert re.search(r"delete\(kvist_place\^\).*\(&ys, .*\n +return len\(ys\)", output)
    assert re.search(r"kvist_data_release\(kvist_place\^\).*\(&ys, .*\n +return kvp_shared.kvist_data_count\(ys\)", output)
    # The typed parameter and the overload group bind T and U in different orders.
    signatures = re.findall(r"__project__kvist_mapping_\d+ :: (proc\(.*)", output)
    assert len(signatures) == len(set(signatures)) == 6, signatures
    assert re.search(r"report__rows__kvist_mapping_\d+ :: proc\(.*items: kvp_shared.Data\) -> kvp_shared.Data ", output)
    assert re.search(r"report__rows__kvist_mapping_\d+ :: proc\(.*billing__Batch\) -> \[dynamic\]kvp_shared.Data ", output)
    packages = [file.read_text() for file in (work / "main.odin.packages").glob("*/package.odin")]
    erased = ("Mapped(", "Filtered(", "Indexed(", "experimental_result", "experimental_operation",
              "experimental_protocol", "ops__Collection")
    assert all(word not in src for src in [output, *packages] for word in erased)
    algorithms = [src for src in packages if "same_by_p :: proc" in src]
    assert len(algorithms) == 1 and "$get_id: proc(" in algorithms[0]
    assert "users__user_id" not in algorithms[0]
    assert re.search(r"contains_entity_p\(people, next_user\(\), kvp_\w+\.users__user_id\)", output)
    outer, = [src for src in packages if "contains_entity_p :: proc" in src]
    inner, = [src for src in packages if "pairs__matches_p :: proc" in src]
    for src in (outer, inner):
        assert "$kvist_impl_0: $" in src and "kvist_impl_1" not in src
        assert "users__user_id" not in src and "customerids__customer_id" not in src
    assert "pairs__matches_p(x, target, kvist_impl_0)" in outer
    assert "same_by_p(kvist_impl_0," in inner
    assert any(re.search(r"ops__base__map_data :: proc.*\n +return .*data__ops__map\(f, xs\)", src)
               for src in packages)
    assert "cache: hit" in check().stderr
    assert generated.read_text() == output

    # Grouping valid operations should contribute no runtime code.
    def emitted_sources():
        files = [generated, *(work / "main.odin.packages").glob("*/package.odin")]
        return {file.relative_to(work): file.read_bytes() for file in files}

    grouped = emitted_sources()
    ops = app / "operations/ops.kvist"
    declarations = ops.read_text()
    assert COLLECTION in declarations
    try:
        ops.write_text(declarations.replace(COLLECTION, ""))
        check()
        assert emitted_sources() == grouped
    finally:
        ops.write_text(declarations)
    print(f"Grouping the operations left all {len(grouped)} generated Odin files identical.")
    main.write_text(reverse_imports(original))
    check()
    print("Cold, warm, reversed imports and tracked calls passed.")

    # A transitive import introduces the same declarations but no registration.
    missing = original.replace('(import invoices "invoiceids")\n', '')
    for source in [missing, reverse_imports(missing)]:
        main.write_text(source)
        check(failure="no implementation of entity-id for Invoice")
    other = app / "otherids"
    other.mkdir()
    adapter = (app / "invoiceids/adapter.kvist").read_text()
    (other / "adapter.kvist").write_text(adapter.replace("package invoiceids", "package otherids"))
    conflict = original.replace('(import invoices', '(import alt "otherids")\n(import invoices')
    errors = []
    for source in [conflict, reverse_imports(conflict)]:
        main.write_text(source)
        result = check(failure="conflicting implementations of entity-id for Invoice")
        assert "invoiceids/adapter.kvist:" in result.stderr and "otherids/adapter.kvist:" in result.stderr
        errors.append(result.stderr.split("conflicting implementations", 1)[1].splitlines()[0])
    assert errors[0] == errors[1]

    bridge = app / "bridge"
    bridge.mkdir()
    (bridge / "bridge.kvist").write_text('(package bridge)\n(import indirect "../invoiceids")\n')
    indirect = missing.replace('(import orders', '(import bridge "bridge")\n(import orders')
    main.write_text(indirect)
    check(failure="no implementation of entity-id for Invoice")
    main.write_text(indirect.replace('(import orders', '(import invoices "invoiceids")\n(import orders'))
    check()
    main.write_text(original)
    check()
    print("Missing, conflicting, transitive and restored adapters passed.")


def test_mapping(compiler, work, app):
    main = app / "main.kvist"
    source = main.read_text()
    # Neither the callback group nor the import list has a preferred order.
    reordered = source.replace("(overload render-invoice render-number wrap)",
                               "(overload wrap render-number render-invoice)")
    reordered = reordered.replace("(overload digit invoice-digit any-large? tally)",
                                  "(overload tally any-large? invoice-digit digit)")
    main.write_text(reverse_imports(reordered))
    run(compiler, "test", main, "--track-memory", "--ownership-audit")
    generated = work / "invalid-map.odin"
    cases = [
        ("(map serial 7)", "no implementation of map for int"),
        ("(map serial batch)", "no implementation of map for Batch"),
        ("(map wrong batch)", "no overload of wrong accepts Invoice"),
        ("(map conflict batch)", "ambiguous callback conflict for Invoice"),
        ("(map .missing batch)", "could not find field .missing"),
        ("(map invalid values)", "callback invalid must return Data, got int"),
        ("(report.ids batch)", "no implementation of map for Batch"),
        ("(report.rows wrong batch)", "no overload of wrong accepts Invoice"),
        ("(report.rows conflict batch)", "ambiguous callback conflict for Invoice"),
        ("(report.ids 7)", "no implementation of map for int"),
        ("(report.rows data-size values)", "callback must return Data for Data, got int"),
        ("(filter .serial batch)", "callback .serial must return bool, got int"),
        ("(report.matching label batch)", "no implementation of filter for Batch"),
        ("(report.summarize label 0 batch)", "no implementation of reduce for Batch"),
        ("(report.matching serial batch)", "callback must return bool for Batch, got int"),
        ("(report.matching wrong batch)", "no overload of wrong accepts Invoice"),
        ("(report.matching serial 42)", "no implementation of filter for int"),
        ("(reduce bad-step 0 batch)", "callback bad-step must return int, got bool"),
        ("(report.summarize bad-step false batch)", "no overload of bad-step accepts (bool, Invoice)"),
        ("(report.summarize bad-invoice 0 batch)", "callback must return int for Batch, got bool"),
        ("(report.summarize .serial 0 batch)", "field selector requires a unary callback"),
        ("(report.summarize bad-step 0 batch)", "callback bad-step must return int, got bool"),
        ("(report.numbered wrong batch)", "no overload of wrong accepts (int, Invoice)"),
        ("(report.numbered bad-step batch)", "no implementation of map-indexed for Batch"),
        ("(report.valid? serial batch)", "callback must return bool for Batch, got int"),
        ("(reduce bad-step 0 42)", "no implementation of reduce for int"),
    ]
    for call, message in cases:
        fixture = """(package main)
(import "operations" :refer [map filter reduce])
(import billing "billing")
(import batches "invoicemap")
(import report "report")
(defn serial [x: billing.Invoice] -> int x.serial)
(defn label [x: billing.Invoice] -> string "invoice")
(defn int-id [x: int] -> int x)
(defn text-id [x: string] -> string x)
(defn data-size [x: Data] -> int 0)
(defn bad-invoice [acc: int, x: billing.Invoice] -> bool false)
(defn bad-data [acc: int, x: Data] -> bool false)
(def bad-step (overload bad-invoice bad-data))
(def invalid (overload int-id data-size))
(def wrong (overload int-id text-id))
"""
        if "conflict" in call:
            fixture += "(def conflict (overload serial label))\n"
        if message.startswith("no implementation of ") and message.endswith(" for Batch"):
            fixture = fixture.replace('(import batches "invoicemap")\n', '')
        fixture += "(defn main []\n  (let [batch (billing.Batch ([]billing.Invoice []))\n        values: Data [1]\n"
        line = fixture.count("\n") + 1
        fixture += f"        result {call}] (println (count result))))\n"
        main.write_text(fixture)
        result = run(compiler, "build", main, "--out", work / "invalid-map",
                     "--generated", generated, failure=message)
        assert f"main.kvist:{line}:" in result.stderr and not generated.exists(), result.stderr
    # A generic wrapper forwards this callback twice. The selected adapter
    # still has to prove it uses the captured argument without saving it.
    adapter = app / "invoicemap/adapter.kvist"
    original = adapter.read_text()
    main.write_text("""(package main)
(import billing "billing")
(import batches "invoicemap")
(import report "report")
(defn main []
  (let [batch (billing.Batch ([]billing.Invoice [(billing.Invoice 4)]))
        offset 3
        ys (report.rows (fn [x: billing.Invoice] -> int (+ offset x.serial)) batch)]
    (println ys[0])))
""")
    try:
        assert run(compiler, "run", main).stdout.strip() == "7"
        adapter.write_text(original.replace("(arr.map f batch.invoices)",
                                            "(let [saved f] (arr.map saved batch.invoices))"))
        run(compiler, "run", main, failure="callback parameter f may escape")
    finally:
        adapter.write_text(original)
    print("Eager collection operations, transforms, callback order, ownership and source errors passed.")


def test_renamed_operations(compiler, work, app):
    # Only the single-argument transform syntax depends on the name.
    ops = app / "operations/ops.kvist"
    leaf = app / "projection/projection.kvist"
    adapter = app / "invoicemap/adapter.kvist"
    originals = {path: path.read_text() for path in (ops, leaf, adapter)}
    main = app / "main.kvist"
    main.write_text("""(package tests)
(import t "kvist:test")
(import billing "billing")
(import batches "invoicemap")
(import report "report")
(defn keep? [x: billing.Invoice] -> bool (> x.serial 2))
(defn add [acc: int, x: billing.Invoice] -> int (+ acc x.serial))
(t.deftest renamed
  (let [batch (billing.Batch ([]billing.Invoice [(billing.Invoice 1) (billing.Invoice 3)]))
        selected (report.matching keep? batch)]
    (t.is (= selected[0].serial 3))
    (t.is (= (report.summarize add 4 batch) 8))))
""")
    try:
        ops.write_text(originals[ops].replace("(def filter", "(def choose")
                                     .replace("(def reduce", "(def combine")
                                     .replace("map filter reduce map-indexed", "map choose combine map-indexed")
                                     .replace("base.filter-slice base.filter-data", "base.filter-data base.filter-slice")
                                     .replace("base.reduce-slice base.reduce-data", "base.reduce-data base.reduce-slice"))
        leaf.write_text(originals[leaf].replace("filter", "choose").replace("reduce", "combine"))
        adapter.write_text(originals[adapter].replace("ops.filter", "ops.choose")
                                             .replace("ops.reduce", "ops.combine"))
        run(compiler, "test", main, "--track-memory", "--ownership-audit")
    finally:
        for path, source in originals.items():
            path.write_text(source)
    print("Renamed operations with reversed members passed.")


def test_operation_contracts(compiler, work, app):
    ops = app / "operations/ops.kvist"
    adapter = app / "invoicemap/adapter.kvist"
    main = app / "main.kvist"
    source = """(package tests)
(import t "kvist:test")
(import report "report")
(import batches "invoicemap")
(t.deftest check (t.is true))
"""
    # Even unused declarations and implementations must be checked.
    generated = work / "invalid-operation.odin"
    for path, before, after, diagnostic, origin in [
        (ops, "(result C Out)", "(result C Item)", "operation result must name", "operations/ops.kvist"),
        (ops, "(result C)", "(result C Out)", "operation result must name", "operations/ops.kvist"),
        (ops, "init: Acc", "init: int", "missing operation argument", "operations/ops.kvist"),
        (ops, "$Item] -> $Out", "$Item] -> $Item", "duplicate operation type", "operations/ops.kvist"),
        (ops, "base.filter-data", "base.filter-slice", "overlapping operation receivers", "overloadops/ops.kvist"),
        (ops, "base.reduce-data", "base.filter-data", "expected matching arity", "overloadops/ops.kvist"),
        (ops, "indexed-slice indexed-data", "indexed-slice missing", "unknown operation member", "operations/ops.kvist"),
        (adapter, "i: int", "i: bool", "callback input 1 must be int", "invoicemap/adapter.kvist"),
        (adapter, "-> bool\n  (arr.every?", "-> int\n  (arr.every?", "operation must return bool", "invoicemap/adapter.kvist"),
        (adapter, "-> A), init: A", "-> bool), init: A", "callback must return A", "invoicemap/adapter.kvist"),
        (adapter, "init: A", "init: int", "argument 2 must be A", "invoicemap/adapter.kvist"),
    ]:
        original = path.read_text()
        main.write_text(source if path == adapter else source.replace('(import batches "invoicemap")', ''))
        assert before in original
        try:
            path.write_text(original.replace(before, after, 1))
            p = run(compiler, "test", main, "--generated", generated, failure=diagnostic)
            assert origin + ":" in p.stderr and not generated.exists(), p.stderr
        finally:
            path.write_text(original)
    # Plain overloads with the old map shape must stay plain.
    original = ops.read_text()
    try:
        ordinary = re.sub(r"\(experimental-operation .*?\n    (\(overload base\.map-slice base\.map-data\))\)",
                          r"\1", original, count=1)
        assert ordinary != original
        ops.write_text(ordinary)
        run(compiler, "test", main, failure="protocol Collection requires a declared operation, got map")
        ops.write_text(ordinary.replace("experimental-protocol map filter", "experimental-protocol filter"))
        run(compiler, "test", main, failure="expected an operation with an associated result")
    finally:
        ops.write_text(original)
    print("Operation signatures, adapter diagnostics and plain overload isolation passed.")


def test_protocols(compiler, work, app):
    ops = app / "operations/ops.kvist"
    adapter = app / "invoicemap/adapter.kvist"
    main = app / "main.kvist"
    original, complete = ops.read_text(), adapter.read_text()
    declaration = COLLECTION
    assert declaration in original
    # No operation is called. Even an unused partial implementation fails.
    client = """(package tests)
(import t "kvist:test")
(import ops "operations")
(import batches "invoicemap")
(t.deftest unrelated (t.is true))
"""
    invalid = work / "invalid-protocol.odin"

    def reject(message, location):
        p = run(compiler, "test", main, "--generated", invalid, failure=message)
        assert location + ":" in p.stderr and not invalid.exists(), p.stderr

    def check():
        run(compiler, "test", main, "--track-memory", "--ownership-audit")

    main.write_text(client)
    try:
        check()
        for spec, message in [
            ("", "expects one or more operations"),
            ("map map", "duplicate operation map in protocol Collection"),
            ("map missing", "requires a declared operation, got missing"),
            ("map indexed-slice", "requires a declared operation"),
            ("map 7", "expected an operation name"),
        ]:
            ops.write_text(original.replace(declaration, f"(def Collection (experimental-protocol {spec}))"))
            reject(message, "operations/ops.kvist")
        ops.write_text(original + "\n" + declaration + "\n")
        reject("duplicate top-level declaration in package: Collection", "operations/ops.kvist")
        # The receiver set comes from every operation, including the last.
        ops.write_text(original)
        only_last = re.sub(r"^\(experimental-extend ops\.(?!every\?).*\n", "", complete, flags=re.M)
        adapter.write_text(only_last)
        reject("incomplete protocol Collection for Batch: missing map, filter, reduce, map-indexed",
               "invoicemap/adapter.kvist")
        partial = complete.replace("(experimental-extend ops.reduce reduce-batch)", "")
        adapter.write_text(partial)
        for source in (client, reverse_imports(client)):
            main.write_text(source)
            reject("incomplete protocol Collection for Batch: missing reduce", "invoicemap/adapter.kvist")
        # Edit only the protocol, keeping all members and registrations unchanged.
        smaller = declaration.replace(" filter reduce ", " filter ")
        ops.write_text(original.replace(declaration, smaller))
        check()
        ops.write_text(original)
        reject("incomplete protocol Collection for Batch: missing reduce", "invoicemap/adapter.kvist")
        # A transitive import loads declarations without opting into the adapter.
        via = app / "protocolbridge"
        via.mkdir()
        (via / "bridge.kvist").write_text('(package protocolbridge)\n(import batches "../invoicemap")\n')
        main.write_text(client.replace('(import batches "invoicemap")', '(import via "protocolbridge")'))
        check()
        main.write_text(client)
        wrong = complete.replace("invoice: domain.Invoice] -> bool", "invoice: int] -> bool", 1)
        adapter.write_text(wrong)
        reject("protocol Collection for Batch has inconsistent item types: map uses Invoice, filter uses int",
               "invoicemap/adapter.kvist")
        # Distinct types with the same short name must not unify.
        other = complete.replace("(defn map-batch", "(defstruct Invoice [serial: int])\n(defn map-batch")
        adapter.write_text(other.replace("invoice: domain.Invoice] -> bool", "invoice: Invoice] -> bool", 1))
        reject("protocol Collection for Batch has inconsistent item types", "invoicemap/adapter.kvist")
        # Aliases of the same declared type and renamed generic binders agree.
        alias = complete.replace("(defn map-batch", "(def Line domain.Invoice)\n(defn map-batch")
        adapter.write_text(alias.replace("invoice: domain.Invoice] -> bool", "invoice: Line] -> bool", 1))
        ops.write_text(original.replace("x: $T] -> bool), xs: []T", "x: $Value] -> bool), xs: []Value"))
        check()
        adapter.write_text(complete)
        # Built-in members participate too. Drop a slice or Data member.
        for keep, missing in [("every-data?", "[]"), ("every-slice?", "Data")]:
            ops.write_text(original.replace("every-slice? every-data?", keep))
            reject(f"incomplete protocol Collection for {missing}: missing every?", "overloadops/ops.kvist")
        # A separate package may refer to the operations. Two protocols may
        # overlap, and operations outside either protocol are independent.
        ops.write_text(original.replace(declaration, ""))
        main.write_text(client.replace('(import ops "operations")',
                                      '(import "operations" :as ops :refer [map filter])') +
                        "(def Pair (experimental-protocol map filter))\n"
                        "(def Views (experimental-protocol filter ops.map-indexed))\n")
        adapter.write_text(partial)
        check()
        adapter.write_text(wrong)
        reject("protocol Pair for Batch has inconsistent item types", "invoicemap/adapter.kvist")
    finally:
        ops.write_text(original)
        adapter.write_text(complete)
        main.write_text(client)
    check()
    print("Protocol completeness, shared items, aliases, imports and declaration edits passed.")


def test_new_operation(compiler, app):
    # Introduce a new library after building the compiler. Neither member
    # takes Data or a slice. The wrapper changes argument order.
    library = app / "inspection"
    library.mkdir()
    (library / "ops.kvist").write_text("""(package inspection)
(import billing "../billing")
(defstruct Packet [code: int])

(defn inspect-packet [test: (fn [i: int, limit: $L, x: int] -> bool), limit: L, p: Packet] -> int
  (if (test 0 limit p.code) 1 0))
(defn alternate-packet [test: (fn [i: int, limit: $L, x: int] -> bool), limit: L, p: Packet] -> int
  (if (test 0 limit p.code) 0 1))
(defn inspect-batch [test: (fn [i: int, limit: $N, x: billing.Invoice] -> bool), limit: N, b: billing.Batch] -> int
  (let [hits 0]
    (for [x i b.invoices]
      (if (test i limit x) (inc! hits)))
    hits))

(def inspect
  (experimental-operation [test: (fn [i: int, limit: $Bound, x: $Item] -> bool), limit: Bound, xs: $C] -> int
    (overload inspect-packet inspect-batch)))

(defn count-hits [items: $Items, $test: (fn [i: int, limit: $K, x: $T] -> bool), limit: K] -> int
  (inspect test limit items))
""")
    main = app / "main.kvist"
    main.write_text("""(package tests)
(import t "kvist:test")
(import billing "billing")
(import audit "inspection")
(defn over-code [i: int, limit: int, x: int] -> bool (> x limit))
(defn over-invoice [i: int, limit: int, x: billing.Invoice] -> bool (> (+ i x.serial) limit))
(defn enabled [i: int, limit: bool, x: billing.Invoice] -> bool limit)
(def check (overload over-code over-invoice enabled))
(t.deftest third-party-operation
  (let [batch (billing.Batch ([]billing.Invoice [(billing.Invoice 3) (billing.Invoice 3)]))
        packet (audit.Packet 7)]
    (t.is (= (audit.inspect check 3 batch) 1))
    (t.is (= (audit.count-hits batch check 3) 1))
    (t.is (= (audit.count-hits batch check true) 2))
    (t.is (= (audit.count-hits packet check 8) 0))))
""")
    run(compiler, "test", main, "--track-memory", "--ownership-audit")
    # Both procedures are present throughout. Change only the member
    # selected in the declaration. A cached caller must follow the edit.
    main.write_text("""(package main)
(import audit "inspection")
(defn above [i: int, limit: int, x: int] -> bool (> x limit))
(defn main [] (println (audit.count-hits (audit.Packet 7) above 8)))
""")
    path = library / "ops.kvist"
    original = path.read_text()
    alternate = original.replace("(overload inspect-packet", "(overload alternate-packet")
    for source, expected in [(original, "0"), (alternate, "1"), (original, "0")]:
        path.write_text(source)
        assert run(compiler, "run", main).stdout.strip() == expected
    print("Named receivers, a ternary callback, reordered arguments and operation cache edits passed.")


def test_associated_results(compiler, work, app):
    # Keep both the caller and callback unchanged. Only the registered
    # implementation changes from an array of Data to one Data vector.
    client = app / "resultclient"
    client.mkdir()
    (client / "client.kvist").write_text("""(package resultclient)
(import report "../report")
(import billing "../billing")
(defn row [x: billing.Invoice] -> Data {:id x.serial})
(defn measure [] -> int
  (let [batch (billing.Batch ([]billing.Invoice [(billing.Invoice 8) (billing.Invoice 9)]))
        result (report.rows row batch)]
    (count result)))
""")
    main = app / "main.kvist"
    main.write_text("""(package tests)
(import t "kvist:test")
(import client "resultclient")
(import adapter "invoicemap")
(t.deftest same-call (t.is (= (client.measure) 2)))
""")
    adapter = app / "invoicemap/adapter.kvist"
    original = adapter.read_text()
    vector = original.replace('(import arr "kvist:arr")',
                              '(import arr "kvist:arr")\n(import data "kvist:data")')
    vector = vector.replace("-> $U", "-> Data").replace("-> [dynamic]U", "-> Data")
    vector = vector.replace("(arr.map f batch.invoices)",
                            "(let [rows (arr.map f batch.invoices)] (data.vector-from-array rows))")
    try:
        for index, source in enumerate((original, vector, original)):
            adapter.write_text(source)
            output = work / f"result{index}.odin"
            run(compiler, "test", main, "--generated", output, "--track-memory", "--ownership-audit")
            packages = [p.read_text() for p in Path(str(output) + ".packages").glob("*/package.odin")]
            caller, = [src for src in packages if "client__measure :: proc" in src]
            expected = "kvp_shared.kvist_data_count(result)" if index == 1 else "len(result)"
            assert expected in caller, caller
            cleanup, = [line for line in caller.splitlines() if "(&result, &kvist_owner_" in line]
            if index == 1:
                assert "kvist_data_release(kvist_place^)" in cleanup, cleanup
            else:
                assert "kvist_data_release(kvist_item)" in cleanup and "delete(kvist_values)" in cleanup, cleanup
    finally:
        adapter.write_text(original)

    # The library can rename the result constructor without compiler changes.
    report = app / "report/report.kvist"
    wrapper = report.read_text()
    leaf = app / "projection/projection.kvist"
    valid = leaf.read_text()
    try:
        report.write_text(wrapper.replace("projection.Mapped", "projection.Rows"))
        leaf.write_text(valid.replace("Mapped", "Rows"))
        run(compiler, "test", main, "--track-memory", "--ownership-audit")
    finally:
        report.write_text(wrapper)
        leaf.write_text(valid)

    # Validate the declaration before emitting any specialization.
    try:
        for before, after, error in [
            ("(Filtered C)", "(Filtered C T)", "expects a collection type parameter"),
            ("(experimental-result filter)", "(experimental-result reduce)", "expected an operation with an associated result"),
            ("(Mapped C U)", "(Mapped C)", "expects a collection type parameter"),
            ("(Mapped C U)", "(Mapped C T)", "does not match a call to map"),
            ("(experimental-result map)", "(experimental-result unknown)", "expected an operation with an associated result"),
        ]:
            leaf.write_text(valid.replace(before, after))
            generated = work / "invalid-result.odin"
            result = run(compiler, "test", main, "--generated", generated, failure=error)
            assert "projection.kvist:" in result.stderr and not generated.exists(), result.stderr
    finally:
        leaf.write_text(valid)
    print("Associated result types, declaration errors and adapter changes passed.")


def test_mapping_cache(compiler, app):
    # This client specializes a body from two packages away. There is no
    # external adapter to trigger the registration dependency here.
    client = app / "mapclient"
    client.mkdir()
    (client / "client.kvist").write_text("""(package mapclient)
(import report "../report")
(defn measured [] -> int (report.total ([]int [1 2])))
""")
    main = app / "main.kvist"
    main.write_text("""(package main)
(import client "mapclient")
(defn main [] (println (client.measured)))
""")
    leaf = app / "projection/projection.kvist"
    original = leaf.read_text()
    try:
        for n in (0, 10, 0):
            leaf.write_text(original.replace("(count ys)", f"(+ {n} (count ys))") if n else original)
            assert run(compiler, "run", main).stdout.strip() == str(n + 2)
    finally:
        leaf.write_text(original)
    print("A mapping body edit invalidated the compiled client across two packages.")


def test_selection_cache(compiler, app):
    # The caller has no source-level dependency on invoiceids. Both functions
    # remain in the interface when only the registration changes.
    client = app / "client"
    client.mkdir()
    (client / "client.kvist").write_text("""(package client)
(import billing "../billing")
(import search "../search")
(defn matches? [a: billing.Invoice, b: billing.Invoice] -> bool
  (let [xs ([]billing.Invoice [a])]
    (search.contains-entity? xs b)))
""")
    main = app / "main.kvist"
    main.write_text("""(package main)
(import client "client")
(import billing "billing")
(import invoices "invoiceids")
(import identity "identity")
(defn serial [v: billing.Invoice] -> int v.serial)
(defn main []
  (let [a (billing.Invoice 4) b (billing.Invoice 5)]
    (println (client.matches? a b) (identity.same-id? a b) (identity.same-by? serial a b))))
""")
    path = app / "invoiceids/adapter.kvist"
    original = path.read_text()
    pairs = app / "pairs/pairs.kvist"
    generic = pairs.read_text()
    candidates = original.replace("(identity.implement invoice-id)",
        "(defn uniform-id [value: domain.Invoice] -> int 42)\n(identity.implement invoice-id)")
    stamp = path.stat()
    try:
        for member, expected in [("invoice-id", "false"), ("uniform-id", "true"), ("invoice-id", "false")]:
            edited = candidates.replace("(identity.implement invoice-id)", f"(identity.implement {member})")
            assert len(edited) == len(candidates)
            path.write_text(edited)
            os.utime(path, ns=(stamp.st_atime_ns, stamp.st_mtime_ns))
            # Both packages follow the application choice. The explicit key stays fixed.
            assert run(compiler, "run", main).stdout.strip() == f"{expected} {expected} false", member
            report = run(compiler, "lifetimes", main, "--calls").stdout
            rows = [row for row in csv.DictReader(report.splitlines(), delimiter="\t")
                    if row["call"] == "identity.same-id?" and row["kind"] == "implementation"]
            assert len(rows) == 1 and rows[0]["declaration"] == member, rows
            selected = rows[0]
            assert Path(selected["target_file"]).resolve() == path.resolve()
            assert edited.splitlines()[int(selected["target_line"])-1].startswith(f"(defn {member} ")
            if member == "uniform-id":
                # Change only the body. The generated signatures of both
                # matches? and contains-entity? lose a compile-time parameter.
                pairs.write_text(generic.replace("(identity.same-id? a b)", "(= a b)"))
                assert run(compiler, "run", main).stdout.strip() == "false true false"
                pairs.write_text(generic)
                assert run(compiler, "run", main).stdout.strip() == "true true false"
    finally:
        path.write_text(original)
        pairs.write_text(generic)
    print("Registration changes and inferred signature changes invalidated compiled callers.")


def test_access(compiler, work, app):
    root = app / "access"
    main = root / "main.kvist"
    ops = work / "library/coll/coll.kvist"
    adapter = root / "adapter/adapter.kvist"
    source, library, registrations = main.read_text(), ops.read_text(), adapter.read_text()
    generated = work / "access.odin"
    invalid = work / "invalid-access.odin"

    def check():
        result = run(compiler, "test", main, "--track-memory", "--ownership-audit", "--generated", generated)
        assert "ownership of result from positions" not in result.stderr, result.stderr
        return result

    def reject(message, origin):
        result = run(compiler, "test", main, "--generated", invalid, failure=message)
        assert origin + ":" in result.stderr and not invalid.exists(), result.stderr

    try:
        check()
        output = generated.read_text()
        for ty in [r"\w+\.billing__Invoice", "int", r"kvp_shared\.Data"]:
            assert re.search(r"report__final_item__kvist_mapping_\d+ :: proc\(.*\) -> " + ty + r" \{", output)
        assert "adapter__nth_batch(xs, (" in output and "adapter__count_batch(xs)" in output
        assert "coll__nth_fixed(fixed, 1)" in output and "coll__count_fixed(fixed)" in output
        assert "(&[1][3]int" not in output
        assert "adapter__reduce_interval__kvist_capture_" in output and "adapter__reduce_batch__kvist_capture_" in output
        assert "experimental_" not in output
        assert "native_group_by__kvist_mapping_" in output and "key := x.serial" in output
        assert "data__ops__frequencies(xs)" in output and "native_frequencies__kvist_mapping_" in output
        assert "Reducible(" not in output
        stream_fold = re.search(r"stream__reduce_stream__kvist_capture_\d+_\d+ :: proc\(.*?\n\}", output, re.S)
        assert stream_fold and "stream__pull(" in stream_fold[0] and "stream__close(" in stream_fold[0]
        assert "stream__reduce_stream__kvist_capture_" in output
        assert "coll__nth(" not in stream_fold[0] and "coll__count(" not in stream_fold[0]
        loop = re.search(r"transform_stream :: proc\(.*?\n\}", output, re.S)[0]
        for token in ("stream__items(", "stream__pull(", "stream__close(", "for {", "make("):
            assert loop.count(token) == 1, loop
        assert "reduce_stream" not in loop
        assert "pred(kvist_capture_1, kvist_capture_2, x)" in output
        # Concrete receiver information proves positions above, but cannot
        # make a conditional return of the caller's buffer uniformly owned.
        main.write_text(source + """
(defn mixed [xs: $C, ys: [dynamic]i64, reuse: bool] -> [dynamic]i64
  (if reuse ys (keep-indexed select-position xs)))
(t.deftest mixed-ownership
  (let [source ([dynamic]i64 [1]) :defer
        items (mixed ([]int [1 2 3]) source false) :defer]
    (t.is (= 1 (count items)))))
""")
        audit = check().stderr
        assert "warning[KVO008/" in audit and "ownership of result from mixed" in audit, audit
        main.write_text(reverse_imports(source))
        check()
        main.write_text(source)
        # Explicit adoption of both methods in a single block, in either order.
        counted = "(experimental-extend-protocol ops.Counted domain.Batch [count count-batch])"
        indexed = "(experimental-extend-protocol ops.Indexed domain.Batch [nth nth-batch])"
        both = "(extend-type domain.Batch ops.Access (nth nth-batch) (count count-batch))"
        adapter.write_text(registrations.replace(counted, both).replace(indexed, ""))
        # Access provides the same operations, but does not promise Counted.
        reject("expected Counted receiver, got Batch", "main.kvist")
        main.write_text("""(package tests)
(import t "kvist:test")
(import ops "kvist:coll")
(import billing "../billing")
(import adapter "adapter")
(defn first-row [xs: (ops.Access $C $T)] -> T (ops.nth xs 0))
(t.deftest combined-access
  (let [rows ([]billing.Invoice [(billing.Invoice 17)])
        xs (billing.Batch rows)
        row (first-row xs)]
    (t.is (= 1 (ops.count xs)))
    (t.is (= 17 row.serial))))
""")
        check()
        # Both constraints must work when two complete adoptions share count.
        combined = main.read_text() + """
(defn length [xs: (ops.Counted $C)] -> int (ops.count xs))
(t.deftest counted-access
  (let [xs (billing.Batch ([]billing.Invoice []))]
    (t.is (= 0 (length xs)))))
"""
        shared = """(extend-type domain.Batch
  ops.Counted (count count-batch)
  ops.Access  (count count-batch) (nth nth-batch))"""
        overlap = registrations.replace(counted, shared).replace(indexed, "")
        adapter.write_text(overlap)
        for client in (combined, reverse_imports(combined)):
            main.write_text(client)
            check()
            code = generated.read_text()
            assert "adapter__count_batch(xs)" in code and "adapter__nth_batch(xs, 0)" in code
        adapter.write_text(overlap + "\n" + counted + "\n")
        reject("duplicate adoption of Counted for Batch", "adapter/adapter.kvist")
        adapter.write_text(overlap.replace("ops.Counted (count count-batch)", "ops.Counted (count other-count)") +
                           "\n(defn other-count [xs: domain.Batch] -> int 0)\n")
        reject("conflicting implementations of count for Batch", "adapter/adapter.kvist")
        adapter.write_text(overlap.replace("ops.Access  (count count-batch)", "ops.Access"))
        reject("incomplete protocol Access for Batch: missing count", "adapter/adapter.kvist")
        adapter.write_text(overlap + "\n(experimental-extend ops.count count-batch)\n")
        reject("conflicting implementations of count for Batch", "adapter/adapter.kvist")
        adapter.write_text(registrations.replace(counted, both).replace(indexed, ""))
        reject("expected Counted receiver, got Batch", "main.kvist")
        main.write_text(source)
        adapter.write_text(registrations)
        for path, before, after, message in [
            (adapter, counted, counted.replace("ops.Counted", "ops.Access"), "incomplete protocol Access for Batch: missing nth"),
            (adapter, counted, counted.replace("ops.Counted", "domain.Batch"), "unknown protocol Batch"),
            (adapter, counted, counted.replace("domain.Batch", "Feed"), "must receive Feed at argument 1"),
            (adapter, counted, counted.replace("[count", "[nth"), "unknown or repeated operation"),
            (adapter, counted, counted[:-1] + " [count count-batch])", "unknown or repeated operation"),
            (adapter, counted, counted + "\n" + counted, "duplicate adoption of Counted for Batch"),
            (adapter, "i: int", "i: bool", "argument 2 must be int"),
            (adapter, "-> int", "-> bool", "operation must return int"),
            (ops, "xs: $Self, i: int", "xs: $Self, i: $Self", "requires one $Self"),
            (ops, "xs: $Self", "xs: int", "requires one $Self"),
            (ops, "(result Self)", "(result Other)", "must be (result Self)"),
            (ops, "i: int] -> T", "i: int] -> bool", "associated result must match"),
            (main, "(reduced next)", "(reduced next next)", "reduced expects one value"),
            (main, "(nth batch 0)", "(nth batch)", "nth expects 2 positional arguments"),
            (main, "(count (adapter.Feed 7))", "(nth (adapter.Feed 7) 0)", "no implementation of nth for Feed"),
            (main, "(count (adapter.Feed 7))", "(report.final-item (adapter.Feed 7))", "no implementation of nth for Feed"),
        ]:
            original = path.read_text()
            assert before in original
            path.write_text(original.replace(before, after, 1))
            reject(message, "coll/coll.kvist" if path == ops else str(path.relative_to(root)))
            path.write_text(original)
        # A transitive import must not enable a registration block.
        via = root / "bridge"
        via.mkdir()
        (via / "bridge.kvist").write_text('(package bridge)\n(import adapter "../adapter")\n')
        main.write_text("""(package tests)
(import t "kvist:test")
(import billing "../billing")
(import "kvist:coll" :refer [count])
(import bridge "bridge")
(t.deftest no-adapter (t.is (= 0 (count (billing.Batch ([]billing.Invoice []))))))
""")
        reject("no implementation of count for Batch", "main.kvist")
        # No base overload. The type that selects the method is in the middle.
        ops.write_text(library + """
(def bound (experimental-operation [lo: int, xs: $Self, hi: int] -> bool))
(def Bounded (experimental-protocol :explicit bound))
(defn inside? [xs: $C] -> bool (bound 1 xs 8))
""")
        adapter.write_text(registrations + """
(defn feed-bound [lo: int, xs: Feed, hi: int] -> bool (and (<= lo xs.size) (< xs.size hi)))
(experimental-extend-protocol ops.Bounded Feed [bound feed-bound])
""")
        main.write_text("""(package main)
(import ops "kvist:coll")
(import adapter "adapter")
(defn main []
  (println (ops.inside? (adapter.Feed 7)) (ops.bound 1 (adapter.Feed 8) 8)))
""")
        assert run(compiler, "run", main, "--generated", generated).stdout.strip() == "true false"
        assert "adapter__feed_bound(1, xs, 8)" in generated.read_text()
        # Reuse the build cache after changing only the adapter implementation.
        edited = adapter.read_text().replace("(< xs.size hi)", "(<= xs.size hi)")
        adapter.write_text(edited)
        assert run(compiler, "run", main, "--generated", generated).stdout.strip() == "true true"
    finally:
        main.write_text(source)
        ops.write_text(library)
        adapter.write_text(registrations)
    check()
    print("Value operations, explicit adoption, derived algorithms, dispatch positions and cache edits passed.")


def test_ledger(compiler, work, app):
    ledger = app / "ledger"
    for suite in ("input", "balance", "view", "report"):
        run(compiler, "test", ledger / f"{suite}-tests/main.kvist",
            "--track-memory", "--ownership-audit")

    main = ledger / "main.kvist"
    sample = ledger / "sample.edn"
    program = work / "ledger-cli"
    generated = work / "ledger.odin"
    run(compiler, "build", main, "--out", program, "--generated", generated,
        "--ownership-audit")
    source = generated.read_text()
    # One generic business operation, two separate concrete receiver types.
    folds = re.findall(r"report__ageing__kvist_mapping_\d+ :: proc\(open: (.*?)\)", source)
    assert len(folds) == 2 and any(t.endswith("outstanding__Open") for t in folds)
    assert any(t.startswith("[dynamic]") and t.endswith("model__Row") for t in folds)

    expected = (ledger / "sample.txt").read_text()
    assert run(program, sample).stdout == expected
    before, late = expected.split("\nOverdue\t")
    overdue, credit = late.split("\nCredit\t")
    for n in (0, 1, 2, 65536):
        section = "\nOverdue\t" + "".join(overdue.splitlines(True)[:n + 1]) if n else ""
        assert run(program, sample, "--limit", str(n)).stdout == before + section + "\nCredit\t" + credit
    for args in ([], [sample, "--other", "1"], [sample, "--limit"]):
        assert run(program, *args, failure="Usage:").returncode == 2
    for bad in ("-1", "", "1.2", "65537", "18446744073709551617"):
        assert run(program, sample, "--limit", bad, failure="Usage:").returncode == 2

    empty = work / "empty.edn"
    empty.write_text('{:as-of "2024-02-29" :invoices [] :payments []}')
    assert run(program, empty).stdout.endswith("Total\t0\t0\t0\t0\t0\t0\n")
    raw = sample.read_text()
    failures = [
        ("{", "unterminated"),
        (raw.replace("2026-12-31", "2026-02-29"), ":as-of"),
        (raw.replace(":amount 4000", ":amount 18446744073709551617"), "signed 64-bit range"),
        (raw.replace(":id 15 ", ":id 17 "), "row 2: duplicate invoice id"),
        (raw.replace(":id 5 ", ":id 2 "), "row 5: duplicate payment id"),
        (raw.replace(":invoice 15 ", ":invoice 99 "), "row 5: payment refers to unknown invoice"),
    ]
    bad_paths = [work / "absent.edn"]
    assert run(program, bad_paths[0], failure="could not read EDN file").returncode == 1
    for idx, (bad, message) in enumerate(failures):
        path = work / f"bad-{idx}.edn"
        path.write_text(bad)
        bad_paths.append(path)
        result = run(program, path, failure=message)
        assert result.returncode == 1 and not result.stdout

    # Exercise the actual CLI body with the test allocator. Replace only the
    # process entry point so os.exit cannot bypass the test runner.
    tracked = ledger / "tracked.kvist"
    body = main.read_text().split("(defn main []")[0].replace(
        "(package main)", '(package tests)\n(import t "kvist:test")')
    checks = [(sample, 0), (empty, 0)] + [(p, 1) for p in bad_paths]
    body += "(t.deftest ledger-files\n" + "".join(
        f"  (t.is (= {code} (run {json.dumps(str(p))} 2)))\n" for p, code in checks) + ")\n"
    tracked.write_text(body)
    run(compiler, "test", tracked, "--track-memory", "--ownership-audit")
    print("Ledger transcript, two receiver types, input errors and tracked file handling passed.")


def test_import_snapshots(compiler, work):
    trial = work / "snapshot"
    trial.mkdir()
    cache = trial / "cache"
    env = dict(os.environ, KVIST_CACHE_DIR=str(cache))
    main = trial / "main.kvist"
    timing = trial / "time.json"
    out = trial / "out"
    out.mkdir()

    def compile_revision(program, expected, reused):
        main.write_text(program)
        result = run(compiler, "run", main, "--timings-json", timing, env=env)
        assert result.stdout.strip() == str(expected), result.stdout
        report = json.loads(timing.read_text())
        assert report["cache_status"] == "miss" and report["imports_reused"] == reused, report

        # Compare the complete graph including source locations and generated
        # names. Rebuild at the same path because imports are relative.
        fresh = dict(env, KVIST_NO_COMPILE_CACHE="1")
        assert compile_graph(run, compiler, main, out, env) == compile_graph(run, compiler, main, out, fresh)

    # The explicit import keeps the same libraries in the fingerprint
    # even when a body stops using the implicit alias, then needs it again.
    start = """(package main)
(import c "kvist:coll")
(defn bump [x: int] -> int (+ x 1))
(defn main []
  (let [xs ([]int [1 2 3]) ys (map bump xs) :defer]
    (println (reduce + 0 ys))))
"""
    compile_revision(start, 9, False)
    compile_revision(";; offset\n" + start.replace("+ x 1", "+ x 2"), 12, True)
    qualified = start.replace("(map ", "(c.map ").replace("(reduce ", "(c.reduce ")
    compile_revision(qualified, 9, False)
    compile_revision(qualified.replace("+ x 1", "+ x 3"), 15, True)
    compile_revision(start.replace("+ x 1", "+ x 4"), 18, False)

    # An invalid snapshot must fall back to resolution, then be replaced.
    snapshot, = (cache / "package-frontend").glob("*/imports-*.bin")
    data = snapshot.read_bytes()
    snapshot.write_bytes(data[:len(data)//2])
    compile_revision(start.replace("+ x 1", "+ x 5"), 21, False)
    compile_revision(start.replace("+ x 1", "+ x 6"), 24, True)
    compile_revision(start.replace('import c ', 'import ops '), 9, False)
    compile_revision(start.replace("(defn bump", "(defmacro fresh [] 1)\n(defn bump"), 9, False)
    # Macro names allocated by imported declarations precede those
    # allocated in the root. Replaying the prefix must preserve both.
    lib = trial / "support"
    lib.mkdir()
    source = lib / "support.kvist"
    source.write_text("""(package support)
(defmacro fresh [value]
  (let [tmp (gensym "scratch")]
    (quasiquote (let [(unquote tmp) (unquote value)] (unquote tmp)))))
(defn answer [] -> int (fresh 7))
""")
    caller = """(package main)
(import s "support")
(defn main [] (println (+ (s.answer) (s.fresh 1))))
"""
    compile_revision(caller, 8, False)
    compile_revision(caller.replace("fresh 1", "fresh 2"), 9, True)

    # A library expansion can be reused after an entry edit only while
    # every file read by its macros still has the original contents.
    source.write_text("""(package support)
(defmacro text []
  (let [value (read-file "message")]
    (quasiquote (unquote value))))
(defn answer [] -> string (text))
""")
    reader = """(package main)
(import s "support")
(defn main [] (println (s.answer) 1))
"""
    (trial / "message").write_text("first")
    compile_revision(reader, "first 1", False)
    compile_revision(reader.replace(") 1", ") 2"), "first 2", True)
    (trial / "message").write_text("other")
    compile_revision(reader.replace(") 1", ") 3"), "other 3", False)
    compile_revision(reader.replace(") 1", ") 4"), "other 4", True)

    # An assembled name did not participate in the initial resolution.
    # A weak referral must never escape as a call to a nonexistent k__map.
    main.write_text("""(package main)
(import "kvist:core" :as k :refer [map])
(defmacro invoke [f xs] (list (symbol "k.map") f xs))
(defn bump [x: int] -> int (+ x 1))
(defn main []
  (let [xs ([]int [1 2 3]) ys (invoke bump xs) :defer]
    (println (reduce + 0 xs)) (println ys)))
""")
    result = run(compiler, "run", main, env=env)
    assert result.stdout.strip() == "6\n[2, 3, 4]", result.stdout
    main.write_text(main.read_text().replace('"k.map"', '"k.missing"'))
    run(compiler, "frontend-check", main, env=env,
        failure="source package member is private or undefined: k.missing")
    print("Import reuse, alias changes, implicit calls, damaged snapshots and full graph equivalence passed.")


def test_implicit_core(compiler, work, app):
    trial = app / "stdlib/implicit"
    main = trial / "main.kvist"
    assert "(import " not in main.read_text()
    for suite in ("tests", "qualified", "counted", "templates", "keywords", "shadow"):
        run(compiler, "test", trial / suite / "main.kvist", "--track-memory", "--ownership-audit")

    managed = work / "managed.odin"
    run(compiler, "test", trial / "managed/main.kvist", "--track-memory",
        "--ownership-audit", "--generated", managed)
    assert re.search(r"kvist_data_release\(kvist_item\).*delete\(kvist_values\)", managed.read_text())

    # The new native buffer can still contain views into the input elements.
    borrowed = work / "borrowed.kvist"
    borrowed.write_text("""(package main)
(import data "kvist:data")
(defn wrap [x: int] -> Data (data.from-string "Nord"))
(defn name-of [x: Data] -> string (data.string x))
(defn names [xs: []int] -> [dynamic]string (map name-of (map wrap xs)))
(defn main [] (println "unused"))
""")
    run(compiler, "build", borrowed, "--out", work / "borrowed", failure="returns an owned result")

    def total(expected, cache, env=None):
        result = run(compiler, "run", main, "--ownership-audit", "--explain-cache", env=env)
        assert result.stdout.strip() == str(expected), result.stdout
        assert f"cache: {cache}" in result.stderr, result.stderr

    # One source has separate static and interactive dependencies. The
    # library edit changes eval, but this program itself still prints 0.
    context = work / "eval-context/main.kvist"
    context.parent.mkdir()
    context.write_text("(package main)\n(defn main [] (println 0))\n")

    def check_context(expected, cache):
        result = run(compiler, "run", context, "--explain-cache")
        assert result.stdout.strip() == "0"
        assert f"cache: {cache}" in result.stderr, result.stderr
        evaluated = run(compiler, "eval", context, "(reduce + 0 ([]int [1 2 3]))")
        assert evaluated.stdout.strip() == str(expected), evaluated.stdout

    check_context(6, "miss")
    total(165, "miss")
    total(165, "hit")
    graph = compile_graph(run, compiler, main, work, os.environ)
    assert b"__append_native_bang" in graph[Path("main.odin")]
    assert all(b"kvist_data_" not in data for path, data in graph.items() if path.suffix == ".odin")
    # A change to the implicit library must invalidate even an import-free client.
    library = work / "library/coll/coll.kvist"
    original = library.read_text()
    edited = original.replace("(+ acc x)", "(+ (+ acc x) 1)")
    assert edited != original
    # Keep both trees intact. File and directory metadata under the first
    # root alone cannot tell us which library this invocation selected.
    alternate = work / "alternate-library"
    shutil.copytree(work / "library", alternate)
    (alternate / "coll/coll.kvist").write_text(edited)
    other_env = dict(os.environ, KVIST_ROOT=str(alternate))
    total(167, "miss", other_env)
    total(167, "hit", other_env)
    total(165, "hit")

    try:
        library.write_text(edited)
        total(167, "miss")
        check_context(9, "hit")
    finally:
        library.write_text(original)
    total(165, "hit")
    check_context(6, "hit")

    for name in ("map", "filter", "remove", "keep", "keep-indexed", "not-any?", "not-every?", "reduce", "nth"):
        assert "kvist:core" in run(compiler, "doc", main, name).stdout
        assert "/coll/" in run(compiler, "xref", main, name).stdout
    assert "kvist:core" in run(compiler, "doc", trial / "qualified/main.kvist", "k.map").stdout

    print("Implicit core, eager pipeline cleanup, type names, shadowing, Counted, eval and cache edits passed.")


def test_stdlib(compiler, work, app):
    trial = app / "stdlib"
    example = run(compiler, "run", trial / "example/main.kvist")
    assert example.stdout.strip() == "4 20 [4, 10, 12, 14] [10]"
    main = trial / "main.kvist"
    basic = trial / "basic/basic.kvist"
    combined = trial / "combined/combined.kvist"
    client, small, large = main.read_text(), basic.read_text(), combined.read_text()
    generated = work / "stdlib.odin"

    def check():
        run(compiler, "test", main, "--track-memory", "--ownership-audit",
            "--generated", generated)
        code = generated.read_text()
        code += "".join(src.read_text() for src in (work / "stdlib.odin.packages").glob("*/package.odin"))
        # The first import can name the window package either window or w.
        for call in ("size(xs)", "at(xs, 0)", "items(xs)"):
            assert re.search(r"(?:window|w)__" + re.escape(call), code), call
        assert "experimental_" not in code

    try:
        for source in (client, reverse_imports(client)):
            main.write_text(source)
            check()
        # Removing a promise must invalidate callers even when all operations remain.
        main.write_text(client.replace('(import combined "combined")', ''))
        run(compiler, "test", main, failure="expected Access receiver, got Window")
        # Two unrelated functions can have identical names and signatures.
        basic.write_text(small.replace("count window.size", "count size") +
                         "\n(defn size [xs: window.Window] -> int (window.size xs))\n")
        combined.write_text(large.replace("count w.size", "count size") +
                            "\n(defn size [xs: w.Window] -> int (w.size xs))\n")
        errors = []
        for source in (client, reverse_imports(client)):
            main.write_text(source)
            failure = "conflicting implementations of count for Window"
            result = run(compiler, "test", main, failure=failure)
            errors.append(result.stderr.split(failure, 1)[1].splitlines()[0])
        assert errors[0] == errors[1] and "basic.kvist:" in errors[0] and "combined.kvist:" in errors[0]
    finally:
        main.write_text(client)
        basic.write_text(small)
        combined.write_text(large)
    check()
    print("Standard library, shared methods, independent promises and import order passed.")


def test_derived(compiler, work, app):
    root = app / "access"
    main = root / "main.kvist"
    algorithms = work / "library/coll/algorithms.kvist"
    adapter = root / "adapter/adapter.kvist"
    client, library, registration = main.read_text(), algorithms.read_text(), adapter.read_text()
    program = """(package tests)
(import t "kvist:test")
(import "kvist:coll" :refer [find frequencies group-by distinct into])
(import ad "adapter")
(defn key-int [x: int] -> int (% x 2))
(defn key-string [x: string] -> string x)
(def key-of (overload key-string key-int))
(t.deftest derived
  (let [xs (ad.Interval 1 5)
        seed ([dynamic]int [42]) :defer
        out (into seed xs) :defer
        items: Data [1 2 2 3]
        want: Data [1 2 3]
        stripped (into Data (distinct) items)
        freq (frequencies xs) :defer
        groups (group-by key-of xs)
        odd groups[1]
        unique (distinct xs) :defer
        [x ok] (find (fn [n: int] -> bool (= n 2)) xs)
        limited (into [dynamic]int (take 1) out) :defer]
    (defer (for [_ bucket groups] (delete bucket)) (delete groups))
    (t.is (= 2 x))
    (t.is ok)
    (t.is (= 3 odd[1]))
    (t.is (= 1 freq[3]))
    (t.is (= 4 unique[3]))
    (t.is (= 42 limited[0]))
    (t.is (= stripped want))))
"""
    try:
        main.write_text(program)
        run(compiler, "test", main, "--track-memory", "--ownership-audit")
        # Both declaration orders must pick the same receiver. A variable
        # length is less specific than an exact length, more than a protocol.
        shapes = """(package tests)
(import t "kvist:test")
(import coll "kvist:coll")
(defn generic [xs: (coll.Reducible $C $T)] -> int 0)
(defn fixed [xs: [$N]int] -> int 1)
(defn pair [xs: [2]int] -> int 2)
(defn view [xs: []int] -> int 3)
(def shape (overload generic fixed pair view))
(def backwards (overload view pair fixed generic))
(t.deftest choose
  (let [a ([2]int [1 2])
        b ([3]int [1 2 3])
        c ([]int [1 2])
        d ([]string ["a"])]
    (t.is (= 2 (shape a)))
    (t.is (= 2 (backwards a)))
    (t.is (= 1 (shape b)))
    (t.is (= 1 (backwards b)))
    (t.is (= 3 (shape c)))
    (t.is (= 0 (shape d)))))
"""
        main.write_text(shapes)
        run(compiler, "test", main, "--track-memory", "--ownership-audit")
        for receiver in ("[$M]int", "[]int"):
            duplicate = f"(defn other [xs: {receiver}] -> int 4)\n"
            main.write_text(shapes.replace("(def shape", duplicate + "(def shape")
                            .replace("generic fixed pair view", "generic fixed pair view other"))
            run(compiler, "test", main, failure="duplicate receiver")
        main.write_text(program)
        # A raw method registration does not adopt the explicit protocol.
        adapter.write_text(registration.replace(
            "(experimental-extend-protocol ops.Reducible Interval [reduce-step reduce-interval])",
            "(experimental-extend ops.reduce-step reduce-interval)"))
        run(compiler, "test", main, failure="expected Reducible receiver, got Interval")
        adapter.write_text(registration)
        run(compiler, "test", main, "--track-memory", "--ownership-audit")
        for old, new, expected in [
            ("(Reducible $C $T)", "(Reducible $C $C)", "distinct receiver and item"),
            ("(Reducible $C $T)", "(Counted $C $T)", "protocol Counted has no item type"),
            ("(overload into-array data.into)", "(overload into-array data.distinct)", "equal arity"),
        ]:
            assert old in library
            algorithms.write_text(library.replace(old, new, 1))
            p = run(compiler, "test", main, failure=expected)
            assert "coll/algorithms.kvist:" in p.stderr, p.stderr
        algorithms.write_text(library.replace("native-frequencies data.frequencies",
                                             "data.frequencies native-frequencies"))
        main.write_text(client)
        run(compiler, "test", main, "--track-memory", "--ownership-audit")
        main.write_text(client.replace("group-by .serial", "group-by .missing"))
        run(compiler, "test", main, failure="could not find field .missing")
    finally:
        main.write_text(client)
        algorithms.write_text(library)
        adapter.write_text(registration)
    results = run(compiler, "run", root / "measure/main.kvist").stdout.splitlines()
    assert [int(line.split()[1]) for line in results[:8]] == [1024] * 4 + [4] * 4, results
    eager = {name: (int(n), int(allocations), int(size))
             for name, n, allocations, size in (line.split() for line in results[8:])}
    for op, expected in (("map", 1024), ("filter", 512), ("map-indexed", 1024)):
        measured = eager["coll." + op]
        assert measured == eager["arr." + op] and measured[:2] == (expected, 1), eager
    print("Derived operations, selectors, typed empty inputs and explicit protocol checks passed.")
    print("Operation, result size, allocations and requested bytes", *results, sep="\n")


def test_protocol_surface(compiler, work, app):
    # A separate author declares a two-method protocol without built-ins.
    # The item comes from at, even though size is declared first.
    root = app / "surface"
    (root / "lib").mkdir(parents=True)
    (root / "model").mkdir()
    lib = root / "lib/lib.kvist"
    model = root / "model/model.kvist"
    main = root / "main.kvist"
    output = work / "surface.odin"
    declarations = """(package lib)
(defprotocol Access
  (size [xs: $Self] -> int)
  (at [xs: $Self, i: int] -> (result Self)))
(defn head [xs: (Access $C $T)] -> T (at xs 0))
"""
    implementation = """(package model)
(import lib "../lib")
(import "kvist:protocols" :refer [extend-type])
(defstruct Row [n: int])
(defstruct Batch [rows: []Row])
(extend-type Batch
  lib.Access
  (size [xs: Batch] -> int (len xs.rows))
  (at [xs: Batch, i: int] -> Row xs.rows[i]))
"""
    client = """(package main)
(import "lib" :refer [size head])
(import model "model")
(defn main []
  (let [b (model.Batch ([]model.Row [(model.Row 11)]))
        r (head b)]
    (println (size b) r.n)))
"""
    lib.write_text(declarations)
    model.write_text(implementation)
    main.write_text(client)
    assert run(compiler, "run", main, "--generated", output).stdout.strip() == "1 11"
    code = output.read_text()
    # The inline method belongs to the declaring model package.
    assert re.search(r"\.model__protocol_method_\d+\(xs, 0\)", code) and "Access(" not in code
    main.write_text(reverse_imports(client))
    assert run(compiler, "run", main).stdout.strip() == "1 11"
    # The protocol is a type constructor in one position and an argument
    # to a library macro in the other. Both resolve the same explicit import.
    referred = implementation.replace('(import lib "../lib")', '(import "../lib" :refer [Access at])')
    model.write_text(referred.replace("lib.Access", "Access") +
                     "\n(defn first-row [xs: (Access $C $T)] -> T (at xs 0))\n")
    main.write_text(client.replace("(head b)", "(model.first-row b)"))
    assert run(compiler, "run", main).stdout.strip() == "1 11"
    model.write_text(implementation)
    main.write_text(client)
    for path, original, before, after, message in [
        (lib, declarations, "at [", "size [", "duplicate name size in defprotocol Access"),
        (lib, declarations, "-> int", "int", "defprotocol expects (method"),
        (lib, declarations, "(Access $C $T)", "(Access $C int)", "distinct receiver and item"),
        (model, implementation, "(size [xs: Batch] -> int (len xs.rows))", "", "missing size"),
        (model, implementation, "(size [xs: Batch] -> int", "(size [xs: Batch]", "inline protocol methods require"),
        (model, implementation, "lib.Access", "lib.Access lib.Access", "at least one method"),
        (model, implementation, "i: int", "i: bool", "argument 2 must be int"),
    ]:
        assert before in original
        path.write_text(original.replace(before, after))
        result = run(compiler, "run", main, failure=message)
        assert str(path) + ":" in result.stderr, result.stderr
        path.write_text(original)
    assert run(compiler, "run", main).stdout.strip() == "1 11"
    # Get both nominal types from a third package, reached through a
    # different alias before the application's direct import.
    model.write_text(implementation + """
(defstruct Cursor [xs: Batch, pos: int])
(defn pull [cursor: ^Cursor] -> [item: Row, ok: bool]
  (when (= cursor.pos (len cursor.xs.rows)) (return (zero Row) false))
  (let [row cursor.xs.rows[cursor.pos]]
    (inc! cursor.pos)
    (return row true)))
(defiter items [xs: Batch] -> Cursor :yield Row
  :next pull
  (Cursor xs 0))
""")
    (root / "bridge").mkdir()
    (root / "bridge/bridge.kvist").write_text("""(package bridge)
(import domain "../model")
(import ops "kvist:coll")
(ops.reducible-from domain.items)
""")
    main.write_text("""(package main)
(import bridge "bridge")
(import model "model")
(import "kvist:coll" :refer [map])
(defn main []
  (let [b (model.Batch ([]model.Row [(model.Row 11) (model.Row 20)]))
        values (map .n b) :defer]
    (println values)))
""")
    assert run(compiler, "run", main, "--generated", output).stdout.strip() == "[11, 20]"
    assert "bridge__domain__Row" in output.read_text()
    print("Protocol declarations, inline methods, associated items and iterator type lookup passed.")


def test_window(compiler, work, app):
    root = app / "rolling"
    main = root / "main.kvist"
    adapter = root / "bridge/bridge.kvist"
    window = root / "window/window.kvist"
    client, bridge, library = main.read_text(), adapter.read_text(), window.read_text()
    generated = work / "rolling.odin"

    def check():
        run(compiler, "test", main, "--generated", generated, "--track-memory", "--ownership-audit")

    try:
        check()
        code = generated.read_text()
        for call in ("window__size(xs)", "window__at(xs, 0)", "window__items(", "window__pull(&"):
            assert call in code, call
        # The registration and each captured call must name the same
        # private procedure produced by reducible-from in the bridge.
        reducer = re.search(r"\.(bridge__reduce_iter_\d+)\(", code)
        assert reducer and reducer.group(1) + "__kvist_capture_" in code
        main.write_text(reverse_imports(client))
        check()
        main.write_text(client.replace('(import bridge "bridge")', ''))
        run(compiler, "test", main, failure="no implementation of count for Window")
        main.write_text(client)
        for decl in ("defn size", "defiter items"):
            window.write_text(library.replace(decl, decl.replace(" ", "- ")))
            run(compiler, "test", main, failure="private or undefined: window.")
        window.write_text(library)
        adapter.write_text(bridge.replace("reducible-from window.items", "reducible-from window.size"))
        run(compiler, "test", main, failure="iterator-signature expects a named defiter")
        adapter.write_text(bridge)
        window.write_text(library.replace("items [w: Window]", "items [w: Window, n: int]"))
        run(compiler, "test", main, failure="defiter with one required parameter")
        window.write_text(library)

        # Importing a helper with the right signature does not make its
        # package the owner of Window. The same restriction covers cursors.
        helpers = root / "helpers"
        helpers.mkdir()
        (helpers / "helpers.kvist").write_text("""(package helpers)
(import w "../window")
(defn size [xs: w.Window] -> int (w.size xs))
(defiter items [xs: w.Window] -> w.Cursor :yield int
  :next w.pull (w.Cursor xs 0))
""")
        imported = bridge.replace('(package bridge)', '(package bridge)\n(import h "../helpers")')
        for before, after, error in [
            ("window.size", "h.size", "implementation must belong to the adapter or receiver package"),
            ("reducible-from window.items", "reducible-from h.items", "must name a defiter in the adapter or receiver package"),
        ]:
            adapter.write_text(imported.replace(before, after))
            run(compiler, "test", main, failure=error)
        adapter.write_text(bridge.replace("  ops.Counted (count window.size)\n", "") +
                           "\n(experimental-extend ops.count window.size)\n")
        run(compiler, "test", main, failure="the adapter must define its implementation")
        adapter.write_text(bridge)
        check()
    finally:
        main.write_text(client)
        adapter.write_text(bridge)
        window.write_text(library)
    print("Independent window, direct member calls, import order, visibility and adapter ownership passed.")


def derived_stream(adapter):
    # The derivation precedes the iterator and sees its package-qualified types.
    return adapter.split("(defn reduce-stream")[0].replace(
        "(defiter items", "(ops.reducible-from items)\n(defiter items")


def test_reduction(compiler, app):
    root = app / "access"
    main = root / "main.kvist"
    stream = root / "stream/stream.kvist"
    client, adapter = main.read_text(), stream.read_text()
    source = """(package main)
(import stream "stream")
(import algorithms "algorithms")
(import coll "kvist:coll")
(defn small? [v: int] -> bool (< v 3))
(defn main []
  (let [stats (zero stream.Stats)
        xs (stream.Stream 5 (addr stats))
        ok (coll.every? small? xs)]
    (println ok stats.pulls stats.closes)))
"""

    def compare_cache(expected):
        assert run(compiler, "run", main).stdout.strip() == expected
        cold = dict(os.environ, KVIST_NO_COMPILE_CACHE="1")
        assert run(compiler, "run", main, env=cold).stdout.strip() == expected

    try:
        main.write_text(source)
        # The specialization is in the client. Changing only the member
        # body must replace the copied loop even on a warm package graph.
        compare_cache("false 3 1")
        stream.write_text(derived_stream(adapter))
        compare_cache("false 3 1")
        # Reuse the entire tracked suite, including take 0 and nested captures.
        main.write_text(client)
        run(compiler, "test", main, "--track-memory", "--ownership-audit")
        main.write_text(source)
        stream.write_text(adapter.replace("(items xs)", "(items (Stream 1 xs.stats))"))
        compare_cache("true 2 1")
        # Both possible cleanup procedures exist throughout this edit.
        alternate = adapter + "\n(defn close-twice [cursor: ^Cursor] (close cursor) (close cursor))\n"
        stream.write_text(alternate)
        compare_cache("false 3 1")
        stream.write_text(alternate.replace(":dispose close", ":dispose close-twice"))
        compare_cache("false 3 2")
        stream.write_text(derived_stream(adapter).replace(":dispose close", ":dispose close-twice") +
                          "\n(defn close-twice [cursor: ^Cursor] (close cursor) (close cursor))\n")
        compare_cache("false 3 2")
        stream.write_text(adapter)
        compare_cache("false 3 1")
        for before, after, expected in [
            (":source items", ":source open", "must name a defiter"),
            (":source items", ":iterator items", "expected :source"),
            (":yield int", ":yield bool", "must yield int"),
            (":next pull", ":next close", ":next must return"),
            (":dispose close", ":dispose pull", ":dispose must not return"),
            ("items [source: Stream]", "items [source: Cursor]", "must take one Stream"),
            ("[next: State, stop?: bool]", "State", "callback must return 2 values"),
            ("next: State", "next: int", "callback result 1 must be State"),
            ("stop?: bool", "stop?: int", "callback result 2 must be bool"),
        ]:
            assert before in adapter
            stream.write_text(adapter.replace(before, after))
            p = run(compiler, "run", main, failure=expected)
            assert "stream/stream.kvist:" in p.stderr
        # Change only the selected source. Both openers stay in the package.
        alternate = adapter + """
(defiter short [source: Stream] -> Cursor :yield int
  :next pull :dispose close
  (open (Stream 1 source.stats)))
"""
        main.write_text(source.replace("(coll.every? small? xs)", "(algorithms.sum-first 3 xs)"))
        stream.write_text(alternate)
        compare_cache("6 3 1")
        stream.write_text(alternate.replace(":source items", ":source short"))
        compare_cache("1 2 1")
        stream.write_text(alternate.replace(" :source items", ""))
        # With the iterator removed the push implementation takes over.
        compare_cache("6 3 1")
        main.write_text(main.read_text().replace("sum-first 3", "sum-first 0"))
        compare_cache("0 0 0")
        stream.write_text(alternate)
        compare_cache("0 0 1")
        registration = next(line for line in adapter.splitlines() if line.startswith("(experimental-extend"))
        stream.write_text(adapter + "\n" + registration + "\n")
        run(compiler, "run", main, failure="duplicate protocol source for Stream")
    finally:
        main.write_text(client)
        stream.write_text(adapter)
    print("Reduce-only early exit, step signatures and cached iterator disposal passed.")


def test_push_source(compiler, work, app):
    root = app / "reduction-only"
    main, interval = root / "main.kvist", root / "interval/interval.kvist"
    suite, adapter = main.read_text(), interval.read_text()
    program = """(package main)
(import interval "interval")
(defn twice [x: int] -> int (* 2 x))
(defn main []
  (let [pulls 0
        xs (interval.Interval 1 9 (addr pulls))]
    (println (transduce (comp (map twice) (take 2)) + 0 xs) pulls)))
"""
    generated = work / "push.odin"
    try:
        run(compiler, "test", main, "--track-memory", "--ownership-audit")
        main.write_text(program)
        result = run(compiler, "run", main, "--generated", generated)
        assert result.stdout.strip() == "6 2"
        code = generated.read_text()
        assert "reduce_interval(kvist_step, &kvist_state, kvist_source)" in code
        assert "make([dynamic]" not in code
        # A procedure with the right shape, even one registered on the
        # same operation via a distinct protocol, does not install Reducible.
        plain = adapter.split("(extend-type")[0]
        other = """(def Other (experimental-protocol coll.reduce-step))
(extend-type Interval Other (reduce-step reduce-interval))
"""
        for registration in ("", other):
            interval.write_text(plain + registration)
            run(compiler, "compile", main, "-o", generated, failure="transduce expects")
            interval.write_text(adapter)
            assert run(compiler, "run", main).stdout.strip() == "6 2"
        # Both direct loops and generic forwarders still require a cursor.
        for binding in ("x xs", "x xs :transform (take 1)"):
            loop = f"(for [{binding}] (println x))"
            direct = program.split("    (println")[0] + "    " + loop + "))\n"
            generic = direct.replace("(defn main", f"(defn visit [xs: $C] {loop})\n(defn main")
            generic = generic.replace("    " + loop, "    (visit xs)")
            for source in (direct, generic):
                main.write_text(source)
                run(compiler, "compile", main, "-o", generated,
                    failure="no iteration source for Interval")
    finally:
        main.write_text(suite)
        interval.write_text(adapter)
    print("Push-only source, direct call, warm adapter removal and cursor diagnostics passed.")


def test_forwarding(compiler, app):
    main = app / "main.kvist"
    source = """(package main)
(import search "search")
(import model "model")
(import billing "billing")
(import users "userids")
(import invoices "invoiceids")
(defn main []
  (println (both? (model.User 1) (billing.Invoice 2) (billing.Invoice 2))
           (both? (model.User 1) (billing.Invoice 2) (billing.Invoice 3))))
(defn both? [a: $A, b: $B, c: B] -> bool
  (and (present? a a) (present? b c) (present? a a)))
(defn present? [x: $T, y: T] -> bool
  (let [kvist-impl-0 x
        items ([]T [kvist-impl-0])]
    (search.contains-entity? items y)))
"""
    # Force two different requirements on one procedure and a forward
    # reference. Removing only the second adapter must fail at the caller.
    for variant in (source, reverse_imports(source)):
        main.write_text(variant)
        assert run(compiler, "run", main).stdout.strip() == "true false"
        missing = variant.replace('(import invoices "invoiceids")\n', '')
        main.write_text(missing)
        result = run(compiler, "run", main, failure="no implementation of entity-id for Invoice")
        assert f"main.kvist:{missing.splitlines().index('(defn main []') + 2}:" in result.stderr
    print("Forward references, two receiver types and missing adapters passed.")


def test_repl(compiler, main, adapter):
    original = adapter.read_text()
    with subprocess.Popen([compiler, "repl", main, "--protocol", "jsonl"], cwd=ROOT,
                          stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True) as p:
        def evaluate(label, source, expected=None, failure=None):
            print(json.dumps(dict(id=label, op="eval", source=source)), file=p.stdin, flush=True)
            output = ""
            for line in p.stdout:
                event = json.loads(line)
                if event["id"] != label:
                    continue
                if event["kind"] == "output":
                    output += event["text"]
                if event["kind"] == "complete":
                    if failure is not None:
                        assert not event["success"] and failure in event.get("message", ""), event
                        return
                    assert event["success"], event
                    if expected is not None:
                        assert output.strip() == expected, (label, output)
                    return
            raise AssertionError("REPL closed before completing " + label)

        call = "(search.contains-entity? ([]model.User [(model.User 1)]) (model.User 2))"
        access = main.parent / "access/adapter/adapter.kvist"
        before = access.read_text()
        evaluate("derived-find", "(let [[x ok] (accessops.find keep? (access.Interval 0 6))] x)", "2")
        evaluate("derived-count", "(accessreport.unique-count (access.Interval 1 8))", "7")
        evaluate("derived-data", "(let [xs: Data [[1] [2] [1]]] (accessreport.unique-count xs))", "2")
        evaluate("reduce-only", "(accessops.some? keep? (access.Interval 0 4))", "true")
        evaluate("nested-capture", "(let [target 3] (accessops.some? "
                 "(fn [x: int] -> bool (= x target)) (access.Interval 1 5)))", "true")
        evaluate("forwarded-capture", "(let [limit 3] (accessreport.all? "
                 "(fn [x: int] -> bool (< x limit)) (access.Interval 1 5)))", "false")
        evaluate("early-reduce", "(accessops.reduce (fn [n: int, x: int] -> int "
                 "(if (= x 2) (reduced (+ n x)) (+ n x))) 0 (access.Interval 1 10))", "3")
        stream = main.parent / "access/stream/stream.kvist"
        original_stream = stream.read_text()
        subtotal = ("(let [stats (zero accessstream.Stats) "
                    "xs (accessstream.Stream 20 (addr stats))] (accessreport.subtotal xs))")
        evaluate("stream-subtotal", subtotal, "6")
        try:
            stream.write_text(derived_stream(original_stream))
            evaluate("derived-iterator", subtotal, "6")
            stream.write_text(original_stream.replace(" :source items", ""))
            evaluate("source-removed", subtotal, "6")
        finally:
            stream.write_text(original_stream)
        evaluate("stream-restored", subtotal, "6")
        evaluate("count-feed", "(count (access.Feed 3))", "3")
        evaluate("nth-batch", "(let [rows ([]billing.Invoice [(billing.Invoice 9)]) "
                 "row (accessreport.final-item (billing.Batch rows))] row.serial)", "9")
        try:
            access.write_text(before.replace("extend-type Feed\n  ops.Counted", "extend-type Feed\n  ops.Access"))
            evaluate("partial-access", "(count (access.Feed 3))", failure="incomplete protocol Access for Feed: missing nth")
        finally:
            access.write_text(before)
        evaluate("restored-access", "(count (access.Feed 3))", "3")
        try:
            evaluate("base", call, "false")
            adapter.write_text(original.replace("value.id", "17"))
            evaluate("edit", call, "true")
        finally:
            adapter.write_text(original)
        evaluate("restore", call, "false")
        batches = main.parent / "invoicemap/adapter.kvist"
        complete = batches.read_text()
        try:
            batches.write_text(complete.replace("(experimental-extend ops.every? every-batch?)", ""))
            evaluate("partial-protocol", call, failure="incomplete protocol Collection for Batch: missing every?")
        finally:
            batches.write_text(complete)
        evaluate("restored-protocol", call, "false")
        definition = "(defn compare-users [a: model.User, b: model.User] -> bool {})"
        invoke = "(compare-users (model.User 1) (model.User 2))"
        evaluate("define", definition.format("(identity.same-id? a b)"))
        evaluate("before", invoke, "false")
        evaluate("redefine", definition.format("(not (identity.same-id? a b))"))
        evaluate("after", invoke, "true")
        evaluate("generic", "(defn has? [xs: []$T, x: T] -> bool (search.contains-entity? xs x))")
        evaluate("generic-call", "(has? ([]model.User [(model.User 1)]) (model.User 1))", "true")
        evaluate("native-map", "(let [ys (map render ([]int [5]))] ys[0])", "6")
        evaluate("adapter-map", "(let [xs ([]billing.Invoice [(billing.Invoice 7)]) "
                 "ys (map render (billing.Batch xs))] ys[0])", "7")
        evaluate("generic-map", "(let [xs ([]billing.Invoice [(billing.Invoice 7)]) "
                 "ys (report.rows render (billing.Batch xs))] ys[0])", "7")
        evaluate("data-map", "(let [xs: Data [1 2] ys (report.rows render xs)] (count ys))", "2")
        evaluate("generic-indexed", "(let [ys (report.numbered add ([]int [4 5]))] ys[1])", "6")
        evaluate("generic-every", "(report.valid? keep? ([]int [2 3]))", "true")
        evaluate("generic-filter", "(let [xs ([]int [1 2]) ys (report.matching keep? xs)] ys[0])", "2")
        evaluate("generic-reduce", "(report.summarize add 4 ([]int [1 2]))", "7")
        evaluate("adapter-reduce", "(let [xs ([]billing.Invoice [(billing.Invoice 7)]) "
                 "batch (billing.Batch xs)] (report.summarize add 4 batch))", "11")
    print("REPL adapter edits, redefinition and generic collection operations passed.")


def compare(compiler, work, app):
    # Use the same three domain types and calls for both builds. Model an
    # assembled group in a disposable copy, with registration already consumed.
    main = app / "main.kvist"
    imports = ['(import identity "identity")', '(import model "model")',
               '(import sales "sales")', '(import billing "billing")',
               '(import users "userids")', '(import orders "orderids")']
    body = """(defn main []
  (let [u (model.User 1) o (sales.Order 2)]
    (println (identity.same-id? u (model.User 1))
             (identity.same-id? o (sales.Order 3)){})))"""
    main.write_text("\n".join(["(package main)", *imports, body.format("")]))
    assert run(compiler, "run", main).stdout.strip() == "true false"
    imports.append('(import invoices "invoiceids")')
    main.write_text("\n".join(["(package main)", *imports,
                               body.format(" (identity.same-id? (billing.Invoice 4) (billing.Invoice 4))")]))
    control = work / "group"
    shutil.copytree(app, control)
    algorithm = control / "identity/identity.kvist"
    algorithm.write_text("""(package identity)
(import users "../userids")
(import orders "../orderids")
(import invoices "../invoiceids")
(defn integer-id [n: int] -> int n)
(def entity-id (overload integer-id users.user-id orders.order-id invoices.invoice-id))
(defn same-id? [a: $T, b: T] -> bool (= (entity-id a) (entity-id b)))
""")
    for name in ["userids", "orderids", "invoiceids"]:
        path = control / name / "adapter.kvist"
        path.write_text("".join(line for line in path.read_text().splitlines(True)
                                if not line.startswith(("(import identity", "(identity.implement"))))
    for label, directory in [("A", control), ("B", app)]:
        generated = work / (label + ".odin")
        env = dict(os.environ, KVIST_CACHE_DIR=str(work / ("cache-" + label)))
        start = time.monotonic()
        run(compiler, "build", directory / "main.kvist", "--out", work / label,
            "--generated", generated, env=env)
        elapsed = time.monotonic() - start
        assert run(work / label).stdout.strip() == "true false true"
        size = generated.stat().st_size + sum(f.stat().st_size for f in
                    (work / (label + ".odin.packages")).rglob("*.odin"))
        print(f"{label} generated {size} bytes, one cold build took {elapsed:.3f} s")
    # A real use of a library helper requires the reverse dependency.
    for directory in (control, app):
        path = directory / "userids/adapter.kvist"
        source = path.read_text().replace("value.id", "(identity.integer-id value.id)")
        if directory == control:
            source = source.replace('(import domain', '(import identity "../identity")\n(import domain')
        path.write_text(source)
    run(compiler, "run", control / "main.kvist", failure="cyclic source import")
    assert run(compiler, "run", main).stdout.strip() == "true false true"
    print("The reverse dependency fails with A and succeeds with B.")


def verify(work):
    # Negative tests edit the copied declarations, never the checkout.
    shutil.copytree(ROOT / "src/kvist", work / "library")
    os.environ.update(KVIST_ROOT=str(work / "library"), KVIST_CACHE_DIR=str(work / "cache"),
                      TMPDIR=str(work) + os.sep)
    os.environ.pop("KVIST_NO_COMPILE_CACHE", None)
    compiler = work / "kvist"
    run("odin", "build", "src/cli/kvist", "-define:KVIST_EXPERIMENTAL_EXTENSIONS=true",
        "-out:" + str(compiler))
    app = work / "experiments/static-extensions"
    shutil.copytree(HERE, app, ignore=shutil.ignore_patterns("*.py", "__pycache__"))
    ops = Path("examples/coverage/packages/overloadops")
    shutil.copytree(ROOT / ops, work / ops)
    test_import_snapshots(compiler, work)
    test_application_edits(compiler, work, app, run)
    test_generated_calls(compiler, work, run)
    test_native_edits(compiler, work, run)
    test_constraints(compiler, work, app, run)
    run(compiler, "test", app / "capacity/main.kvist", "--track-memory", "--ownership-audit")
    test_dispatch(compiler, work, app, run)
    test_implicit_core(compiler, work, app)
    test_ledger(compiler, work, app)
    test_access(compiler, work, app)
    test_stdlib(compiler, work, app)
    test_reduction(compiler, app)
    test_push_source(compiler, work, app)
    test_derived(compiler, work, app)
    test_protocol_surface(compiler, work, app)
    test_window(compiler, work, app)
    test_packages(compiler, work, app)
    test_mapping(compiler, work, app)
    test_renamed_operations(compiler, work, app)
    test_associated_results(compiler, work, app)
    test_mapping_cache(compiler, app)
    test_operation_contracts(compiler, work, app)
    test_protocols(compiler, work, app)
    test_new_operation(compiler, app)
    assert run(compiler, "run", "examples/collections/unaliased-arr-import.kvist").stdout.strip() == "300"
    test_forwarding(compiler, app)
    test_selection_cache(compiler, app)
    compare(compiler, work, app)
    main = app / "main.kvist"
    # Load identity transitively before its direct import in the REPL.
    main.write_text("""(package main)
(import "kvist:coll" :as accessops :refer [count nth])
(import access "access/adapter")
(import accessreport "access/report")
(import accessstream "access/stream")
(import search "search")
(import identity "identity")
(import model "model")
(import users "userids")
(import "operations" :refer [map filter reduce])
(import billing "billing")
(import batches "invoicemap")
(import report "report")
(defn render-invoice [x: billing.Invoice] -> int x.serial)
(defn render-number [x: int] -> int (+ x 1))
(defn render-data [x: Data] -> Data {:n x})
(def render (overload render-invoice render-number render-data))
(defn keep? [x: int] -> bool (> x 1))
(defn add-number [acc: int, x: int] -> int (+ acc x))
(defn add-invoice [acc: int, x: billing.Invoice] -> int (+ acc x.serial))
(def add (overload add-number add-invoice))
""")
    test_repl(compiler, main, app / "userids/adapter.kvist")


if __name__ == "__main__":
    if not __debug__:
        raise RuntimeError("Run without -O so verification assertions are enabled")
    with tempfile.TemporaryDirectory(prefix="kvist-ext-") as tmp:
        verify(Path(tmp).resolve())
