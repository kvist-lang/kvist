# Propagate a typed Vev lookup

The [two readers](main.kvist) take a `v.Text` or `v.Number` key and
propagate a missing value with `try`. Both keys use slot 7. The tests
distinguish a missing entity from present empty text and a recorded zero.

With Odin on `PATH`, run from the Kvist root.

```sh
python3 -Bu experiments/functional-vev/try-lookup/verify.py \
  --vev ~/Projects/vev --compiler ./kvist
```

The [driver](verify.py) uses `git archive` to extract Vev
`f70d79f96329885cf381e606d22d696701fc221d` into a temporary directory.
Only the added reader bodies change between the explicit pair baseline
and the `try` run. Both run on flat and persistent databases under
`kvist test --ownership-audit --track-memory` and again with Odin
`-o:speed` and memory tracking. The library defaults to `src/kvist`.
Use `--library` to point at the matching root for an installed compiler.

The reads allocate nothing through the context allocator. After both hits
and misses, the returned name must still point to the same live
allocation as a direct lookup. The test reads it before `v.close`.
Closing the owner must leave zero live allocations and zero bytes.

## Overloaded record readers

The [record example](records.kvist) reads an entity by ID, follows its
incoming links, and counts them. The first reader returns the entity
directly from `try`. The second binds a view containing a database
handle and uses it while the database is live.

```sh
python3 -Bu experiments/functional-vev/try-lookup/records.py \
  --vev ~/Projects/vev --compiler ./kvist
```

The [driver](records.py) appends the test to a temporary copy of Vev
`458ce458b20b6662dd42f284837cf6712996d071`. It uses the library's real
overloads and collection fixture. The two users have three and zero
accounts. An absent user returns `.Missing` and an ID below the user
range returns `.Invalid`. The second test follows accounts to
invoices through the other member of the same overload. It checks seven
invoices and the first and last IDs for one user, an empty result for
another and `.Schema` when the last link is missing. Both builds run the
18 existing tests and the two extra tests with memory tracking.
