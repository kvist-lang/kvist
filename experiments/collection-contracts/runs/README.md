# How long did the frost last?

A day counts if its temperature is below zero. Two cold spells separated
by a single day at zero count separately. On `[-5 -3 0 -7]`, counting
all cold days gives three. The longest spell lasted two.

```clojure
(import f "fold")

(defn frost? [tenths: int] -> bool (< tenths 0))

(defn longest [best: int frozen: bool days: int] -> [next: int done?: bool]
  (return (if (and frozen (> days best)) days best) false))

(f.runs frost? longest 0 ([]int [-5 -3 0 -7]))  ; 2
```

The [fold](fold/fold.kvist) calls the step with the accumulator, the
current key and the length of that run. For the example above it sees
`(true, 2)`, `(false, 1)` and `(true, 1)`. It stores one key and one
counter alongside the accumulator. A key must stay valid across reads.
This trial covers plain native keys and accumulators.

Use `arr.partition-by` when you need the actual items of each group.
Use [bounded batches](../batches/README.md) when the writer sets a
fixed group size. Here a group may be longer than the input buffer
and the step needs only its length.

## Where does a run end?

* The first different key closes the current run. If the step requests
  a stop, that next item has already been consumed. A resumable reader
  would have to preserve it. The fold makes no further requests.
* End of traversal closes the last run once. Empty input returns the
  seed. A file error also ends traversal. The result is provisional
  until the reader reports success. Keep the step free of irreversible
  effects. The [file example](main.kvist) discards an answer after a
  malformed row.

Run from the repository root with the standard compiler.

```sh
./kvist test experiments/collection-contracts/runs/main.kvist --ownership-audit --track-memory
```

The tests compare all 511 sign patterns of zero through eight days
with `arr.partition-by`. A 16-day spell crosses a file buffer refill.
One million consecutive frozen days in a [compressed signal](../signal/signal.kvist)
take one traversal and zero allocations through `context.allocator`.
The early-stop check reads four values to identify a first run of three.
