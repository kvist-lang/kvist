# P59. Keep the first item for each native key

Two sensors can report the same value. To keep the first reading for each
sensor, select on the sensor number and project the value afterwards.

```clojure
(defstruct Reading [sensor: int value: int])
(def first-reading (distinct-by .sensor))

(let [xs ([]Reading [(Reading 3 40) (Reading 0 20) (Reading 3 9)
                     (Reading 1 30) (Reading 0 61)])
      values (comp first-reading (map .value))]
  (transduce values + 0 xs))  ;; 90
```

The first readings are 40, 20 and 30 in source order. Placing `(take 2)`
after the projection gives 60. The next use of `values` starts with an
empty map, even when the previous run stopped early.

This trial extends the existing transform under
`KVIST_EXPERIMENTAL_EXTENSIONS`. Standard Kvist still supports structural
Data keys on Data items. The [eager comparison](../core-expansion/README.md)
uses `arr.distinct-by` and `collect.distinct-by`. The new safety check
applies specifically to the transform. A caller of the eager native
functions remains responsible for its keys' storage.

## What survives a lookup

The transform calls the projection once per offered item. A key can
come from a field, a named unary function, a typed function literal or a
static parameter whose result type is concrete. The compiler needs the
type before opening the traversal, including for an empty input.

- A plain key such as an integer, enum or a record of fixed integer arrays
  is copied by value into a native Odin map. Native map equality applies.
  Odin performs the final check that the type is a valid map key.
- A string, slice, pointer or a record containing such storage is rejected.
  Even a string that happens to be long-lived gets this diagnostic. A
  descriptor alone cannot establish that the bytes will outlive the
  last comparison. The compiler makes no implicit clone.
- A Data key uses the existing retained collection and structural equality.
  It can be computed from a native input. A plain key computed from a
  Data item uses the native map. These choices determine the lifetime of
  the key. The transformed item still follows the consumer's ordinary
  ownership rules.

For variable-width borrowed input, copy the portion that defines identity
into an explicit record before deduplication. Preserve the length when
padding could make two keys equal. In the [test program](main.kvist),
`snapshot` copies at most two integers from a reused window.

```clojure
(defstruct Pair [items: [2]int count: int])
(defn- snapshot [view: []int] -> Pair
  (let [p (zero Pair)]
    (for [x i view]
      (set! p.items[i] x)
      (inc! p.count))
    p))
(defn- pair [x: Pair] -> Pair x)
(def distinct-pairs
  (comp (batch.windows 2) (map snapshot) (distinct-by pair)))
```

The input `[1 2 3 0 1 2 3]` yields the distinct pairs `[1 2]`, `[3 0]`
and `[3]`. Scratch storage can change on the next pull. Each saved key
has its own two slots and count. For data with no suitable fixed bound,
choose a stable identifier or retain a structural Data key explicitly.

## Verification

```sh
python3 -B experiments/native-keys/verify.py
```

Pass `--compiler PATH` for an existing extension build. The optional
`--stock PATH` verifies that the standard compiler still rejects the
native step. The [verifier](verify.py) checks tracked debug and optimized
runs, direct map construction and cleanup in generated Odin, and selector
edits in an imported rule. Changing `.lane` to `.zone`, then `.note` and
back preserves file size and modification time. Cold and warm builds
must select the new representatives, reject the string key and recover.

The nine tests include 5,775 combinations of source length, key width
and quota over a reduction-only source. They check output order, count
and demand. A cursor test checks one callback per pull and disposal on
early stop. The allocation test measures zero live bytes through the
tracked context allocator after each of two stops, one after 1,024 keys
and one on the first reduction. The map can allocate and grow during
traversal. The [compiler tests](../../tests/compiler_native_distinct_test.odin)
check independent state for two consecutive steps and diagnostic
locations for a string, slice, pointer and nested borrowed fields.
