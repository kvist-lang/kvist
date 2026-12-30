# A second descriptor and a second owner

A descriptor can be copied and its contents read while a single owner
keeps the allocation alive. The lifetime analysis at `6e2d76d7` cannot
always tell when that happens. These examples keep the actual releases
and the compiler's evidence separate.

Run the driver from the repository root.

```sh
python3 -B experiments/data-integer-ranges/generated/vev/call-ownership/verify.py \
  --compiler ./kvist --vev ~/Projects/vev
```

Omit `--vev` to run just the [small cases](main.kvist) and
[invalid controls](invalid/main.kvist). The driver compiles the invalid
cases without executing them. They read string bytes after their owning
array has been drained and an index after its database has been
destroyed. Each produces a definite KVO003. A future improvement to
how Kvist handles borrowed descriptors should preserve both warnings.

## Serializing collection elements

In Vev `2dce405c`, `edn_text.kvist` lines 2912, 2930 and 2948 append
`item-text` to `owned-parts` after appending it to `parts`. Kvist treats
the first append as a transfer. The second triggers KVO003. Both
arrays contain descriptors for the same bytes. The renderer concatenates
them before freeing each string once via `owned-parts`, then deletes both
arrays. The small case checks the addresses and keeps the concatenated
result alive after both arrays are gone.

Every entry in these three branches, including punctuation, is also in
the ownership list. In an isolated archive we kept just `parts` and
freed its elements after concatenation. The [application tests](vev/main.kvist)
checked vector, set and map output under memory tracking. Only the
three KVO003 disappeared. A renderer mixing borrowed and owned strings
would still need to distinguish them.

## Querying an empty database

There are two separate decisions at `query_dispatch.kvist` lines 439–450.

- `build-db` stores the input array in its `datoms` field. Deleting
  `empty-datoms` at line 444 uses the old handle. Deleting
  `empty.datoms` instead removed only that definite KVO003. The small
  test exercises both versions with allocated storage. The edit in
  the application archive is compile-only.
- At line 443 the caller passes the DB to `q-query-with-sources-and-fns`,
  which projects the result of the profiled query. For example, query
  validation can go through `query-clause-db` to `source-db-lookup`
  in `query_resident_clause.kvist` at line 611. That last procedure
  returns the input DB for both the primary source and a miss. A named
  match returns the other source's DB. These are copies of the records.
  The [address checks](vev/main.kvist) use allocated indexes and release
  each allocation once after all three lookups.

At `01def979` the [small lookup](main.kvist) triggered two KVO008
warnings and the later deletes triggered two conservative KVO003.
Both exits return the same DB and its caller only reads it. The
[returned record proof](../../../../../docs/ownership.md#reading-a-returned-record)
removes those four warnings. The old datoms handle and the second
string append still trigger KVO003. Both exits pass memory tracking.
The application
test separately exercises the query on an empty DB and the caller's six
explicit index deletes. Empty arrays can have no allocation, which is
why the small case also tests allocated indexes.

To identify the source of the warnings the driver replaces just the two
direct DB returns in `source-db-lookup` with zero records. This changes
query semantics and is **compile-only**. It removes exactly 13 KVO008
on line 443 and six conservative KVO003 on lines 445–450. The warning
on 444 stays. This comparison identifies the evidence behind the
diagnostics. It cannot establish that every query path borrows the DB.

### Why the full lookup still needs analysis

The real lookup can also return `source.db` from a loop. Its 15 call
sites include a further return in `query_relation.kvist:587` and a
reassignment in `runtime.kvist:744`. A short path through
`query_resident_clause.kvist:707` passes the selected DB to
`append-bindings-after-clause-profiled!` at line 662. That function
constructs a scan whose index view refers to database storage. The
scan destructor at line 753 releases a separate allocation. Proving
this pattern requires following the lifetimes of individual fields
through another function. The immediate read proof does not cover it.

## Isolated comparisons

Each row starts from the same Vev archive. The counts include only
warnings in `src/vev` for a direct import. The additional consumer calls
in the test file can produce warnings of their own.

| Variant | Upstream warnings | Verification |
| --- | ---: | --- |
| Original | 495 | Four tracked tests |
| One serializer array | 492 | Same four tests |
| Delete through the DB field | 494 | Compile only |
| Replace the two DB returns | 476 | Compile only |

The driver compares warning locations, categories, confidence and text.
All three reduced tests also passed with both spellings of the datom
cleanup. All application edits are confined to the temporary archive.
