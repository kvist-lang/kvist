# Invoice changes as values

Run this self-contained Vev example from the Kvist checkout.

```sh
./kvist test experiments/functional-vev/transactions/main.kvist --track-memory --ownership-audit
```

The [invoice package](invoices/invoices.kvist) returns a fresh array for
each draft or group of edits. Its words point to string literals. The
[consumer](main.kvist) checks four behaviors.

- Combining a draft with itself copies the entries into independent storage.
- Flattening two groups keeps both invoice order and edit order. Each
  temporary array can be freed as soon as its group finishes.
- A three-edit limit stops inside the second group. A third invoice would
  trigger a panic. Memory tracking also covers this early exit.
- The amount reader returns a value and a presence flag. Both `into` and
  `transduce` skip the absent value. The collected amounts retain zero.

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
