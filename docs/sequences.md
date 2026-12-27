# Sequences

Kvist uses native arrays, slices, maps, sets, and strings. Sequence helpers are
eager and have explicit ownership. There is no lazy sequence runtime.

```clojure
(import arr "kvist:arr")
(import map "kvist:map")
(import set "kvist:set")
(import str "kvist:str")
```

The [core collection operations](packages.md#core-collections) work
without any of these imports. The compiler uses the source type to select
the implementation. Use the package names to choose a representation-specific
operation or to disambiguate a name.

```clojure
(defn odd? [n: int] -> bool (= 1 (% n 2)))
(defn square [n: int] -> int (* n n))

(defn odd-squares [xs: []int] -> int
  (->> xs (filter odd?) (map square) (reduce + 0)))
```

Each eager step runs to completion. For one traversal, use
`(transduce (comp (filter odd?) (map square)) + 0 xs)`.
See [transforms](transforms.md) for early termination and `mapcat`.

To sample the input at a regular interval, use `(take-nth 3 xs)`.
To sample only accepted items, put the filter first in a composition.

```clojure
(def every-third-odd (comp (filter odd?) (take-nth 3)))
(into [dynamic]int every-third-odd ([]int [1 2 3 4 5 6 7 8]))  ;; [1, 7]
```

Use [`dedupe`](packages.md#sampling-and-adjacent-items) for consecutive
duplicates and `interpose` to insert a separator between adjacent items.

## Arrays And Slices

Constructors:

```clojure
(arr.empty int)
(arr.empty int 64)
(arr.dynamic int [1 2 3])
(arr.fixed int [1 2 3])
```

`arr.empty` and `arr.dynamic` return owned dynamic arrays. `arr.fixed` returns a
fixed array value.

### Selecting a range

The [reading example](../examples/collections/reading-window.kvist)
treats a negative reading as a gap. The first uninterrupted run in
`[-1 -1 8 0 5 9 -1 99]` is `[8 0 5 9]`.

```clojure
(defn missing? [x: int] -> bool (< x 0))
(defn valid? [x: int] -> bool (>= x 0))

(->> xs (drop-while missing?) (take-while valid?))

(def first-run (comp (drop-while missing?) (take-while valid?)))
(transduce (comp first-run (take 3)) + 0 xs)  ; 13
```

Use the first form to keep the run. The last form reads just enough
to sum the first three valid readings. The [core operations](packages.md#prefixes-and-suffixes)
return owned results when given a source. The corresponding `arr`
views borrow from their input.

Accessors and views:

```clojure
(arr.first xs)
(arr.second xs)
(arr.last xs)
(arr.nth xs 4)
(arr.take 10 xs)
(arr.drop 10 xs)
(arr.rest xs)
(arr.split-at 10 xs)
```

`arr.take`, `arr.drop`, `arr.rest`, `arr.take-while`, `arr.drop-while`,
`arr.butlast`, `arr.drop-last` and the chunks returned by array partition
helpers are borrowed slice views. Their input must outlive them.

Eager builders:

```clojure
(arr.map label xs)
(arr.filter active? xs)
(arr.remove archived? xs)
(arr.keep parse xs)
(arr.mapcat children xs)
(arr.reverse xs)
(arr.sort xs)
(arr.sort-by .name xs)
(arr.distinct xs)
(arr.partition 20 xs)
(arr.group-by .owner xs)
```

These return owned collections. They do not mutate the input.
Partition helpers own the outer dynamic array; their inner chunks are borrowed
slices.

Scans do not allocate output collections:

```clojure
(arr.reduce + 0 xs)
(arr.find urgent? xs)
(arr.some? urgent? xs)
(arr.every? valid? xs)
(arr.min-by .score xs)
(arr.max-by .score xs)
```

Bounded producers return owned arrays in ordinary expression position:

```clojure
(arr.range 0 10)
(arr.repeat 4 value)
(arr.repeatedly 4 make-value)
(arr.iterate 4 next-value initial)
(arr.cycle 10 xs)
(arr.take-nth 2 xs)
```

They stream without building an array when used directly by `for`, `into`, or
`transduce`.

## Mutation

Names ending in `!` mutate existing storage:

```clojure
(arr.push! xs value)
(arr.map! normalize xs)
(arr.filter! keep? xs)
(arr.reverse! xs)
(arr.sort-by! .name xs)
(arr.into! xs more)
```

Helpers that can resize an array require an owned dynamic array binding.

Use direct place operations for local mutation:

```clojure
(set! user.name "Ada")
(mut! total += amount)
(update! user.score + bonus)
(delete! lookup key)
```

`assoc` and `update` return changed struct copies:

```clojure
(-> user
    (assoc .name "Ada")
    (update .score + 10))
```

## Maps And Sets

Map constructors and persistent-style helpers return owned maps:

```clojure
(map.empty string int)
(map.of string int {"a" 1 "b" 2})
(map.assoc scores "Ada" 42)
(map.dissoc scores "Ada")
(map.merge defaults overrides)
```

Bang variants mutate an existing map:

```clojure
(map.assoc! scores "Ada" 42)
(map.dissoc! scores "Ada")
(map.merge! scores updates)
```

`map.keys` and `map.vals` return owned dynamic arrays.

Sets use an Odin map-backed representation:

```clojure
(set.of keyword [:open :closed])
(set.union lhs rhs)
(set.intersection lhs rhs)
(set.difference lhs rhs)
(set.add! values :open)
(set.remove! values :closed)
```

Non-bang set operations return owned sets. Bang operations mutate the target.

## Strings

String views borrow from their input:

```clojure
(str.slice text 0 4)
(str.trim text)
(str.trim-prefix text "prefix-")
```

String builders and transformations return owned values:

```clojure
(str.join parts ", ")
(str.replace text "old" "new")
(str.lower text)
(str.upper text)
```

`str.split` returns an owned slice of borrowed string views.

## Struct Of Arrays

Odin's struct-of-arrays layout stores each struct field in a separate
contiguous column. This is useful when loops process one or two fields across
many values.

```clojure
(import soa "kvist:soa")

(defstruct Particle [
  x: f32
  y: f32
  mass: f32
])

(let [particles (soa.make Particle 1024) :defer]
  (soa.push! &particles (Particle :x 1 :y 2 :mass 3))
  (set! particles.x[0] 4)
  (soa.scale! particles .mass 0.5))
```

`soa.make` returns owned `#soa[dynamic]T` storage with optional initial
capacity. `#soa[N]T` is fixed storage. Dynamic storage supports:

```clojure
(soa.push! &particles particle)
(soa.reserve! particles capacity)
(soa.resize! particles count)
(soa.clear! particles)
(soa.remove-ordered-at! particles index)
(soa.remove-unordered-at! particles index)
```

Columns are ordinary indexed arrays. The package also expands column operations
to direct loops:

```clojure
(soa.fill! particles .mass 1.0)
(soa.copy! particles .x .y)
(soa.axpy! particles .x factor .y)
(soa.clamp! particles .mass 0.0 10.0)
(soa.sum-into! total particles .mass)
```

Update several fields at one index with `soa.update!`. The selected field names
are available inside their expressions:

```clojure
(soa.update! particles i
  .x (+ x 1)
  .y (+ y 1))
```

`soa.zip` creates a struct-of-arrays view over columns, and `soa.unzip` returns
the columns. `soa.fields` and `soa.types` expose compile-time field metadata.
See the [package source](../src/kvist/soa/soa.kvist) and
[example](../examples/packages/soa.kvist) for the complete surface.

## Ownership

The common rules are:

- view helpers borrow;
- eager builders return owned collections;
- bang helpers mutate and return no replacement collection;
- scans return scalars or small tuples;
- proven non-escaping owned strings, slices, dynamic arrays, SOA values, and
  maps receive deterministic scope cleanup; ambiguous transfers and custom
  resources must be returned or cleaned up explicitly;
- native containers holding managed `Data` values need an explicit ownership
  contract.

```clojure
(let [active (arr.filter active? users) :defer
      names (arr.map .name active) :defer]
  (println names))
```

Each eager step above allocates. Use a fused [transform](transforms.md), a
mutating helper, or a direct `for` loop when intermediate collections are not
useful values.

See [the package tour](../examples/collections/package-tour.kvist) and
[the sequence examples](../examples/collections/sequences.kvist).
