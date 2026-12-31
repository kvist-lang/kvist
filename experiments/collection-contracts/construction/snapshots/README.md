# Building a new Data snapshot

[Three tests](main.kvist) use a [compressed signal](../../signal/signal.kvist)
that supplies only a reducer. A snapshot holds the latest even and odd
readings and unrelated site metadata. Repeated keys take the last value.

For valid input, materialize a vector of two-item entries, then add them
to the existing immutable map. Both calls below produce the same new map.

```clojure
(let [entries (into Data (map entry) source)]
  (into before entries))
;; Equivalently, (data.into before entries) with the same entries.
```

For a batch that can fail, `update-snapshot` folds `data.assoc` directly
over the signal. Each accepted reading constructs a new map. The fold
avoids the intermediate vector of entries. On a negative reading it sets
the success flag to false and returns `(reduced before)`. The test sees
three offers, including the invalid reading, and skips the remaining
1,000. Empty input returns the same snapshot with a true flag.

## API boundary

With `before: Data` and `source: s.Signal`, Kvist rejects `(into before source)`
at the source argument. The two-argument Data operation requires sequential
Data. A map destination expects each item to be a key/value pair. Use
`(into Data (map entry) source)` to build those pairs, or fold directly
over the signal. The three-argument form takes an output type in the first
position, so it cannot take `before` as a seed.

## Repeat the checks

Run from the repository root with a standard compiler.

```sh
work=$(mktemp -d)
./kvist test experiments/collection-contracts/construction/snapshots/main.kvist \
  --track-memory --ownership-audit --generated "$work/snapshots.odin"
odin test "$work/snapshots.odin" -file -o:speed -warnings-as-errors \
  -define:ODIN_TEST_THREADS=1 -define:ODIN_TEST_TRACK_MEMORY=true \
  -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:"$work/tests"
```
