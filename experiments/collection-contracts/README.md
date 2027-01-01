# Reading a compressed signal

Each [run](signal/signal.kvist) holds a reading and its repetition count.
A `Signal` borrows the runs and offers each reading to a reducing step.
When the step says it is done, the adapter returns the new accumulator
immediately, even halfway through a run. It provides just one operation.

```clojure
(extend-type Signal coll.Reducible (reduce-step reduce-signal))
```

The [consumer](main.kvist) imports the signal package. Its collection
operations are ordinary core calls. A saved transformation works for
both a scalar total and a new array.

```clojure
(def first-two (comp (filter nonnegative?) (map adjust) (take 2)))

(transduce first-two + 0 xs)
(into [dynamic]int first-two xs)
```

For two readings of `-1`, one of `0` and a million of `3`, each call
requests exactly four readings. Adding one to each accepted value
gives a total of `5` and an array containing `1` and `4`. Each call
starts with a fresh quota. The compiler releases the output array
after use.

The meter counts both reducer entries and readings. A zero quota
must bypass the reducer entirely. Other tests check that `find` and
`some` can succeed with zero, that an empty input preserves the seed
and that the scalar transformation makes no allocations through
`context.allocator`.

The [construction tests](construction/README.md) feed the same signal
to a new map, an existing table and a Data snapshot. A file reader
shows which results remain valid after a failed read.

The [access tests](access/main.kvist) use separate contracts.
A header implements `Counted` by summing run lengths. A clock implements
`Indexed` by calculating a timestamp. Neither needs a traversal method.

Run from the Kvist repository root with a standard compiler.

```sh
./kvist test experiments/collection-contracts/main.kvist --track-memory --ownership-audit
./kvist test experiments/collection-contracts/access/main.kvist --track-memory --ownership-audit
./kvist lifetimes experiments/collection-contracts/main.kvist --calls
./kvist lifetimes experiments/collection-contracts/access/main.kvist --calls
```

Look for `reduce-signal` at `transduce` and `into`, `sample-count`
at `count` and `empty?` on the header, and `timestamp` at `nth`.

## Reading a cursor once

The [ledger](cursor/main.kvist) uses `coll.reduce-cursor` to resume after
an early exit. The same source supports an eager `reductions` history
and an ordered `run!` visitor. The [weather package](rows/README.md)
reads an actual file. Compare its prefix query with
[Vev's journal](../functional-vev/journal/README.md), where opening a
writer requires validation through the final frame.

```sh
./kvist test experiments/collection-contracts/cursor/main.kvist --track-memory --ownership-audit
./kvist test experiments/collection-contracts/rows/main.kvist --track-memory --ownership-audit
```

## Asking for exactly one item

The [library function](../../src/kvist/coll/cardinality.kvist) `coll.single`
distinguishes an empty source, exactly one item and several items.
This matters for rules such as “each account has exactly one owner”.

```clojure
(import coll "kvist:coll")

(coll.single ([]int []))       ;; 0, .Empty
(coll.single ([]int [0]))      ;; 0, .One
(coll.single ([]int [9 9]))    ;; 0, .Many
```

Check the [status](../../docs/packages.md#selecting-exactly-one-item) before
using the item. The function carries the first item as the accumulator
and returns `(reduced (zero T))` on the second offer. It needs no length,
indexing, second traversal or intermediate array.

The [tests](selection/main.kvist) check a million readings from one run.
The reducer starts once and stops at the second offer. The tests also
return managed values after releasing the source and change a native
buffer to show that a selected slice still reads from it. The
[Vev trial](../functional-vev/README.md#trying-the-same-query-in-vev)
uses the same query for database neighbors.

The same suite bills three readings under a single tariff. Both inputs
to `fold-with-single` are `coll.Reducible`. A missing or ambiguous tariff
leaves the opening balance unchanged without starting the readings.
Swapping which input comes from a compressed signal changes the types
of both arguments to `price`. Its result selects the `add-charge` overload
for a `Charge` record or plain cents. Both runs turn 10 cents into 37.

```sh
./kvist test experiments/collection-contracts/selection/main.kvist --track-memory --ownership-audit
```

## Releasing rejected rows

The [projection examples](projections/main.kvist) combine two inputs in
one callback, run separate callbacks on independent inputs and select
after an intermediate conversion. A rejected row can own a new array or
borrow an existing one. The tests check that fresh arrays are released
once and borrowed arrays remain usable.

```sh
./kvist test experiments/collection-contracts/projections/main.kvist --track-memory --ownership-audit
```

## Passing storage through helpers

[Printing and counting badges](effects/README.md) uses a helper to number
each copy and another to update a tally. The tests stop halfway through
a batch, cancel a tally and publish an empty one. They check that the
borrowed names survive cleanup and that the caller receives the map
only on success.

## Reusing methods and keyed reductions

The [method example](methods/main.kvist) defines eligibility and scoring
separately. One saved transform picks the first two eligible scores
from jobs or attempts. Run `lifetimes --calls` on the example. At the
definition of `first-two`, `ready?` selects `unblocked?` for a job and
`accepted?` for an attempt. The two selections for `score` are `points`
and `net`. Both uses specialize the same source expression.

The [keyed reduction](keyed/README.md) takes the other approach. The
caller supplies an ordinary procedure that returns a key and a value.
It can keep the same pricing policy while changing how a reading
supplies those values. Use `coll.keyed` to preserve the order and duplicates offered by the
source. Use `core.reduce-kv` to visit the contents of a native map.

```sh
./kvist test experiments/collection-contracts/methods/main.kvist --track-memory --ownership-audit
./kvist lifetimes experiments/collection-contracts/methods/main.kvist --calls
./kvist test experiments/collection-contracts/keyed/main.kvist --track-memory --ownership-audit
```

The [text index](text-index/README.md) uses the same reduction to
keep the latest text for each scalar key after releasing the source.
It supports a complete build and updates to a caller-owned table.
The [refresh example](refresh/README.md) keeps the last good contact
list through failed reads and cancellation.

## Selecting by a key

The [selection example](extrema/README.md) compares `min-by` and `max-by` on
arrays, Data, a compressed signal and Vev indexes. A tie keeps the
first item. A separate flag distinguishes an empty source from a
winner whose value is zero or nil.

## Writing bounded batches

[Read a file in groups](batches/README.md) with `kvist:batch`. The
caller supplies the storage, checks for reader errors and decides
whether to offer a final short group. The same library works on a
compressed signal and a buffered Vev journal.

## Counting by key

[Count without storing groups](counts/README.md) on a slice or a
compressed signal. The measurement compares fresh counts, reusing a
map and counting the contents of each `group-by` bucket.

## Counting consecutive items

[Find the longest frost period](runs/README.md) by reducing each run
to its key and length. The first different key ends the previous run,
so stopping at a boundary consumes one extra item. The
[resumable cursor](runs/README.md#resuming-at-the-next-run) saves its
key and resumes without rereading or dropping that item.
