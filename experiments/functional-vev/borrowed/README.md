# Borrow an invoice, keep a message

An invoice can outlive edits to the account, but its text still belongs
to Vev's memory. [This consumer](main.kvist) calls the real
`billing.issue` and `billing.invoice` on an in-memory database. It reads
the invoice while the owner is live. When a caller needs text after
`v.close`, `message` renders the three strings and the numeric fields
into one independent string. The caller deletes that string on success.
A missing invoice returns `""` and `false` with nothing to release.

## Run

With Odin on `PATH` and a local Vev checkout containing
`d4464453a933eab3af161da06b8f95c85d904c96`, run from the Kvist root.

```sh
python3 -Bu experiments/functional-vev/borrowed/verify.py --vev ~/Projects/vev
```

The [verifier](verify.py) builds standard Kvist by default. To reuse a
build, append `--compiler /path/to/kvist --library /path/to/src/kvist`.
It uses `git archive` to stage the functional engine and invoice example.
All four tests run with memory tracking under `kvist test --ownership-audit` and again with Odin
`-o:speed` on the same generated code. The checkout and pins stay intact.

Importing `books.Row` also compiles the page reader. The runtime suite permits
the existing conservative KVO008 for its file handle at
`durable/pages/read.kvist:52:43` and rejects other ownership warnings.

## What the checks establish

| Operation | Evidence from the nested tracking allocator |
| --- | --- |
| Read invoice 300 and request a message for absent invoice 301 | No allocation calls through `context.allocator` for the reads, projections or miss. |
| Inspect the projected company, organization number and email | Each pointer is a live allocation and matches a fact of invoice 300. Equal literal text would fail this test. |
| Render invoice 300 | One additional live allocation. Formatting can grow its buffer, so this measures retained storage. |
| Close all revisions | Only the rendered string remains. Its address is still tracked and its contents match the expected invoice. |
| Delete the message | Zero live allocations and zero bytes. |

A separate test verifies that a missing term yields 14 days without
writing a fact, an explicit zero stays zero, and a present empty email
rejects issuance with `.EmptyEmail` and leaves the database unchanged.

## Project a captured delivery address

The [delivery reader](projection/projection.kvist) takes the presence bit
from `billing.invoice`. The same generic wrapper selects a string from
`InvoiceRecipient` and an integer from `Invoice`.

```clojure
(p.value-or invoice.recipient found "")
(p.value-or invoice found 0)
```

Kvist `189f0acd` passed the original three tests on this Vev revision.
It rejected the new adapter with `associated result 1 (value) must be
a concrete plain value, got string`.

The test issues invoice 300, then changes the user's email. Vev's existing
`fields.get` overload reports the new address on the later revision.
The protocol and the ordinary projection overload still return the
original address from the invoice. Both share its exact buffer. On a
miss the string result shares the supplied fallback's buffer.

The [compile-only clients](escape.kvist.in) use separately allocated
strings in the real recipient type. Both `compile` and `check` must
report KVO005 for reading the address after deleting its bytes through
either API and for reading a deleted fallback. Releasing only the
company name leaves the address valid. The verifier never runs these
clients.

The application still owns the database lifetime. A final check in the
temporary archive tries to register Vev's text lookup on its existing
`Scalar` protocol. The compiler rejects that adapter because the database
handle cannot identify the backing string. Keep the concrete overload at
that boundary and read the projected field while Vev is open.

## Reduce rows with borrowed text

The third test constructs real `books.Row` values with `billing.recipient`
while two revisions share a memory owner. It verifies that the company
points into a stored account fact. Two local protocols expose a boolean
and a number for each row.

```clojure
(def available-days (comp (filter available?) (map days)))
(transduce available-days + 0 rows)
(count-if available? rows)
```

The first account appears twice with the 14-day default and once after
an edit to zero. An unknown account contributes no row to the summary.
The three valid rows total 28 days. Both operations together allocate
nothing through `context.allocator`. The verifier checks the concrete
predicate and mapper calls in generated Odin. Only the scalar results
are needed after close.

## Keep the latest address per account

The [snapshot comparison](snapshot.kvist) reads three issued invoices
in order. Accounts 100 and 101 originally shared a delivery address.
The owner then changed it. Only account 100 received another invoice,
so its entry changes and account 101 keeps its original destination.

```clojure
(coll.by-key! delivery latest (addr borrowed) bills)
(idx.copy-into! delivery (addr owned) bills)
```

Both maps reserve two entries before measurement. The first fold stores
the addresses captured by Vev. It allocates nothing during the fold.
Delete that map before `v.close` and leave the strings to Vev.

The second call uses [`kvist:coll/text-index`](../../../src/kvist/coll/text-index)
to keep the addresses after close. The caller checks the boolean result
and calls `(idx.destroy! (addr owned))` to release the copies and map,
even on failure. Earlier successful writes remain in the table. The
borrowed addresses live in a separate map and still belong to Vev.

The hand-written replacement step on standard Kvist `ac254704` and the
shared library both allocate three copies and retain two. The test
checks that both buffers remain tracked after closing Vev, verifies
their contents, then destroys the index. No live bytes remain.

A second pass gives the next clone a one-byte arena. Copying the first
address fails. The call returns `false`, neither entry changes, and
requesting a second invoice would fail the test. Both entries are still
readable after close. This checks replacement in a reserved map. It
does not exercise map growth or infer a lifetime for a database handle.

The [application suite](../README.md#invoice-application-and-migration-reports)
covers migration and publication.

## Remove the temporary row projection

A newer application revision, Vev `d81decd5dc0cc75f67e01cfdfd805ff8103d7837`,
pins Kvist `5398c314`. In `examples/invoicing/periods/periods.kvist` it
introduces `Requested` and projects each row with `(map request)`. The old
compiler rejected a direct implementation with
`invalid implementation ready_p of available?: standard Kvist requires a plain struct receiver`.

Compare two copies with the same candidate from the Kvist repository.
The commands use a disposable directory and require a committed candidate.

```sh
work=$(mktemp -d)
git -C ~/Projects/vev archive d81decd5dc0cc75f67e01cfdfd805ff8103d7837 \
  examples/invoicing examples/release-board experiments/functional | tar -xf - -C "$work"
run_vev_check() {
  KVIST_ROOT="$PWD" KVIST_REVISION_OVERRIDE="$(git rev-parse HEAD)" \
    bash "$work/experiments/functional/check.sh" "$1"
}
run_vev_check invoicing
run_vev_check board-check
```

In the temporary copy remove `Requested` and `request`. Change both of
their adapter registrations and both parameter types to `books.Row`.
Read `x.recipient.days` in `row-days`. Leave `Captured` and the invoice
lookup alone. The recipient summary now uses the saved transformation
directly.

```clojure
(defn recipients [rows: []books.Row] -> Summary
  (transduce selected tally (Summary) rows))
```

Repeat `run_vev_check invoicing`. Both versions passed all 15 tracked
tests in debug and optimized builds and the process checks. The board
also passed its command and interactive checks. The comparison removes
a source-level projection. It makes no claim about elapsed time or
the number of record copies after optimization.
