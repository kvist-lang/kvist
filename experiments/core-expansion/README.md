# Expansion and distinct keys

What does a collection have to provide to support eager `mapcat` and
`distinct-by`? The [standard tests](main.kvist) compare the qualified
operations with existing transforms. The [library trial](collect/collect.kvist)
asks only for reduction and an element type. Both examples preserve input
order. No new names are automatically imported.

## Standard Kvist

```clojure
(defstruct Segment [values: []int])
(defn values [s: Segment] -> []int s.values)
(def flatten-segments (mapcat values))

(arr.mapcat values rows)
(into [dynamic]int flatten-segments rows)
(transduce (comp flatten-segments (take 3)) + 0 rows)
```

For rows containing `[4 2]`, `[]` and `[7 8 9]`, both collectors produce
`[4 2 7 8 9]`. The sum stops at 13. Changing a source integer afterwards
leaves both output arrays unchanged. Pointers inside elements would still
follow Odin copy semantics.

The Data case doubles each item and selects the first occurrence of each
structural key. It includes duplicates and nil. The qualified calls and
a single composition agree on `[1 2 nil 3]`.

```clojure
(defn expand [x: Data] -> Data [x x])
(defn group-key [x: Data] -> Data [x])
(def expanded (mapcat expand))
(def first-of-each (distinct-by group-key))

(data.distinct-by group-key (data.mapcat expand xs))
(into Data (comp expanded first-of-each) xs)
```

## A library that only requires reduction

The [second suite](push/main.kvist) imports the experimental library.
A callback can borrow its input slice while a consumer copies the items.

```clojure
(defn expand [$f: (fn [x: T] -> []$U) xs: (coll.Reducible $C $T)] -> [dynamic]U
  (into [dynamic]U (mapcat (fn [x: T] -> []U (f x))) xs))
```

The compiler checks that the callback returns a slice. It infers `U` from
the element type. The tests use a named function, a field selector and
one overload group with two receiver types. For the reduction-only
interval the generated Odin calls the registered reducer directly.

The spelling above exposes two limitations. Calling the wrapper `mapcat`
shadows the transform inside the package. Passing the local parameter
as `(mapcat f)` is rejected. The explicit typed function forwards the
call without introducing new syntax. The trial keeps `collect.expand`
as a local name until qualified access and callback forwarding agree.

The native `collect.distinct-by` uses a Kvist `reduce` with a temporary
Odin map and keeps the first value for each key. Its keys must be valid
native map keys with storage that lasts through the reduction. A native
array of Data items retains each selected item before releasing the
input. Structural Data keys use the existing Data path. The one-argument
`distinct-by` transform currently accepts Data items only.

The interval exposes no length, indexing or cursor. Each consumer made
exactly one traversal for every input length from 0 through 64. With a
limit of two expanded items the source offered three inputs, yielding
`[]`, `[1]` and `[1 2]`. The stop occurred inside that last expansion.

## Reproduce

```sh
KVIST_ROOT="$PWD/src/kvist" ./kvist test experiments/core-expansion/main.kvist \
  --track-memory --ownership-audit
python3 -B experiments/core-expansion/verify.py
```

The [verifier](verify.py) builds the extensions compiler and runs both
suites in debug and optimized modes with memory tracking. It compares
the symbols from `lifetimes --calls` with flat Odin output and executes
package builds after changing the imported projection and key function.
The edits preserve file sizes and timestamps. A final edit replaces the
slice with a scalar. Both warm and cold builds must reject the call.
