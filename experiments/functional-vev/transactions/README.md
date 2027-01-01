# Invoice changes as values

Run this self-contained Vev example from the Kvist checkout.

```sh
./kvist test experiments/functional-vev/transactions/main.kvist --track-memory --ownership-audit
```

The [invoice package](invoices/invoices.kvist) returns a fresh array for
each draft or group of edits. Its words point to string literals. The
[consumer](main.kvist) checks six behaviors.

- Combining a draft with itself copies the entries into independent storage.
- Flattening two groups keeps both invoice order and edit order. Each
  temporary array can be freed as soon as its group finishes.
- A three-edit limit stops inside the second group. A third invoice would
  trigger a panic. Memory tracking also covers this early exit.
- The amount reader returns a value and a presence flag. Both `into` and
  `transduce` skip the absent value. The collected amounts retain zero.
- A transform copies the initial draft even when the source is empty
  or the pipeline takes zero items. The quota applies to new edits.
- A decision keeps its result after the temporary prefix is released.
  Both the two-argument and the transformed `into` run inside a record.

## Replay the Vev transaction suite

From the Kvist checkout, use a compiler and standard packages from the
same revision.

```sh
python3 -Bu experiments/functional-vev/transactions/verify.py --vev ~/Projects/vev --compiler ./kvist
```

The [driver](verify.py) exports Vev `72fb0494` to a temporary directory.
It runs all eight transaction tests with memory tracking on each edit.
First it checks the original fixed pair returned by `deactivate`. Then
it uses a fresh dynamic array for each contribution to the indexed
selection. Next it gives `exchange`, `rename` and `deactivate` the shared
return type `(def Tx (dynamic v.Change))`. It then exports `Tx` from the
package that defines `Change`, uses it in `v.tx` and `v.conj`, and writes
the selection as `(into v.Tx (comp (map .id) (mapcat deactivate)) active)`.
Finally it restores both files and repeats the tests with the same cache.
No Vev checkout is edited.

## Thread into an existing transaction

```sh
python3 -Bu experiments/functional-vev/transactions/verify_seeded.py --vev ~/Projects/vev --compiler ./kvist
```

This [replay](verify_seeded.py) uses Vev `12632bae`, which exports `v.Tx`.
It adds [one test](seeded.kvist.in) to a temporary copy of the original
suite. Both `(->> ids (mapcat deactivate) (into seed))` and
`(->> ids (into seed (mapcat deactivate)))` keep the prefix, including
duplicate changes. The test covers IDs, entity slices, indexed selections
and empty input. It edits the result to check that the original survives
and relies on automatic cleanup for every transaction.

## Close an account and deactivate its members

```sh
python3 -Bu experiments/functional-vev/transactions/verify_network.py --vev ~/Projects/vev --compiler ./kvist
```

The [network replay](verify_network.py) uses Vev `226dafe9`. It checks
the original nine tests, a temporary prefix passed to two-argument
`into` inside a record, and both ways to thread a selection into a
transaction. It restores the original test file and runs it again.

```clojure
(defn deactivate [member: raw.Entity] -> v.Tx
  (v.tx [member u.active false]))

(defn close-account [account: raw.Entity members: q.Entities] -> Decision
  (Decision (->> members (mapcat deactivate) (into (v.tx [account a.closed true])))
            account.id))
```

A change made from an entity carries its source database identity.
The replay checks both members and verifies that applying their changes
to the next database version fails. It also removes the explicit cleanup
of the grouped transaction in `pair` to exercise automatic cleanup.

## Evaluate a grouped edit once

The [report replay](verify_reports.py) uses Vev `36bc6f14`. The adapter
must use the same entity in the edit and in the transaction it constructs.
The tests count evaluations of that entity and check that a failed group
leaves it unchanged.

```sh
python3 -Bu experiments/functional-vev/transactions/verify_reports.py --vev ~/Projects/vev --compiler ./kvist
```

First run the pinned source. Then take the counter's address directly
inside the argument block. Move the entity binding outside the call and
exercise both `try` and an ordinary two-result binding. Finally remove
the `Edit` record and pass `(v.tx ...)` directly to a `[]v.Change`
parameter. The caller owns the transaction while the reader borrows
its slice. Restore the original files in the private
archive and run the same tests with the warm cache. Each pass checks
both debug and optimized builds with memory tracking. The known
`KVO008` at `durable/pages/read.kvist:53` remains visible to the check.

## Reusing a transaction-local name

In a private archive of Vev `55c0796b`, change the first transaction
in `conditions-do-not-create-or-resolve-new-people` in
`reports/publication.kvist` to use the same local as the second.

```clojure
subject (v.tx :locals [person] [person u.email "new"] (v.expect-absent person u.email))
target (v.tx :locals [person] [person u.email "new"] (v.expect f.account a.owner person))
```

On Kvist `8d044e1f`, flattening the two initializers declared `person`
twice in the same Odin block. With standard Kvist `0a2f2548`, the two
fresh transaction arrays leave their own blocks and each has one outer
owner. All 30 tests in `reports/main.kvist` passed in debug and optimized
builds with memory tracking. The known page warning remained. The
[standalone regression](../../../examples/coverage/packages/ownership-transfer-tests.kvist)
also checks an early return and explicit cleanup. Results that might
point into an inner local still need the backing storage in the outer
scope. Use distinct local names for those cases.

## Keep the originating database on grouped edits

The [bound subject](bound.kvist.in) wraps an entity in a by-value
`:using` field. The callback gives the wrapper itself to `v.tx`.
It must produce an edit bound to the original database. Passing the
numeric ID alone would lose that information. A second callback wraps
the attribute in another `:using` record. The two resulting changes
must compare equal, including the field declaration and assigned value.

```sh
work=$(mktemp -d)
git -C ~/Projects/vev archive 5c0858bdb443d9fc5b13542323cf442cf59a166b experiments/functional | tar -xf - -C "$work"
cp experiments/functional-vev/transactions/bound.kvist.in "$work/main.kvist"
./kvist run "$work/main.kvist" --ownership-audit --generated "$work/edit.odin"
```

Expect `1 123 true true` for the count, subject ID, source equality
and bound kind. Each generated loop releases its temporary transaction
once. The [compiler tests](../../../tests/compiler_mapcat_handles_test.odin)
also exercise ambiguous promotions and callbacks that would retain
borrowed text. Only a unique by-value path can justify the projection.
