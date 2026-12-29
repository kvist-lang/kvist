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
constructing a second one. Both returns own the array, yet KVO008
appears at both calls. A useful proof would follow the first result
slot and distinguish a return from the continuing path.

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
./kvist test "$here/fallback/main.kvist" --ownership-audit --track-memory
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
The separate fallback example still gives two conservative KVO008 warnings.
