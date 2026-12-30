# Who owns the tuple candidates?

In Vev's `src/vev/query_input.kvist:268`, `bind-input-pattern` builds
a tuple one element at a time. The [plain-buffer reduction](../README.md#a-remaining-warning-about-the-final-work-array)
shows why `current` needs a final delete. A real `Binding` also owns
an array of variable bindings. Releasing the outer array leaves the
superseded rows' arrays behind.

Run from the Kvist root with a local Vev repository containing commit
`2dce405cecddb41ad7b87f5dd9276ca31c97fc1e`.

```sh
python3 experiments/data-integer-ranges/generated/vev/binding/verify.py \
  --compiler ./kvist --vev ~/Projects/vev
```

The driver extracts `src/vev` with `git archive` and edits only a temporary
copy. Each run imports the real library and runs the same [five tests](main.kvist)
with `--ownership-audit --track-memory`. The first two runs must reproduce
the expected memory failures. The last must pass.

## What each delete releases

| Test | Original leaks | Also delete final array | Also release old rows |
| --- | ---: | ---: | ---: |
| Empty tuple | 1 | 0 | 0 |
| One new variable | 2 | 1 | 0 |
| Two new variables | 3 | 2 | 0 |
| Conflict with an existing variable | 1 | 1 | 0 |
| Mismatched tuple width | 0 | 0 | 0 |

The three successful matches each lose one 320-byte outer buffer on
macOS arm64. The conflict produces no rows, so its final buffer never
grows. A width mismatch skips the tuple loop entirely. No run reported
a bad free. Adding the final delete removes only KVO002 at 268:22.
Releasing the old rows clears four more leaks without changing any
warning. The tracker attributes three of those allocations to
`clone-binding` and one to growth in `binding-store!`.

The two calls have deliberately different jobs. In the temporary
copy, the end of the tuple branch reads as follows.

```clojure
;; Inside the loop, after producing next-current.
(delete-bindings-shallow current)
(set! current next-current)

;; After the loop, the returned rows take over the items arrays.
(for [candidate current]
  (arr.push! out candidate))
(delete current)
```

- `clone-binding` in `query_relation.kvist` copies the variable array.
  `binding-with-value` in `query_resident_clause.kvist` starts each new
  candidate with such a copy. Superseded candidates still own their
  old arrays. Vev's `delete-bindings-shallow` releases those arrays
  and the outer buffer, leaving the values inside them alone.
- Generated Odin already releases the outer `bound` buffer after copying
  its rows to `next-current`. In the variable branch it releases
  `next.items` on a rejected match. The conflict's remaining leak
  belongs to the old candidate.
- After the last loop, `out` holds the surviving rows' array descriptors.
  A plain `delete` releases only the final outer buffer. The caller
  releases the returned rows with `delete-bindings-shallow`.

Each test starts with a populated binding containing a vector. Successful
matches must have a distinct variable array and share the vector's
storage. The test checks the seed again after releasing the results
and frees the vector once. The next experiment exercises the same two
edits with nested patterns and independently owned payloads.

## Nested tuples and collections

Run the [seven additional tests](nested/main.kvist) with the same pinned
archive and compiler. The driver checks the allocation sites for each
failing test, rejects bad frees and compares every warning at each step.

```sh
python3 experiments/data-integer-ranges/generated/vev/binding/verify.py \
  --compiler ./kvist --vev ~/Projects/vev --nested
```

The table counts leaked allocations. Each column includes the previous
column's edits. The original and two intermediate runs must reproduce
the measured leaks. All seven tests must pass in the final run.

| Case | Original | Release last buffer | Release superseded rows | Release set containers |
| --- | ---: | ---: | ---: | ---: |
| Nested tuple `[[?x] ?payload]` | 5 | 3 | 0 | 0 |
| Tuple with two collection members `[[?x ...] ?payload]` | 4 | 3 | 0 | 0 |
| Same pattern with zero members | 1 | 1 | 0 | 0 |
| Collection of tuples `[[?x ?x] ...]`, match, conflict, match | 8 | 6 | 0 | 0 |
| Collection over a set of integers | 1 | 1 | 1 | 0 |
| Set containing a vector inside an outer vector | 2 | 2 | 2 | 0 |
| Owned copy of the two-member case | 0 | 0 | 0 | 0 |
| **Total** | **21** | **16** | **3** | **0** |

The five lost work buffers come from successful tuple matches at
different depths. With an empty collection the final buffer never grows,
but the seed candidate's `items` still needs cleanup. Across these cases
the second edit releases seven arrays from `clone-binding` and six from
`binding-store!`. As in the flat tests, only the first edit removes a
warning, KVO002 at `query_input.kvist:268:22`.

### Identical result types, different payload lifetimes

The two-member case binds `?x` to 3 and 5 in separate rows. Both rows
retain the same seed vector `[7]` and input vector `[9]`. The test checks
that the variable arrays have distinct addresses, compares both vectors'
addresses with the corresponding inputs and reads the inputs after
`delete-bindings-shallow` releases the result.

`db-read-source-bind-input-pattern-owned` takes the same argument types
and returns the same `[dynamic]Binding` as `bind-input-pattern`. Its
`value-owned` calls give each row independent copies. The control checks
addresses while the inputs are live, releases both inputs, then reads
both vectors from each result before `db-read-source-delete-bindings-owned`.
The variable names in these tests are literals. This distinction is a
reason for inspection tools to report what a cleanup traverses and
leave ownership of deeper values open when only the type is known.

### Set input has a separate lifetime

The collection arm accepts a vector or a set. A set of two integers
requires no tuple work array. Passing its input to the pinned Vev
`delete-value-containers-shallow` still leaks the 192-byte `value-set`
allocation on macOS arm64. The helper recurses into vectors and maps
and skips sets. The nested set control loses both the set's array
and the vector it contains, 96 bytes each.

In the temporary archive the last edit adds this arm to that helper
in `runtime_lifecycle.kvist`.

```clojure
.Set
  (do
    (for [item value.items]
      (delete-value-containers-shallow item))
    (delete value.items))
```

The test keeps an allocated string inside the inner vector. After the
container cleanup the caller can read and free that string. This edit
assumes the caller owns each container exactly once and borrows the leaf
values. Check that contract at other Vev call sites before applying the
edit there. The driver leaves the Vev checkout unchanged.

## Inspect the two deletes

```sh
python3 experiments/data-integer-ranges/generated/vev/binding/verify.py \
  --compiler ./kvist --vev ~/Projects/vev --inspect
```

This also runs `lifetimes` in directory mode on the original and corrected
`query_input.kvist`. At line 276 the original loop deletes only `current`.
The corrected loop releases `current[].items` before the container.
Its nested `current[].items[].value.items` can still be shared with the
input. At line 279 the output receives copies of the surviving rows,
so the final delete must leave their item buffers intact.

The driver checks those operations and KVO002 independently. The
memory tracker and address comparisons establish what happens to the
payloads in the tests. A shared address alone cannot identify its owner.

## Compare the two builders

Run the driver with both `--inspect` and `--nested` to check the
compiler's observations against tracked allocations and the address
comparisons in the seven tests.

At `query_input.kvist:269` the tuple starts with the following operations.

```text
current[].items rebuilt by clone-binding from binding.items
current[].items[].value.items shares storage with binding.items[].value.items
```

The expansion of `arr.into` fills a new array one whole item at a time.
An item contains a `Value` by value. Its inner array descriptor still
refers to the seed's storage.

At `db_read_source_binding.kvist:37` the corresponding append rebuilds
the inner array for certain tags. The same evidence applies to the
incoming variable value at line 29.

```text
current[].items rebuilt by db-read-source-clone-binding-owned from binding.items
current[].items[].value.items rebuilt by value-owned from binding.items[].value.items in .Vector, .Map, .Set arms, fallback returns input
owned-value.items rebuilt by value-owned from value.items in .Vector, .Map, .Set arms, fallback returns input
```

These observations cover the individual initializer or append. They
describe a fresh outer buffer, shared descriptors and the specific
branches of a helper that rebuild a nested buffer. They leave other
fields, recursive calls and the final cleanup obligation open. For
example, both versions can share variable names. An opaque callback
or an unfamiliar builder shape may produce no observation.
