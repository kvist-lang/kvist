# Outstanding balances from checked Vev entities

Run from the Kvist root with a matching standard compiler and library.

```sh
python3 -Bu experiments/callable/ledger/verify.py --vev ~/Projects/vev --compiler ./kvist
```

The [driver](verify.py) exports Vev `4c4371ea` to a temporary directory.
In its checked ledger, four uses of [defreader](../../../src/kvist/protocols/readers)
replace the separate declarations of each attribute type, constant and
`Callable` registration. The original reader bodies, schema validation
and eight ledger tests remain in place.

The [balances package](balances.kvist) takes a checked account and walks
its referring invoices. An invoice contributes only when the paid flag
is present and false and the amount is known. The same rule serves two
terminals and a [client](client.kvist.in) in a different package.

```clojure
(balance.preview account 1)
(balance.outstanding account)
(transduce balance.due + 0 (v.referrers account v.customer))
```

The limit counts amounts kept by the query. The first invoice has a
stored zero. A missing amount, an unknown paid flag and a settled invoice
are skipped. The last invoice adds 70. The full balance of two invoices
and 70 matches a separate reduction using explicit `v.read` calls.
Zero demand and an empty account both give an empty balance.

The client measures zero calls to `context.allocator` across the three
preview limits, two full queries, two `coll.some` lookups and the client
sum. The lookup uses `v.amount` directly on unfiltered rows. The first
stored amount gives `0 true` and an empty account gives `0 false`. This excludes
constructing and validating the database. After changing the final
invoice, the old and new accounts produce 70 and 110 respectively.
Both numeric summaries survive closing the memory owner. Read entities
and their text while the owner is live.

All ten tests run with memory tracking in debug and optimized builds.
The [compile-only control](invalid.kvist.in) uses `map` with a reader
returning both an amount and a presence flag. The diagnostic points
at `v.amount`. Use `keep` to skip a missing value or a typed function
to supply another policy. The [wrong source](wrong-source.kvist.in)
passes integers to the saved query. The diagnostic names `Entity`
and points to `balance.due` in the client.
