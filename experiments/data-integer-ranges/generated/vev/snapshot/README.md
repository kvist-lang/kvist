# Who owns a live transaction's DB?

A successful live transaction gives the new DB to the connection.
Its report borrows that DB and owns the previous DB's containers.
The next successful transaction normally moves those same containers to
its own `db-before`. Closing that second report invalidates the first
report's `db-after` view, even if the first report remains open.

Run from the Kvist repository root with a local compiler. Omit `--vev`
for the single-buffer reduction alone.

```sh
python3 experiments/data-integer-ranges/generated/vev/snapshot/verify.py \
  --compiler ./kvist --vev ~/Projects/vev
```

The driver reads `src/vev` from Git at `2dce405c` into a temporary
directory. It requires no changes to the Vev checkout. Results below
use the compiler at `8e1e8668`. This probe imports Vev directly, so
its full warning count differs from the [contact benchmark](../README.md).

## Why the same DB appears twice

In `src/vev/transaction_validate.kvist` the first use of `after`
transfers storage. The compiler warns on the second use.

| Location | First use | Second use of `after` | KVO003 |
| --- | --- | --- | ---: |
| 178, reset | Store into `conn^.db` | Construct a report | 14 |
| 831, operations | Store into `conn^.db` | Call `tx-report-from-apply-result` | 13 |
| 987, datoms | Construct a report | Store into `conn^.db` | 13 |

The reset clones nine arrays and five maps. The builders for operations
and datoms take the existing datom log buffer as an argument and return
it in `DB.datoms`. Only the other thirteen fields appear in those
diagnostics. The driver checks each field and position.

`runtime_lifecycle.kvist:580` releases the DB containers only when
`report.ok` is true. It always releases `db-before` on success and
checks `owns-db-after` before releasing `db-after`. Failed transactions
borrow both views. Pure `with-ops` and `with-tx-data` move the result
out of a temporary connection and set the flag on success.
`notify-listeners!` gives each queue a separate `clone-tx-report`
with the flag set. `clone-db` in `core.kvist:2168` copies the containers
but shares strings and nested datom values. The test drains the queue
before `delete-resident-db` releases the final log's payloads.

## Two independent changes

[The pinned tests](pinned/main.kvist) compare buffer addresses across
a datom transaction, a listener notification and a second transaction
through the operations API. The listener can still read its copy after
the second report closes. A separate test resets a populated connection
to its own DB. Keeping the same payloads isolates container ownership.
Vev's existing reset test in `managed_ownership_test.kvist` starts with an
empty connection, so it has no previous buffers to lose.

| Temporary Vev source | All KVO003 | Listener test | Reset test under memory tracking |
| --- | ---: | --- | --- |
| Original | 128 | Pass | 9 leaks, 0 bad frees |
| Store once, read the report view through `conn^.db` | 88 | Pass | 9 leaks, 0 bad frees |
| Also transfer the old DB directly to `before` on reset | 88 | Pass | Pass |

The driver checks that the only warnings removed are the forty on
`after`. It requires the two expected memory failures and checks that
the third variant passes. For the datom path the store moves ahead of
report construction. All three paths now express the same order.

```clojure
(set! conn^.db after)
(Report :ok true :before before :after conn^.db)
```

The leak is independent. Reset currently binds `before` to
`(clone-db conn^.db)` before overwriting the connection. The report
later frees the clone, leaving the original buffers without an owner.
Binding `before` directly to `conn^.db` hands those buffers to the report.
This experiment covers the same-state reset. A general reset to unrelated
data also needs a policy for the previous and incoming datom payloads.

[The reduction](main.kvist) exercises both publication orders via the
driver, two listener copies and failed-report cleanup. Its three KVO003
disappear when reading through the owner. Four conservative KVO008 on
the listener copies remain because cleanup depends on report flags.
A negative test changes the reset report to claim ownership of the
same buffer stored in the connection. The driver compiles this case
into a separate directory to keep the generated Odin out of test runs.
It produces the same KVO003 as the original borrowed form. A blanket
exemption for report construction or pointer stores would hide that
conflict. Reading through the owner expresses where the view came from.
It does not enforce the flag or extend the view's lifetime. Keep the
compiler checks in place.

## Reset to unrelated data

[Two more tests](payload/main.kvist) replace a record containing
`1 :old ["Ada"]` with `2 :new ["Bo"]`. The attribute, vector, and
inner string each have their own allocation. The tests run on the
original pinned source with memory tracking.

```sh
python3 experiments/data-integer-ranges/generated/vev/snapshot/verify.py \
  --compiler ./kvist --vev ~/Projects/vev --payload-only
```

**The live report can close before reading the new state.** Each test
checks the relevant addresses while both owners are alive. The
retraction and addition in `report.tx-data` have their own copies.
The three addresses inside each DB datom follow a different rule.

| What can the caller release before reading the new state? | Result |
| --- | --- |
| Original input's containers with `delete-owned-db` | Pass. The connection adopts the shared payload and frees it once at shutdown. |
| Original input including its payload with `delete-resident-db` | Unsafe after an ordinary reset. The connection and queued listener share the input's three payload addresses. The test checks identity without freeing and dereferencing them. |
| Entire original input after rebuilding from `clone-owned-datom-slice` | Pass. The test checks that all three addresses differ, releases the temporary copy's containers, frees both original DBs and reads the new record. |

Both tests keep an explicit handle to the previous resident DB before
reset. They release it once the live report and any queued report have
closed. This compensates for the lost owner measured above. The listener
has its own DB containers but shares the old and new payloads, so its
queue must drain before either payload is released.

Both tests passed with no memory errors or ownership warnings in the
test file. This covers a one-row DB with distinct values. It leaves
open how a general API should handle overlapping histories, other
borrowers, and listeners retained across unrelated resets. Deep copying
the log here is a control for independence. It rebuilds the indexes and
does not establish that every reset should pay that cost.
