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

## Resuming at the next run

When a reader can pause, [`kvist:runs`](../../../src/kvist/runs/runs.kvist)
saves the first key of the next run. Keep the cursor, state and one key
slot together. A caller may put them in one record as the
[file example](cursor/main.kvist) does.

```clojure
(import runs "kvist:runs")

;; pull! returns a Day and runs.Read. classify! computes a bool.
(let [c (History :days ([]int [-5 -3 0 -7]))
      state (zero runs.State) pending false
      [frozen days] (runs.next! pull! classify! (addr c) (addr state) (addr pending))]
  (println frozen days c.pulls)  ; true 2 3
  (let [[cold n] (runs.next! pull! classify! (addr c) (addr state) (addr pending))]
    (println cold n c.pulls)))  ; false 1 4
```

The reader returns `.Item`, `.End` or `.Fail`. Only `.Item` calls the
classifier. A positive length means one complete run. After each call
the state tells the owner how far the scan has progressed.

| State | Meaning |
| --- | --- |
| `.Empty` | Initial state. No reads yet. |
| `.Pending` | The first different key is already counted for the next call. Resume with the same reader and classifier. |
| `.Done` | Clean end. This call can still return the final run. |
| `.Failed` | The unfinished run was discarded. Inspect the reader for the cause. |

A zero length ends iteration. Both terminal states stay terminal and
further calls return zero length without touching the reader. For
atomic output, stage earlier results until the scan succeeds. Callers
own closing the file on every path. Use native keys that remain valid
across reads. A view into a reusable buffer or a temporary Data item
cannot serve as a saved string key.

The file adapter supplies `coll.reduce-cursor` with one spell at a
time. A saved `(comp (map cold-days) (take 1))` can alternate with
direct reads across refills of the same three-byte buffer. The tests
also check all 511 patterns at every boundary, one classifier call
per item, terminal errors, owned Data reads and a million samples
with zero allocations through `context.allocator`.

```sh
./kvist test experiments/collection-contracts/runs/cursor/main.kvist --ownership-audit --track-memory
```
