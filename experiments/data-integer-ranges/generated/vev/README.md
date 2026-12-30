# Triage ownership warnings at the Vev boundary

From the repository root, use a local checkout containing Vev
`2dce405cecddb41ad7b87f5dd9276ca31c97fc1e`. The [driver](verify.py)
stages the pinned sources in a temporary directory. It runs the
[contact boundary](../README.md#datalog-boundary) and rejects ownership
warnings outside the original Vev packages.

```sh
here=experiments/data-integer-ranges/generated/vev
python3 -B "$here/test_report.py"
python3 -B "$here/verify.py" --vev "$HOME/Projects/vev" --ownership-report /tmp/vev-ownership.json
```

The report contains the Vev revision, totals, counts by category and
individual diagnostics sorted by relative file position. A position
includes the column. Several fields can have warnings at the same call,
and a position can appear in several categories. Only diagnostics
explicitly marked conservative contribute to that count. Keep the compiler
revision with each report. Use `--compiler PATH` to compare local builds.

## Baseline on 29 December 2026

At Kvist `43f96de5` on macOS arm64 with Odin `dev-2026-09:a2fb372b7`,
two separate stagings produced identical reports.

| Category | Warnings | Conservative | Positions |
|---|---:|---:|---:|
| KVO002 unreleased local | 5 | 0 | 5 |
| KVO003 use after transfer | 164 | 50 | 67 |
| KVO004 overwritten before cleanup | 16 | 0 | 16 |
| KVO008 automatic cleanup unproven | 420 | 420 | 312 |
| All | 605 | 470 | 396 |

The two [reduced tests](#run-the-reductions) below passed with explicit
cleanup under memory tracking. These results describe the reduced cases.
The original functions have additional branches and ownership obligations.

### Replacement through a pointer

At `query_input.kvist:459:37` and `query_relation.kvist:564:39`, KVO003
names six fields each. The call to `relation-column-add!` can convert a
column to mixed storage. In `query_relation.kvist:443–465` the conversion
deletes the previous arrays and assigns replacements through the pointer.

In [one field](replacement/main.kvist) the generated Odin deletes the
original array, assigns a fresh array of length two, reads that length
and releases the replacement once. The baseline reports KVO003 on both
the read and the release. Omitting the release still reports KVO003 and
the generated procedure lacks cleanup for the new allocation. A fix must
keep the replacement owned and schedule cleanup when needed. Removing
the assignment instead leaves a consumed field and must retain a diagnostic.

### A fast result or a freshly built fallback

217 KVO008 warnings concern field ownership across returns and mutations.
Calls to `query-relation-dedupe-step` and `query-relation-join` account
for 17 each. Both can return a successful temporary or clean it up
before building another result.

In the [reduction](fallback/main.kvist), the generated Odin returns the
first row on success. On failure it deletes the first array before
constructing a second one. Both returns own the array. The baseline
reported KVO008 at both calls. The [second set of checks](fallback/README.md)
follows the chosen result slot and tests the two paths separately.

### An unreleased final buffer

In `query_input.kvist:268:22`, KVO002 points to `current`. Generated
Odin deletes the old buffer on each loop iteration and assigns the next
one. The final traversal copies elements into the output and leaves the
last buffer without a delete. Review the allocation context and final
buffer lifetime in the application before dismissing this warning.

## Run the reductions

These checks need a standard Kvist executable, with no Vev checkout.

```sh
here=experiments/data-integer-ranges/generated/vev
python3 -B "$here/replacement/verify.py" --compiler ./kvist
python3 -B "$here/fallback/verify.py" --compiler ./kvist --require-clean
./kvist lifetimes "$here/fallback/main.kvist" --locals
```

The [replacement driver](replacement/verify.py) compiles the invalid
consume-only control and checks for KVO003. It never executes that
control. It tests explicit cleanup and runs automatic cleanup under
memory tracking once the replacement warning clears. Add `--require-clean`
to require clean diagnostics on both valid variants.

## After the first candidate changes

The same Vev snapshot now produces 608 warnings at 399 positions, 473
conservative. Comparing sorted reports identified three extra conservative
KVO008 warnings in `src/vev_app/app.kvist` at 706:7, 718:7 and 731:7.
Each is a query inside `with-db-lock`. Kvist now plans ownership for the
generated procedure that evaluates such an expression and returns its
value. Every other diagnostic matched the baseline.

Run the replacement driver with `--require-clean` on this compiler.
Explicit and automatic cleanup both pass memory tracking with no KVO003.
The consume-only control still reports KVO003. The proof needs a fresh
assignment immediately after each deletion. It cannot yet pair the
grouped deletions and later assignments in the original column conversion.
At `233d5ebe` the separate fallback example still gave two KVO008 warnings.

## After the guarded return changes

Seven positive variants pass without ownership warnings, including two
attempts inside one guard and a freshly allocated slice. In the original
reduction, `--locals` reports acquisition at 14:20, transfer at 15:24 and
deletion at 16:13. Only the miss reaches the deletion. Four negative
controls still report KVO008. Both invalid returns also report KVO003.

The full application has a harder producer. For example, in
`query_resident_rule_memo.kvist`, `query-relation-dedupe-typed` can
return an empty relation, build one through a pointer or delete an
intermediate relation and then return an empty one. The caller needs
a contract for every field on every one of those exits. The reduced
case establishes the caller side with a simpler producer.

## Check the producer and grouped replacements

```sh
here=experiments/data-integer-ranges/generated/vev
python3 -B "$here/producer/verify.py" --compiler ./kvist
python3 -B "$here/verify.py" --compiler ./kvist --vev "$HOME/Projects/vev" \
  --trace-producer --ownership-report /tmp/vev-ownership.json
```

In the [producer](producer/main.kvist), a skipped attempt and a failed
fill both return a newly allocated empty row. Only the failure abandons
a partial row. The driver removes the two explicit releases in a second
run. It checks that the compiler materializes the empty result before
deleting both fields of the partial row, leaves both fields live on
success, and releases the returned row on a miss. It compares the branch
conditions in `--locals` to the actual deletes in Odin. Both runs check
the returned values and six caller deletes with memory tracking.

The [grouped reset](replacement/grouped/main.kvist) replaces three
arrays in a different order from their deletion. The test covers both
the early return and the reset. The [compiler controls](../../../../tests/compiler_record_producers_test.odin)
include stale views, incomplete writes and a private helper that changes
from a scalar store to a destructive operation.

The optional trace runs **after** collecting the ordinary Vev report.
It compares [package context](../../../../docs/tooling.md#inspect-package-context)
for `query_resident_rule_memo.kvist` under direct file inspection and
`--directory`. The former excludes the import in `core.kvist` at 3:1.
This leaves `arr.push!` at 940:8 without a macro definition and checking
its nested result fails at 940:62. The trace uses `--directory` to
include that import without creating an entry point or changing any
source file. For each of five fields of `deduped` at 697:9,
the test checks deletion at 701:30 on failed append and transfer at
703:13 on success. The earlier skip at 695:9 reaches neither operation.

The ordinary report is identical to the one at `7e5aa159` with 608
warnings at 399 positions. Vev's actual column conversion moves an
already populated buffer, and its typed columns contain further owned
storage. Neither is covered by the shallow grouped reset.

## After transferring a populated column

Run the producer driver above to check two additional cases. The
[moved buffer](replacement/moved/main.kvist) starts with the existing
row count as capacity. A loop fills the fresh array before the old
fields are deleted. The pointer helper moves that local into one of
the fields and allocates the others directly. At `ee112298` this
reduction produced six KVO008 and eight KVO003 warnings and leaked
64 bytes on macOS arm64. The new compiler releases the three live
fields at the caller and leaves the transferred local alone. The
[controls](../../../../tests/compiler_replacement_buffers_test.odin)
check that a view of the original buffer becomes stale and that
aliased, previously released, borrowed or deferred locals cannot
establish a replacement.

The [nested example](producer/nested/main.kvist) builds two columns
and then fails. The explicit destructor frees the items of each column
before freeing their container. Skipping the operation and completing
it successfully also run under memory tracking. This test keeps the
destructor explicit because the compiler cannot infer arbitrary deep
cleanup from an array of records.

Against Vev `2dce405c` the same report now contains 560 warnings at
393 positions, including 437 conservative warnings. The only differences
from `ee112298` were 36 fewer KVO003 and 12 fewer KVO008 warnings at
`query_input.kvist:458–462` and `query_relation.kvist:563–567`. Each
site reads, destroys or transfers the column after the conditional
conversion in `relation-column-add!`.

## A remaining warning about the final work array

At `query_input.kvist:268:22`, KVO002 names `current`. The loop releases
the previous work array before each reassignment. The final loop copies
the elements into `out`. The work array itself still has an owner.

Save this reduction as `main.kvist` and run
`kvist test main.kvist --ownership-audit --track-memory`.

```clojure
(package tests)
(import arr "kvist:arr")
(import t "kvist:test")
(defstruct Binding [n: int])
(defn bind [steps: []int] -> [dynamic]Binding
  (let [out (make [dynamic]Binding)
        current (make [dynamic]Binding)]
    (arr.push! current (Binding 42))
    (for [i steps]
      (let [next-current (make [dynamic]Binding)]
        (for [candidate current]
          (arr.push! next-current candidate))
        (delete current)
        (set! current next-current)))
    (for [candidate current]
      (arr.push! out candidate))
    out))
(t.deftest buffers
  (let [a (bind ([]int [])) :defer b (bind ([]int [1 2])) :defer]
    (t.is (= a[0].n 42))
    (t.is (= b[0].n 42))))
```

On macOS arm64 the test above intentionally fails with one KVO002
and two leaks of 64 bytes each. With zero iterations the allocation
comes from the initial append. With two iterations it comes from the
last append to `next-current`. Adding `(delete current)` immediately
before the final `out` clears the warning and both leaks. This measures
a reduction with plain elements. Verify the real binding payloads and
all exits before drawing conclusions about the full Vev function.

## Reassignment and live reports

Run the [four small tests](reassignment/main.kvist) from the repository root.

```sh
kvist test experiments/data-integer-ranges/generated/vev/reassignment/main.kvist --ownership-audit --track-memory
kvist lifetimes experiments/data-integer-ranges/generated/vev/reassignment/main.kvist --locals
```

`bind` includes the missing final delete. Its origins cover zero
iterations and the last assignment. `choose` replaces an untouched
descriptor. `take-first` passes two arrays by name to a helper that
deletes the unclaimed strings before the containers. The last test
resets a released array to an empty descriptor. These cases produced
one KVO004 and two KVO002 on `8e1e8668`. All four now pass with no
ownership warnings. The generated code for `take-first` can defer
`finish-columns` directly, with no extra cleanup guard for `moved`.

For Vev `2dce405c`, comparing the full contact report by location, code,
message and confidence gives 542 warnings at 375 positions. Four KVO002
and 14 KVO004 disappeared. There are two confidence changes and no
other differences from the 560-warning report.

| Site | Evidence |
| --- | --- |
| `pull.kvist` and `query_input.kvist` | Six and eight first writes respectively replace empty descriptors. Two later writes in `pull` at 230 and 233 follow an independent `when`. The compiler keeps them under `--ownership-audit`. |
| `transaction_validate.kvist` at 918 and 953 | After handing the array to a builder the code resets `out` to zero capacity. The reset has no storage of its own. |
| `storage_sqlite_db_snapshot.kvist` at 224 and 225 | `attrs` and `value-texts` are both released by deferred helpers. A moved flag controls individual string cleanup. Both helpers delete the array unconditionally. |

The [pinned binding test](binding/README.md) separates the final buffer
from allocations inside old candidates. The [transaction report test](snapshot/README.md)
separates 40 warnings about `after` from a leak of nine allocations
when resetting a populated connection. Both use isolated archives.

## Reading the sixth candidate report

Against `b51c71b3` the full contact went from 542 to 498 warnings.
The [query comparison](relation/README.md) accounts for all 44 removals.
Two callers already cleaned up the input query correctly. A read-only
procedure with a name referring to a music release had been treated
as a possible destructor. The direct import now has 495 warnings and
produces the same Odin as before.

The [binding driver](binding/README.md) accepts `--inspect` to compare
the storage paths before and after shallow cleanup, and `--nested` to
run seven more cases. Temporary edits to the application reduced 21
leaks to zero in those seven cases. Only one warning disappeared.
Use the memory checks as well as the report when evaluating a change.

## Reading the seventh candidate report

The same 498 warnings at 373 positions remain. A potential release can
leave storage live. Twelve KVO003 that previously assumed a release on
every path are now conservative. The report has 407 conservative
warnings in all. The [pinned comparison](relation/README.md) also checks
that the generated Odin stays identical.

The JSON report preserves each field. When the compiler points to a
cleanup condition, the warning has a `cleanup_guard` with its source
`location`, optional procedure name and the boolean `required` for
one path. The report counts 60 such warnings at 16 call sites
(`guarded_fields`) and ten distinct condition positions
(`guard_locations`). Group by condition to find related ownership
decisions. Do not count those groups as leaks.

For example, all 21 warnings at `index_storage.kvist:2824:34` trace
back to two conditions in `shared_index_log.kvist`. The
[reference count example](reference-count/README.md) runs both exit
paths and a retained copy. The [binding comparison](binding/README.md#compare-the-two-builders)
shows why an independently allocated array can still borrow its elements.
