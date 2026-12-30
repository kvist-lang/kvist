# Keyed reduction over ordered charges

A trip reaches its spending limit at a particular toll gate. An itemized
bill stores the gate and the charge together. The [compressed source](../signal/signal.kvist)
stores repeated gate IDs and uses a fixed tariff for this trip. Both
can run the same policy in standard Kvist.

```clojure
(f.keyed ticket until-limit (Trip) bill)
(f.keyed tariff until-limit (Trip) gates)
```

The [library trial](fold/fold.kvist) needs only `coll.Reducible`.
`ticket` and `tariff` each return a gate ID and an amount in cents.
The step receives those two values with the current accumulator. It
returns the next accumulator and a stop flag. Forwarding both results
to the source preserves the charge that crosses the limit and stops
before the next offer.

The [tests](main.kvist) compare both calls with a handwritten loop.
Gate 4 is free, gate 7 costs 15 cents and gate 3 costs 20. The trip
`4, 7, 7, 3, …` reaches 50 cents at the fourth visit. Only the first
of one million consecutive visits to gate 3 is requested. A second
step records the full visit order, including duplicates. An empty
input preserves the supplied seed. With the inputs already prepared,
the reference and both folds together allocate zero times through
`context.allocator` in the measured case.

Use [core.reduce-kv](../../../src/kvist/core/maps.kvist) for a native
map. Here keys can repeat and source order matters. Constructing a map
first would discard information. A keyed consumer of an existing
reducible needs no extra source protocol. This explicit trial covers
plain values and leaves the core API unchanged.

## Check the implementation

From the repository root, run the tracked tests and inspect the
generated specializations.

```sh
out=$(mktemp -d)
kvist test experiments/collection-contracts/keyed/main.kvist \
  --ownership-audit --track-memory --generated "$out/keyed.odin"
grep -E 'proc\(\$entry:|return .*reduce_(slice|signal)' "$out/keyed.odin"
odin test "$out/keyed.odin" -file -o:speed -warnings-as-errors \
  -define:ODIN_TEST_THREADS=1 -define:ODIN_TEST_TRACK_MEMORY=true \
  -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:"$out/optimized"
```

For each of the two accumulator types the compiler selects the slice
or signal reducer directly. The outer procedure takes static `$entry`
and `$step` arguments. The inner procedure receives them as ordinary
procedure parameters. The allocation check makes no claim about
inlining or execution time.
