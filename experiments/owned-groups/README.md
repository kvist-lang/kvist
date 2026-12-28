# Keeping independent groups

Use `arr.partition-all` to borrow slices of an existing array. Use a
[window and a projection](../open-transforms/views.md) to reuse one buffer
when only the summary of a group needs to live on. This experiment asks
what a caller should do when each group must survive independently.

```clojure
(import g "groups")

(let [xs ([]int [1 2 3 4 5])
      groups (g.partition-all 2 xs)]
  (set! xs[0] 90)
  (println groups[0][0] groups[2][0]))  ;; 1 5
```

The [library](groups/groups.kvist) uses `coll.Reducible` and one ordinary
`reduce`. It also accepts an input that has no length, indexing or cursor.
Both operations consume the source once for positive widths. A nonpositive
width requests nothing. Groups grow as items arrive, so a width of one
billion is safe for a short stream.

- `g.partition` discards a short final group and frees its references.
- `g.partition-all` keeps the final group.
- Native output owns an outer array and the storage of each group.
  `g.delete!` frees both levels and releases every retained Data item.
  Kvist schedules that call automatically. A native copy of a slice or
  string still borrows its underlying bytes, so only pass values whose
  backing storage survives the groups.
- Sequential Data uses the existing Data operations and returns a managed
  vector of vectors. No explicit destructor is needed for that result.

## When can one buffer replace all the rows?

[The comparison](compare.kvist) runs three consumers over a source that
only supports reduction. It builds independent groups, collects scores
from temporary windows and reduces the windows directly. Each score
depends on the position of every item within its group. All three agree
for 65 input lengths and 16 positive widths, including partial final rows.

On 1,024 items at widths 1, 4, 16, 64 and 1,024, the terminal reduction
allocates one reusable buffer. The eager operation allocates at least
one buffer per group plus the outer array. Both leave zero live bytes
when the consuming function returns. Choose owned groups when rows must
survive the next input.

## Which result owns the buffers?

The producer declares a private cleanup contract. Kvist checks that
the outer array is owned, that the named destructor accepts the result
and that returning wrappers agree on cleanup. An empty `nil` branch
needs no storage. The library remains responsible for ownership of the
inner arrays and for the destructor's implementation. Two arrays of the
same type can require different cleanup.

```clojure
(defn row [x: int] -> Data [x])
(defn width [group: [dynamic]Data] -> int (len group))

(defn sizes [xs: []int] -> [dynamic]int
  (map width (g.partition-all 2 (map row xs))))
```

For five inputs this returns `[2, 2, 1]`. The groups retain the Data
items before the temporary mapped input is released. The outer map
reads the groups before the group destructor runs. Only the integer
array reaches the caller. Both [named and inline inputs](temporaries.kvist)
exercise this order.

Treat an inner row as borrowed. Returning the outer result transfers
cleanup. Returning a row on its own would leave it pointing to released
storage. Kvist rejects that escape, separate deletion of an inner row
and replacement of a managed group. An independent projection can
return scalars or Data references that the result retains.

The [failure tests](main.kvist) exercise an early return, a discarded
result and `try` on a function returning partial groups with a status.
The same destructor runs on failure and on success after the last use.
The [scratch tests](../../tests/compiler_scratch_borrows_test.odin)
reject borrowed slices from recognized reusable reduction buffers.
Opaque aliases still require care.

## Inspect the cleanup

With the compiler from the [run instructions](#run), inspect a caller
without executing it.

```sh
KVIST_ROOT="$PWD/src/kvist" "$work/kvist" lifetimes experiments/owned-groups/main.kvist
```

The entry for `checked-groups` identifies the result by name.

```text
  result rows cleanup: g__delete_bang (experiments/owned-groups/groups/groups.kvist:10:1)
```

The generated name identifies the exact call in Odin. The location leads
to [`g.delete!`](groups/groups.kvist). The status result has no such
obligation. The same procedure releases the single result of `saved-rows`.

## Why keep this qualified

An array of borrowed views, independently owned arrays and a managed
Data vector all support grouping. Their storage costs and lifetimes
differ. Keep the private producer contract in this experiment while
we evaluate how much the compiler can prove about the inner buffers.

## Run

The explicit protocol import requires the extensions flag.

```sh
work=$(mktemp -d)
odin build src/cli/kvist -warnings-as-errors \
  -define:KVIST_EXPERIMENTAL_EXTENSIONS=true -out:"$work/kvist"
KVIST_ROOT="$PWD/src/kvist" "$work/kvist" test experiments/owned-groups/main.kvist \
  --track-memory --ownership-audit
```

Run `python3 -B experiments/owned-groups/verify.py` for the optimized
suite and a cache regression. The verifier changes the producer's
destructor and a forwarding wrapper in separate edits while preserving
file size and modification time. The unmodified consumer must call the
same destructor in cold and warm builds. The inspection report must
identify the matching declaration after each edit.

The tests cover 462 combinations of length and width on a reduction-only
source, mutation of the original slice, retained Data and partial results.
