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
  (into [dynamic]U (mapcat f) xs))
```

The compiler checks that the callback returns a slice. It infers `U` from
the element type. The tests use a named function, a field selector and
one overload group with two receiver types. For the reduction-only
interval the generated Odin calls the registered reducer directly.

The static parameter `$f` is visible inside the generated loop. A named
callback becomes `f(kvist_item)` and a selector becomes a direct field
read. An inline function that closes over a value passes that value
through the reduction state. The push suite checks a composed predicate
and projection with two different functions of the same signature and
with captures in either or both positions.

The callback must return a borrowed slice. A known fresh buffer is
rejected at the call to `collect.expand`. Use `(mapcat fresh)` directly
when the transform needs to delete each new buffer. The compiler cannot
prove the ownership of arbitrary foreign slices. Static forwarding here
is limited to unary, single-result callbacks. Ordinary runtime locals
still need a typed function literal. The
[sequences experiment](../core-foundations/README.md#p57-one-spelling-for-composition)
uses a Kvist macro to expose both arities of `mapcat`. Its two-argument
form uses the same step for a known collection result. It falls back
to `collect.expand` for selectors and overloads. See the
[ownership comparison](../core-foundations/expansion/README.md).

### Capturing two local values

The [standard suite](main.kvist) compares two captured functions
with the [local transform](../../docs/transforms.md#forward-a-function-into-a-step)
they express. With `threshold` equal to 1 and `bias` equal to 10, the
following call on `0 1 2 3` gives 25.

```clojure
(selected-sum (fn [x: int] -> bool (> x threshold))
              (fn [x: int] -> int (+ x bias)) xs)
```

Each captured callback has its own parameter position and capture
count. Only those shapes and field selectors affect the generated
wrapper signature. A specialization can therefore serve different
calls with the same shape. Separate compile-time identities keep Odin
from reusing the first procedure body when two procedures with the
same signature pass through another function.

Tests cover overlapping captures, borrowed slices, managed Data,
shadowing, a selector beside a captured function, generated type
names and passing an ordinary argument between callbacks. Each
callback must stay within the call. These rules apply to fully
specified positional calls. Thread launch has a separate contract.

The [reduction-only suite](push/main.kvist) also combines two captures
with `(take 1)`. An interval starting at 0 offers exactly three inputs
before the first accepted value, 2, produces 12 and stops the source.
The [verifier](verify.py) forwards a pair across package boundaries,
edits a callback body without changing its size or timestamp and checks
both cached and uncached results.

### Key lifetime

The native `collect.distinct-by` uses a Kvist `reduce` with a temporary
Odin map and keeps the first value for each key. Its keys must be valid
native map keys with storage that lasts through the reduction. A native
array of Data items retains each selected item before releasing the
input. Structural Data keys use the existing Data path. Standard
`distinct-by` transforms use Data. The [native key trial](../native-keys/README.md)
also accepts concrete keys that can be copied into independent storage.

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
