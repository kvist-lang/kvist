# A reusable buffer for runtime-sized groups

Use [`batch.windows`](batch/windows.kvist) when a group is needed only long
enough to compute a value. A named function receives a slice. It reads
the elements by value and returns an independent result.

```clojure
(defn sum-view [group: []int] -> int
  (let [total 0]
    (for [x group] (mut! total += x))
    total))

(defn subtotals [width: int xs: []int] -> [dynamic]int
  (let [rule (comp (batch.windows width) (map sum-view))]
    (into [dynamic]int rule xs)))
```

For width 3 and input `[1 2 3 4 5 6 7]`, this produces `[6 15 7]`.
Windows are non-overlapping. A positive width is required. Each run
allocates one buffer for all groups and frees it on completion or early
stop. Zero demand skips the allocation. The output array has its own
storage.

## When a view expires

A feed or finish call may lend its state array until the next call or
close. The compiler checks that each non-nil view comes directly from
slicing a fixed or dynamic array field of the state. Feed can also
delegate to finish with that same state. The step remains responsible
for keeping its storage alive and releasing it in close.

When more steps follow, use `(map projection)` immediately. A checked named
projection can iterate over the slice with a simple `for` loop and return
a plain value, including a struct of plain fields. Storing the slice,
passing it to another helper or returning a struct that contains the
slice is rejected. This deliberately narrow check also excludes indexed
reads, inline callbacks and intermediate filters. Put limits after the
projection to count groups or before the window to count source values.

When the window is the last step, a reducer can read it directly.

```clojure
(defn add-group [total: int group: []int] -> int
  (+ total (sum-view group)))

(defn total [width: int xs: []int] -> int
  (transduce (batch.windows width) add-group 0 xs))
```

A terminal reducer may be named or inline. Kvist checks its plain
accumulator and follows synchronous calls to Kvist helpers such as
`sum-view`. The [binary decoder](../framed-stream/README.md#what-kvist-checks)
uses this path to write a borrowed record. The same lifetime ends at
the next feed, finish or close.

Use [`batch.partition-all`](batch/batch.kvist) to keep independent Data
vectors. [`batch.blocks-of-four`](batch/blocks.kvist) is a by-value
alternative when the width is fixed.

## Verification

Run the [experimental suite](README.md#run-the-experiment). The
[window tests](windows.kvist) compare retained summaries with owned
groups for 3,078 combinations of input length, width and limit. They
also check ordered completion across two buffers, early reduction,
projection identity under shadowing, and allocation counts for widths
1, 4, 9 and 1,001. The [compiler tests](../../tests/compiler_library_views_test.odin)
cover rejected producers and attempts to retain a view.
