# Invoice totals by currency

Run the [comparison](verify.py) with a local Vev checkout containing
`3d8eacf1` and a Kvist compiler built from this tree.

```sh
python3 -Bu experiments/functional-vev/invoices/verify.py --vev ~/Projects/vev --compiler ./kvist
```

In a private archive, the verifier runs Vev's nine collection tests,
replaces the summary with [a keyed fold](summarize.kvist.in) and runs
them again. Both versions stream a join of accounts and invoices.
The new version calls `(coll.keyed charge add! (addr result) rows)`.
The step can skip a paid invoice, count an incomplete line without
creating a currency entry, or reject the entire report. A step in
`coll.by-key!` would always write an entry. Currency strings borrow
the database until the caller deletes the report's map.

A [tenth test](measure.kvist.in) counts offers immediately before the
join calls its step. The ordinary report visits all seven invoices,
keeps two currencies and counts two incomplete lines. An invalid
payment flag on invoice 302 stops at the sixth offer. The report then
contains neither the preceding totals nor the previous missing count.

On macOS arm64 with standard Kvist `8d044e1f` plus the keyed library
and Odin `dev-2026-09:a2fb372b7`, both versions passed in debug and
optimized builds with memory tracking. Both inputs took one allocation
and 448 peak bytes through the context allocator, with zero live bytes
after map deletion. The measurement excludes database setup and query
selection. The check compares the two implementations on each build
without fixing a platform-specific map size.

The original `keep` transducer expresses skipping directly. The keyed
version carries an extra flag on each charge to preserve that behavior.
This comparison establishes equivalent results and storage on the
fixture. It gives no performance reason to change the Vev implementation.
