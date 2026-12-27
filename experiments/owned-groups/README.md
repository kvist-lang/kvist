# Keeping independent groups

Use `arr.partition-all` to borrow slices of an existing array. Use a
[window and a projection](../open-transforms/views.md) to reuse one buffer
when only the summary of a group needs to live on. This experiment asks
what a caller should do when each group must survive independently.

```clojure
(import g "groups")

(let [xs ([]int [1 2 3 4 5])
      groups (g.partition-all 2 xs) :defer-with g.delete!]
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
  Use it exactly once. A native copy of a slice or string still borrows
  its underlying bytes, so only pass values whose backing storage survives
  the groups.
- Sequential Data uses the existing Data operations and returns a managed
  vector of vectors. No explicit destructor is needed for that result.

## Why keep this qualified

A nested dynamic array needs a destructor that understands the contents.
The compiler cannot currently infer this library's disposal policy. It also
rejects `(g.partition-all 2 (map row xs))` when `row` returns Data, with
`returns an owned result`. Naming the intermediate array lets the compiler
clean it up. The [regression](main.kvist) reads the retained rows after
that scope ends.

```clojure
(defn saved-rows [xs: []int] -> (dynamic (dynamic Data))
  (let [rows (map row xs)]
    (g.partition-all 2 rows)))
```

Before putting either operation in core, check result cleanup across
returns, nested calls and early errors, and reject inputs that recycle
borrowed scratch storage across pulls.

## Run

The explicit protocol import requires the extensions flag.

```sh
work=$(mktemp -d)
odin build src/cli/kvist -warnings-as-errors \
  -define:KVIST_EXPERIMENTAL_EXTENSIONS=true -out:"$work/kvist"
KVIST_ROOT="$PWD/src/kvist" "$work/kvist" test experiments/owned-groups/main.kvist \
  --track-memory --ownership-audit
```

The tests cover 462 combinations of length and width on a reduction-only
source, mutation of the original slice, retained Data and partial results.
