# Traversing nested reductions

An account can supply its invoices through a reducing step. A report
can then stop at the first unpaid invoice across all accounts.

```clojure
(transduce (comp (mapcat issued-to) (filter unpaid?) (map .id) (take 1))
           + 0 accounts)
```

The [Vev example](vev/collections.kvist.in) checks the lookup status in
`issued-to` and returns a `q.Entities` value. Each inner reduction feeds
the next step directly. The invoice rows stay in their original snapshot.
The outer and inner reductions share the result, quota and completion
signal. With no match this example returns the initial value, zero.

## Run the standalone tests

```sh
export KVIST_ROOT="$PWD/src/kvist"
odin build src/cli/kvist -warnings-as-errors -out:./kvist
./kvist test experiments/mapcat-reducible/main.kvist --track-memory --ownership-audit
```

[Groups and Children](rows/rows.kvist) expose only `coll.Reducible`.
The [tests](main.kvist) count actual visits. They cover empty groups,
a zero quota, a final rejected item, `take` on either side of `mapcat`,
nested expansions, a saved index, array cleanup, cursor disposal and a
final partial batch. The `reduced` test also measures allocations inside
the reduction. It visits three children in two groups and allocates
nothing during traversal.

## Replay the invoice query

```sh
python3 -Bu experiments/mapcat-reducible/vev/verify.py --vev ~/Projects/vev --compiler ./kvist
```

The [driver](vev/verify.py) extracts Vev revision `0f284fcd` in a
temporary directory. It runs the nine collection tests, adds two tests
and runs all eleven with allocation tracking. The first comparison
uses Vev's existing `referrers-many` join as the reference for five
ordered invoice IDs, including a gap for an empty account. The second
checks that the reduction visits only the first account and invoices
410 and 411. The paid invoice is skipped and invoice 411 ends the query.
