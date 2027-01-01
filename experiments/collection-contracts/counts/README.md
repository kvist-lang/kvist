# Count by a key

`coll.count-by` calls the key function once per item in a `Reducible`.
The result is a native map. To add counts to an existing map, use
`coll.count-into!`. Missing keys start at zero. Empty input leaves the
destination untouched.

```clojure
(import coll "kvist:coll")

(defn odd? [n: int] -> bool (!= 0 (% n 2)))

(let [counts (coll.count-by odd? ([]int [1 2 3])) :defer]
  (coll.count-into! odd? (addr counts) ([]int [4 5]))
  (println counts[true] counts[false]))  ; 3 2
```

The [tests](main.kvist) compare field selectors and function arguments
with `arr.count-by`. A compressed signal adds counts to those from a slice.
A file that stops with an error can leave partial counts. Check the
reader before using the result. To discard a failed update, stage it in
a separate map.

## Who owns the keys?

An integer key copied out of temporary Data survives the source.
A string key borrows its bytes for the life of the map. Keep its owner
alive and the bytes unchanged, including across later updates. This
applies equally to `arr.count-by`. A refillable read buffer is unsuitable
unless the caller first copies the key to stable storage.

```clojure
(let [source (names)
      counts (coll.count-by data.string source) :defer]
  (println counts["same"]))
```

The standard compiler rejects the following return. The [names
function](main.kvist) builds a fresh Data collection whose text would
expire before the caller could read the keys.

```clojure
(defn invalid [] -> (map string int)
  (coll.count-by data.string (names)))
```

The [regression tests](../../../tests/compiler_projected_keys_test.odin)
also cover local Data, native arrays of Data, a forwarded reader and a
map bound before return. A caller can pass a live collection to
`native-counts` and keep it through the last lookup. The same source
appears in `lifetimes --calls`. The check also follows visible writes
to a local table through `coll.count-into!` and [keyed updates](../keyed/README.md).
Writes through arbitrary aliases still need manual review. When counts
must outlive a Data source, use structural Data keys and the managed result.

```clojure
(defn labels [] -> Data
  (data.count-by data.retain (names)))
```

### Imported readers and the package cache

Run the [edit check](verify.py) from the repository root.

```sh
python3 experiments/collection-contracts/counts/verify.py --compiler ./kvist
```

The initial reader returns a literal. A second build reuses the package.
Changing the body to `(data.string x)` preserves the signature, file size
and modification time. Both flat and package builds reject the unchanged
caller twice. Restoring the original reader permits the return again.

The same check edits the update policy for a map of text values.
It changes `(return prior (= id ""))` to `(return id (= id ""))`.
Both policies inspect the ID to decide whether to stop. Only the second
stores its bytes. The diagnostic switches on and off with that edit.

## Storage comparison

Run from the repository root with the standard compiler.

```sh
./kvist test experiments/collection-contracts/counts/main.kvist --track-memory --ownership-audit
./kvist run experiments/collection-contracts/counts/measure/main.kvist --ownership-audit
```

The [measurement](measure/main.kvist) counts 8,192 readings per pass.
Raw uses native `frequencies` and Direct uses `coll.count-by` with a
projection. Both create a fresh count map per pass. Grouped uses `group-by` and reads each
bucket length directly, without constructing a second map. Reuse clears
one count map before each pass, retaining its capacity. Transformed
does the same with a saved filter and projection. The filter accepts
all readings so the five methods
compute the same weighted checksum over every key and release all
storage before returning. Input setup and printing are outside the
measurement.

| Distinct keys | Passes | Raw and Direct, each | Grouped | Reuse and Transformed, each |
| ---: | ---: | ---: | ---: | ---: |
| 4 | 1 | 1 / 320 | 37 / 66,368 | 1 / 320 |
| 4 | 10 | 10 / 320 | 370 / 66,368 | 1 / 320 |
| 1,024 | 1 | 9 / 73,984 | 1,033 / 295,360 | 9 / 73,984 |
| 1,024 | 10 | 90 / 73,984 | 10,330 / 295,360 | 9 / 73,984 |

Each cell gives allocation count / peak live bytes through
`context.allocator`. Debug and optimized runs agreed on arm64 macOS
with Odin dev-2026-09 on 30 December 2026. Map growth and bucket capacity
depend on the allocator and toolchain. These are storage measurements.
Use `group-by` when a later operation also needs the grouped items.

## Counting transformed keys

Native `frequencies` calls `coll.count-by` with `identity`. Both use
`coll.count-into!`, which supplies a single projection to the same
[reducer](../../../src/kvist/coll/tally/tally.kvist) as the transformed
trial. Data `frequencies` still counts structural keys in a managed map.

The experimental `tally.into!` counts the keys coming out of
a saved transform. It takes a key type and a pointer to an existing
map, then returns the number of keys it received. The number can exceed
the number of distinct keys. The caller can reuse the same map across
sources.

```clojure
(import tally "kvist:coll/tally")

(def demand (comp (filter cold?) (map deficit) (map whole-degrees)))

(let [counts (make (map int int)) :defer
      n (tally.into! int (addr counts) demand file)]
  (when (= file.report^.status .End)
    (println "Days" n "Distinct levels" (len counts))))
```

The [weather tests](../rows/counts.kvist) check zero demand, partial
progress on error and repeated keys. The [Vev comparison](../../functional-vev/summaries/README.md)
uses the same consumer on a database. It counts incoming requirements
with the same peak storage as `coll.count-by` over a dedicated adapter.
Keep the trial qualified. Its explicit output type and returned count
differ from the ordinary `coll.count-into!` procedure, which returns
nothing. Both increment the existing map without materializing keys
in an intermediate collection. The same borrowing rules apply.

```sh
./kvist test experiments/collection-contracts/rows/main.kvist --track-memory --ownership-audit
```
