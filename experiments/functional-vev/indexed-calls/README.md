# Indexed lookups and a shared reverse lookup

From the Kvist checkout, with Odin on `PATH` and Vev commit
`8937648b5424493389bda934a39adeb4264e4db1` available locally, run

```sh
python3 -Bu experiments/functional-vev/indexed-calls/verify.py \
  --vev ~/Projects/vev --compiler ./kvist
```

For an installed compiler, add `--library` with its installation root.
The [driver](verify.py) archives Vev into a temporary directory and
combines the two `referrers` functions under one overload. It runs
the 10 network tests and 9 collection tests with memory tracking in
debug and optimized builds.

The driver also checks `kvist lifetimes FILE --calls` at the original
source locations. The `group` row names the symbol emitted for Odin.
The `signature` row identifies the member that determines the result
types. The next protocol call must use the corresponding implementation.

| Suite | Lookup and result | Protocol use |
| --- | --- | --- |
| Network | `v.get` on `ids[(v.local "account")]` returns an entity. `v.referrers` returns entities. | `count` calls `size` through `Counted`. |
| Collections | `v.referrers` on a user returns accounts. The same call on those accounts returns `Incoming`. | `into` calls `expand` through `Reducible`. |
