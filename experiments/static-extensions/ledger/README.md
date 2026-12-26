# Which invoices were still open?

Build the experimental compiler and run the [example ledger](sample.edn)
from the repository root on a 64-bit host.

```sh
work=$(mktemp -d)
export KVIST_ROOT="$PWD/src/kvist"
odin build src/cli/kvist -define:KVIST_EXPERIMENTAL_EXTENSIONS=true -out:"$work/kvist"
ledger=experiments/static-extensions/ledger
"$work/kvist" build "$ledger/main.kvist" --out "$work/ledger"
"$work/ledger" "$ledger/sample.edn"
"$work/ledger" "$ledger/sample.edn" --limit 2
```

The [full report](sample.txt) shows five open invoices worth 39,280 in
minor units. Invoice 12 has two payments, including one on the cutoff
date. Invoice 15 was paid the following day, so it is still open. Nord
overpaid invoice 11 by 1,000. The report keeps that credit separate from
Nord's open balance of 10,250. Across the ledger, billed minus received
equals open balance minus credit.

## File and output

Use one currency and integer minor units throughout. Each amount is
between 1 and 1,000,000,000,000 inclusive. A file contains one EDN map.

```clojure
{:as-of "2026-12-31"
 :invoices [{:id 1 :customer "Nord" :due "2026-12-30" :amount 10000}]
 :payments [{:id 1 :invoice 1 :paid-on "2026-12-31" :amount 3750}]}
```

* Dates are Gregorian calendar days written as YYYY-MM-DD, years 0001
  through 9999. Include every invoice to be considered in the snapshot.
  The example has no issue date. The cutoff applies to payments.
* Invoice and payment IDs are positive integers, unique within each vector.
  Every payment must reference an invoice, including payments after the
  cutoff. The file may list records in any order. Extra fields are ignored.
* Customer names are nonblank strings without control characters or line
  separators. Grouping uses exact spelling. The tab-separated customer
  rows are sorted by name. Only customers with open invoices appear there.
* Due today and due later are current. The age columns give balances for
  1–30, 31–60 and 61 or more days overdue. Settled counts exact payments.
  The oldest overdue invoices come first, with ties broken by invoice ID.
  `--limit` defaults to 5. Zero hides that section. It never limits the
  balances or the separate list of credits.
* The [EDN reader limits](../../../docs/data.md#edn-diagnostics-and-reader-limits)
  include 8 MiB per file and 65,536 items per vector. The amount and row
  bounds keep aggregate amounts in signed 64-bit range. Invalid files exit
  with status 1 before any report is written. A semantic error points to
  a one-based row in the relevant vector. Usage errors exit with status 2.

## How the collections fit together

[Input](input/input.kvist) validates the document and fills native
[records](model/model.kvist). Customer strings borrow the document until
[the command](main.kvist) finishes. [Reconciliation](balance/balance.kvist)
uses two ID indexes, maps each invoice to a fresh row and sorts those rows.
It leaves the input arrays unchanged.

[Open](outstanding/outstanding.kvist) wraps a slice of rows. Its cursor
skips settled invoices and credits. The adapter derives reduction from
`defiter`. A direct import opts the command into the adapter. No additional
collection import is needed to call `map`, `reduce` or `group-by`.

```clojure
(defn ageing [open: $C] -> Ageing
  (reduce add-open (zero Ageing) open))
```

[This function](report/report.kvist) takes only open rows. The command
calls it on the whole view and again on each native customer bucket from
`group-by`. The compiler generates two concrete procedures. The view
borrows existing storage. Grouping allocates a map and copies the open
rows into dynamic arrays. The command releases each bucket and the map.

```clojure
(into [dynamic]model.Row
  (comp (filter report.overdue?) (take limit))
  open)
```

This pass stops pulling rows once it has enough overdue invoices. The
report still reconciles and sorts the full input and computes all totals.

## Verification

Run `python3 experiments/static-extensions/verify.py` from the repository
root. The verifier builds a separate compiler and copies the application.
It checks the transcript, generated receiver types, invalid inputs, exit
codes and output limits. It also runs the file processing function under
the test allocator on success and failure.

For a shorter run, use the compiler built above.

```sh
for suite in input balance view report; do
  "$work/kvist" test "$ledger/$suite-tests/main.kvist" --track-memory --ownership-audit
done
```

The [input tests](input-tests/main.kvist) cover dates, limits and error
locations. The [balance tests](balance-tests/main.kvist) compare 35 small
ledgers with independent payment scans and ranks. The [view tests](view-tests/main.kvist)
count callback calls and allocations. The [report test](report-tests/main.kvist)
checks each age boundary and the balance equation. See the
[implementation notes](../../../docs/implementation-results-2026-12-25.md#ledger-application)
for ownership diagnostics and open questions.
