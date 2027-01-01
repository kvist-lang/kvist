# Keyed reduction over ordered charges

A trip reaches its spending limit at a particular toll gate. An itemized
bill stores the gate and the charge together. The [compressed source](../signal/signal.kvist)
stores repeated gate IDs and uses a fixed tariff for this trip. Both
can run the same policy in standard Kvist.

```clojure
(import coll "kvist:coll")

(coll.keyed ticket until-limit (Trip) bill)
(coll.keyed tariff until-limit (Trip) gates)
```

The [library implementation](../../../src/kvist/coll/keyed.kvist) needs only `coll.Reducible`.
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
reducible needs no extra source protocol. Import `kvist:coll` explicitly for these operations.

## One accumulator per gate

A separate limit for each gate changes what the caller must remember.
[`by-key!`](../../../src/kvist/coll/keyed.kvist) uses the same `keyed` fold with a
caller-owned native map. The caller can carry the account balances from
an itemized bill into a compressed stream.

```clojure
(let [accounts (make (map int Account)) :defer]
  (or (coll.by-key! ticket spend (addr accounts) bill)
      (coll.by-key! tariff spend (addr accounts) gates)))
```

Each step receives the previous account, a presence flag, the gate
and the charge. A missing account starts at the zero value. The fold
writes the updated account before honoring a stop. Its boolean result
reports whether the step requested a stop. A fallible reader still
needs its own error check. Updates already made remain visible.

The [tests](by_key.kvist) first charge gates 7 and 3 on the bill.
The stream then offers two free visits to gate 4 and a million visits
to gate 7. Only three offers are needed to bring gate 7 to 30 cents.
Collecting all charges with `group-by` would read the rest and store
the individual visits. A second policy checks whether the tariff ever
changes. It uses the presence flag to distinguish a stored price of
zero from a first visit.

On macOS arm64 the three-entry price table needed no additional
allocations through `context.allocator` for the bill and 30,000 streamed
visits in debug and optimized builds. The test measures after reserving
the map and checks for zero live bytes after deletion. Generated code
does one map read and one assignment per item. Keep `coll.count-into!`
for simple counts. This example uses plain keys and accumulators.
The library provides no cleanup for replaced resources or storage behind borrowed
keys.

## Apply one change or consume a stream

A single adjustment can use the same policy as a whole trip. If the
first call reaches the limit, short circuiting skips the stream.

```clojure
(or (coll.update-entry! spend (addr accounts) 7 (i64 15))
    (coll.by-key! tariff spend (addr accounts) gates))
```

The [task example](../../functional-vev/summaries/README.md#preview-a-shared-prerequisite)
goes in the other direction. It scans a database, then checks a proposed
link against the same table. A duplicate link is harmless. A new
dependent on an already required task stops the scan with both IDs.

Use `data.update` for an immutable Data result and `core.update-vals`
to build a new native map from every value. Here the caller already
owns the destination and needs to distinguish a missing entry from a
stored zero. The policy sees one event and can stop its source.

The [immutable comparison](snapshots.kvist) uses `contains?`, `get`
and `data.assoc` to keep each price list. It calls the very same
`check-price` policy as the mutable table. Both detect a proposed
increase from zero to five and preserve the existing quote. The first
Data snapshot still contains only gate 4. Storing a numeric price is
an application choice. Only the policy needs to be shared here.

### Application comparisons

The [Ro Next export](../../ro-config/keyed/README.md) builds a table
of eligible actors once and reuses it across profiles. The [Vev invoice
comparison](../../functional-vev/invoices/README.md) keeps the original
transducer as a control. Filtering paid invoices is simpler with `keep`.
Both examples borrow strings from a source that outlives the table.
The [Ro controls](../../ro-config/keyed/key-lifetimes.kvist.in) also
return a table with keys borrowed from the caller and one with a static
key. The compiler rejects a variant that would return keys borrowed
from local Data, even though the update itself returns only a boolean.
The [value controls](../../ro-config/keyed/README.md#ids-as-map-values)
reverse those roles and keep the latest actor ID for each boolean key.
The [Vev snapshot](../../functional-vev/borrowed/README.md#keep-the-latest-address-per-account)
compares borrowed values and explicit replacement of owned copies.

### Callback boundary

The outer fold selects `$step` statically. Inside its anonymous
reducer the captured `step` becomes a procedure parameter. Declaring
the helper with `$step` as well made the call
`(update-entry! step dst k v)` fail in Odin 2026-09 with
`Expected a constant procedure value for the argument 'step'`.
The helper accepts an ordinary typed callback. Both direct and
forwarded calls now compile. The allocation check above covers both
levels of the fold.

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

For each specialization the compiler selects the slice
or signal reducer directly. The outer procedure takes static `$entry`
and `$step` arguments. The inner procedure receives them as ordinary
procedure parameters. The allocation check makes no claim about
inlining or execution time.
