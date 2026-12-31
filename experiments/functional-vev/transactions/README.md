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
