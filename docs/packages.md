# Packages

Kvist ships its language and runtime support as source packages. Installed
packages live directly under the Kvist root and use `kvist:*` imports:

```clojure
(import arr "kvist:arr")
(import test "kvist:test")
```

`core` is referred automatically. An explicit [`:refer` import](language.md#imports-and-exports)
takes precedence over an automatic core name. Use `(import core "kvist:core")`
and a qualified call such as `(core.count xs)` to select the core helper
when another package provides the same name.

This also works for native array mutation in both compiler modes. With
`(import "kvist:data" :refer [append])`, the bare name builds a new Data
value. Use `(core.append (addr buffer) 1 2)` to append both integers to
a native dynamic array. The native operation keeps its usual ownership
transfer rules even when a local function is also named `append`.

Run `kvist root` to print the active package root. Resolution uses `KVIST_ROOT`
when set; otherwise it uses the installed `bin/kvist` layout or `src/kvist`
beside a source-built compiler. It never searches the current directory or an
importing repository for shipped packages.

## Fields of package bindings

A package can export a record binding. A caller can read a direct field
when the binding's annotation or constructor identifies a declared record.
The record may come from another package. A macro such as `(f.attr 6)`
can also expand to the constructor. Kvist checks the field against the
expanded declaration without evaluating the macro a second time. The
binding itself may also be generated. For instance, a macro that emits
`(def owner-attr (attr 3))` can make `a.owner-attr.key` available through
the package where the macro was called.

```clojure
;; In the billing package
(defstruct Days [key: v.Number])
(def terms (Days (v.Number 6)))

;; In a consumer
(import b "./billing")
(v.quantity 42 b.terms.key 0)
```

The compiler checks the exported binding and its declared field.
A private binding, a misspelled field and a field on the type name
are rejected. Inside the defining package an expression such as
`org-number.key` also keeps its package qualifier when the record
constructor comes from another package. A local binding still takes
precedence. See the [package tests](../tests/compiler_binding_fields_test.odin).

### Re-exporting an enum

Given a public `(defenum State [Ready Failed])` in package `a`, another
package can import it and write `(def State a.State)`. A caller importing
that second package as `b` can use `b.State.Ready`. The alias carries
only the public enum members. A private alias and a misspelled member
are still rejected.

## Shipped Language Packages

- `kvist:core` - auto-referred macros, [identity](#identity), basic helpers and [collection operations](#core-collections). Import [function composition](#composing-functions) and [native map helpers](#selecting-keys-and-updating-values) explicitly.
- `kvist:protocols` - register a named [static protocol](protocols.md) implementation with `extend-type`.
- `kvist:data` - traversal and typed access for first-class quoted `Data`.
- `kvist:edn` - parse and render first-class `Data` as EDN text.
- `kvist:bit` - bitwise integer operations.
- `kvist:arr` - concrete array, slice, transform, and sorting helpers.
- `kvist:coll` - [collection protocols](#collection-protocols-and-helpers), cursor adapters, [counting](#counting-by-a-key) and [selection by key](#selecting-by-a-key).
- `kvist:runs` - [resume a scan of consecutive keys](protocols.md#resuming-at-a-change-of-key).
- `kvist:batch` - [write bounded batches](#writing-bounded-batches) with caller-owned storage.
- `kvist:map` - map construction and update helpers.
- `kvist:set` - set operations over map-backed storage.
- `kvist:str` - string views, builders, transforms, and search helpers.
- `kvist:soa` - source macros around Odin struct-of-arrays storage.
- `kvist:parallel` - task and bounded parallel collection helpers.
- `kvist:test` - tests, assertions, fixtures, and table checks.
- `kvist:regex` - owned regular-expression compilation and matching helpers.

See [sequences.md](sequences.md), [parallel.md](parallel.md), and
[testing.md](testing.md) for the larger package surfaces.

## Identity

`identity` returns its argument unchanged. For example, a projection
such as `.amount` selects a field. Pass `identity` when the whole item
is already the value you want. No import is required.

```clojure
(def keep-values (map identity))

(defn total [xs: []int] -> int
  (transduce keep-values + 0 xs))
```

The [implementation](../src/kvist/coll/identity.kvist) is a generic
Kvist function. The standard compiler infers a simple unary callback's
input from an item of plain value type or Data. The callback can return
the same type or a fixed scalar. User functions follow the same rule.
An eager `(map identity xs)` builds a result collection. The saved step
above runs directly in the reduction.

An explicit `:refer` or a local binding takes precedence. With
`(import core "kvist:core")`, `core.identity` remains available.
Passing a native slice through `identity` preserves its storage and
[lifetime](ownership.md#views-across-array-growth). A fresh native
slice that requires `:defer` still needs it. For a newly mapped dynamic
array of plain values, `(identity (map f xs))` preserves the inferred
cleanup. See the [ownership cases](../experiments/core-foundations/automatic-identity/README.md#value-and-ownership-rules).

## Composing functions

Import the [Kvist implementations](../src/kvist/core/functions.kvist)
under an alias or use `(import "kvist:core" :refer [comp complement every-pred some-fn])`.

```clojure
(import f "kvist:core")
(defn add-one [x: int] -> int (+ x 1))
(defn twice [x: int] -> int (* 2 x))
(defn positive? [x: int] -> bool (> x 0))
(defn small? [x: int] -> bool (< x 4))

(def score (f.comp twice add-one))
(def inside? (f.every-pred positive? small?))
(def outside? (f.complement inside?))
(def accepted (comp (filter inside?) (map score)))
```

`(score 2)` gives `6`. The inner call runs first, just as in
`(twice (add-one 2))`. For a transform, `comp` keeps the written step
order. `accepted` filters before it scores. Referring `comp` explicitly
allows both uses in the same file. A file without that import keeps
the usual [transform syntax](transforms.md).

| Helper | Contract |
|---|---|
| `(f.comp outer inner)` | Apply the rightmost function first. Adjacent input and result types must match. |
| `(f.complement p)` | Negate the boolean returned by `p`. |
| `(f.every-pred p q)` | Try predicates from the left and stop at the first false value. |
| `(f.some-fn p q)` | Try predicates from the left and stop at the first true value. |

Bind the result in an unannotated top-level `def` or a simple `let`.
Use named unary procedures with explicit scalar input and result types.
Predicates must accept the same type and return `bool`. The argument is
evaluated once. `comp`, `every-pred` and `some-fn` accept one or more
operands. A previously defined top-level composition can serve as an
operand. A local function value, a generic procedure or a storage-bearing
signature needs an explicit wrapper with the appropriate lifetime rules.

The compiler supplies signatures during expansion. The resulting
procedure contains direct calls. There is no runtime chain of closures.
See the [runnable example](../examples/language/composition.kvist).

## Selecting keys and updating values

Use `select-keys` to keep the requested entries of a native map and
`update-vals` to apply a function to each remaining value. Both return
new tables. Import them explicitly or call them through a core alias.

```clojure
(import "kvist:core" :refer [select-keys update-vals])

(defn available? [n: int] -> bool (> n 0))

(defn main []
  (let [stock (map[string]int {"ready" 4 "empty" 0 "other" 7})
        flags (-> stock
                  (select-keys ["ready" "missing" "empty" "ready"])
                  (update-vals available?))]
    (println (count flags)
             (get flags "empty" true)
             (contains? flags "missing"))))
```

This prints `2 false false`. The zero quantity is present. Its flag
is false, so `get` ignores the fallback. The missing key stays absent.
Requesting a key twice still gives one entry.

- `(select-keys source keys)` takes a map and a slice of keys. A literal
  vector in that position uses the map's key type. Kvist probes the map
  once per request and copies each matching value into the new table.
- `(update-vals source f)` keeps the original keys. The static callback
  runs once per entry in native map iteration order. It can change the
  value type, as in the example from `int` to `bool`. Avoid mutating
  the table while traversing it.

The [implementations](../src/kvist/core/maps.kvist) copy native values
by Odin's usual rules. Each table has its own storage. A copied string,
slice or pointer still refers to its original backing storage. In
particular, `select-keys` stores keys from the **request**, so keep
their bytes alive too. The [tracked tests](../experiments/core-foundations/native-maps/README.md)
show explicit table cleanup for borrowed byte slices.

A function can return the pipeline directly. With the string keys
and plain values above, Kvist releases the intermediate table and
returns the final one to the caller. The [Vev comparison](../experiments/core-foundations/native-maps/vev/README.md)
measured two allocations for the pipeline. For a single ordered report,
walk the original list and check membership directly to avoid both.

For managed Data maps use `(data.select-keys source keys)` and
`(data.update-vals f source)` from [kvist:data](data.md). The callback
comes first, so use `(data.update-vals f (data.select-keys source keys))`
or thread the selected Data map with `->>`. These operations retain
references and distinguish a present nil from a missing key. If output
order matters, walk the original requests and look up each result, as
in the [profile comparison](../experiments/core-foundations/native-maps/profiles/README.md).

### Combining and folding native maps

Use `merge-with` when two tables have the same key and value types.
Use `reduce-kv` to visit both keys and values without building an
array of entries. Import them explicitly from `kvist:core`.

```clojure
(package main)
(import "kvist:core" :refer [merge-with reduce-kv])

(defn add [a: int b: int] -> int (+ a b))
(defn units [n: int sku: string qty: int] -> int
  (if (= sku "sample") n (+ n qty)))

(defn main []
  (let [east (map[string]int {"tea" 0 "coffee" 4})
        west (map[string]int {"tea" 3 "sample" 5})]
    (println (->> (merge-with add east west)
                  (reduce-kv units 0)))))
```

This prints `7`. The zero on the left counts as present, so `add` runs
once for tea. Only the fold ignores the sample. Both functions take
a static callback. The map order is unspecified. Use a loop if you
need to stop early or control cleanup for each entry.

- `(merge-with f left right)` builds one new table. For equal keys it
  copies the left key and calls `(f left-value right-value)` once.
  Entries found on just one side pass through. Keep the storage behind
  copied keys and values alive. Use a binding when you need to manage
  the result's lifetime explicitly.
- `(reduce-kv f init source)` calls `(f acc key value)` once per entry.
  On an empty table it returns `init`. The loop itself does not allocate.
  Here the compiler sees a loop reading the temporary map and a scalar
  result. It releases the table after the call.

Use `data.merge-with` and `data.reduce-kv` for [managed maps](data.md),
or `arr.reduce-indexed` when the key is an array position.

## Core collections

The standard compiler makes these operations available without an import.
The [invoice example](../experiments/static-extensions/stdlib/implicit/main.kvist)
prints `165`. Each eager step produces a concrete result. Kvist releases
the two temporary arrays after their last use.

```clojure
(defn paid-total [invoices: []Invoice] -> int
  (->> invoices
       (filter paid?)
       (map amount)
       (reduce + 0)))
```

| Available through core | Operations |
|---|---|
| Size and indexing | `count`, `empty?`, `nth` |
| Traversal | `map`, `map-indexed`, `filter`, `remove`, `keep`, `keep-indexed`, `reduce`, `reductions`, `run!`, `into` |
| Prefixes and suffixes | `take`, `drop`, `take-while`, `drop-while` |
| Sampling and adjacent items | `take-nth`, `dedupe`, `interpose` |
| Queries and grouping | `first`, `second`, `last`, `count-if`, `every?`, `not-every?`, `not-any?`, `find`, `find-index`, `some`, `distinct`, `frequencies`, `group-by` |

For qualified access, use `(import core "kvist:core")` and call
`(core.map f xs)`. An explicit `:refer` wins over the automatic name.
For example, after `(import "kvist:arr" :refer [nth])`, use `(nth i xs)`
for the array helper and `(core.nth xs i)` for the generic operation.

Use `first`, `second` or `last` to select an item when a collection might
be too short. Check the second result even if the item is zero or Data
`nil`. Both are valid items.

```clojure
(let [[item found] (second ([]int [7 0]))]
  (when found (println item)))  ; prints 0
```

These operations work with any Reducible, including sources without a
length or an index. They preserve the item's usual ownership rules.
A selected Data value can outlive its source. A borrowed native view
still needs its backing storage. The single-result helpers in `kvist:arr`
and `kvist:data` keep their own contracts.

Use `find-index` when you only need the position of the first match.
The predicate receives one item at a time. The result counts from zero
in traversal order. An empty input or a miss returns `-1`.

```clojure
(defstruct Entry [id: string])

(defn position [entries: []Entry id: string] -> int
  (find-index (fn [entry: Entry] -> bool (= entry.id id)) entries))
```

Check that the position is nonnegative before indexing an array. A
reduction-only source can report a position even when it has no `nth`.
If the predicate needs the index or you also need the item, use
`arr.find-indexed` or `data.find-indexed` for `[index value ok]`.
The [alert router comparison](../experiments/core-foundations/index-search/README.md)
covers duplicate matches and captured keys.

Use `some` when you want a value computed from the first successful
item. Its callback returns a value and a boolean, just like native
`keep`. A search stops on the first `true` and builds no intermediate
collection. This callback works for both searches and eager selection.

```clojure
(defstruct Invoice [amount: int paid: bool])

(defn payment [row: Invoice] -> [value: int, ok: bool]
  (return row.amount row.paid))

(let [rows ([]Invoice [(Invoice 50 false) (Invoice 0 true) (Invoice 70 true)])
      [amount paid] (some payment rows)
      payments (keep payment rows) :defer]
  (when paid (println amount))  ; 0
  (println payments))           ; [0, 70]
```

Clojure's `some` tests the truth of each result. Kvist uses the explicit
flag even for sequential Data. A successful result can be `false`, zero
or Data `nil`. Check the flag to distinguish these from a miss. A returned
native view still borrows its backing storage.

If the callback returns a fresh native buffer on success, the caller
owns it. For `keep` and `keep-indexed`, free each owned result as well
as the outer array. On a miss these three operations discard the value.
For a direct named function or `fn` with native inputs, Kvist releases
a rejected `[dynamic]T` when `T` is plain and every return is proven
fresh or zero. Two callbacks with identical signatures can have different
ownership. A borrowed array must stay live on both paths. For mixed or
indirect callbacks, handle scratch storage in the callback and return
`(zero [dynamic]T)` on a miss. See the [tracked examples](../examples/coverage/packages/core-collection-tests.kvist).

Use `find` when a boolean predicate selects the item itself.
The [backup check](../experiments/core-foundations/first-success/README.md)
compares both operations with a direct loop.

The implementation lives in `kvist:coll`. The compiler selects an operation
from the static type of the source. A two-argument `map` produces a new dynamic
array for native inputs or a Data vector for sequential Data. A one-argument
`map` in a transform runs inside its consumer. See the
[runtime tests](../examples/coverage/packages/core-collection-tests.kvist)
for eager and fused versions of the same computation.

For a known native input length, `map` and `map-indexed` reserve space for
every item. `filter`, `remove`, `keep` and `keep-indexed` wait for the first
match. A large result can grow several times. Capacity is an implementation
detail. The [measurements](../experiments/static-extensions/capacity/README.md)
include empty, sparse and dense selections.

A generic wrapper can name the element type with `[]$T` or `[dynamic]$T`.
The compiler checks field access once it knows the element type. For
example, this function accepts a slice of records whose `amount` field
can be compared with an integer.

```clojure
(defn over [rows: []$T, limit: int] -> [dynamic]T
  (filter (fn [row: T] -> bool (> row.amount limit)) rows))
```

### Prefixes and suffixes

With a source argument, `take`, `drop`, `take-while` and `drop-while` run
immediately. Native inputs yield an owned dynamic array. Sequential Data
yields an owned Data vector. Each keeps the original item order.

```clojure
(def page (comp (drop 1) (take 2)))

(let [xs ([]int [10 20 30 40])
      eager (->> xs (drop 1) (take 2))
      fused (into [dynamic]int page xs)]
  (println eager fused))  ; [20, 30] [20, 30]
```

The eager pipeline builds a suffix containing 20, 30 and 40, then copies
its first two items. The named transform reads only the first three
items and builds the final result directly. Either approach works on
[a reduction-only source](../experiments/static-extensions/reduction-only/selection.kvist)
with no length or index.

Use `(arr.take n xs)` or `(arr.drop n xs)` from `kvist:arr` for a borrowed
slice. Writing through it updates the original array. The eager core
operations give the result independent slots. Items follow normal copy
semantics, so a slice stored in one of those slots still borrows its
backing storage.

### Selecting successful results

On native inputs and experimental user-defined reducers, `keep` expects two results.
The boolean decides whether to include the first result. The two names
are up to you. `keep-indexed` also passes the zero-based input index.

```clojure
(defn select-position [i: int, x: int] -> [position: i64, found: bool]
  (return (i64 i) (= 0 (% x 2))))

(defn positions [xs: $C] -> [dynamic]i64
  (keep-indexed select-position xs))
```

`(positions ([]int [1 2 3 4 5]))` returns the positions `1` and `3`.
The [same function](../experiments/static-extensions/access/main.kvist)
also works on a single-pass stream. Each call compiles to a concrete
procedure. To combine this step with a limit in one traversal, use
[`(comp (keep-indexed select-position) (take 2))`](transforms.md#steps).

With a sequential Data input, the eager operations follow `data.keep`
and `data.keep-indexed`. The callback returns a single Data value.
Only `nil` is omitted. A callback that returns its argument unchanged
turns `[false nil 0 ""]` into `[false 0 ""]`.

### Sampling and adjacent items

With a source, `(take-nth 3 xs)` immediately collects positions 0, 3, 6
and so on. Without a source, [`(take-nth 3)`](transforms.md#steps) is a
reusable transform. A zero or negative stride gives an empty result
without requesting any items. Both `dedupe` and `interpose` require a source.

Use `dedupe` when only consecutive repetitions should collapse. Each new
run starts with the next different value. Use `distinct` to keep each
value only once across the whole input.

```clojure
(let [xs ([]int [1 1 2 2 1 1])
      runs (dedupe xs)
      sampled (take-nth 3 xs)
      joined (interpose 0 runs)]
  (println runs sampled joined))  ; [1, 2, 1] [1, 2] [1, 0, 2, 0, 1]
```

These eager calls accept a Reducible and return an owned dynamic array.
A sequential Data input yields an owned Data vector. `dedupe` compares
native items with Odin equality and Data items structurally. It only
needs the previous output item, so it works without a table of seen keys.

### Keeping the results alive

A native array of built-in `Data` holds a reference to each item. Filtering
it retains selected items. The same rule applies to the prefix and suffix
operations and to `take-nth`, `dedupe`, `interpose`, `remove`, `into`,
`distinct` and `group-by`. Each inserted Data separator also gets its own
reference. A function can return the result after a temporary input or
separator has been released. Native views still borrow their backing storage.

```clojure
(defn wrap [x: int] -> Data [x])
(defn positive? [row: Data] -> bool (> (data.int (nth row 0)) 0))

(defn selected-rows [xs: []int] -> [dynamic]Data
  (->> xs (map wrap) (filter positive?)))
```

Here `data` is an alias for `kvist:data`. The [memory-tracked tests](../experiments/static-extensions/stdlib/implicit/managed/main.kvist)
read the rows after the function returns. A string view into an item
still needs its owner. Copy the string if it must outlive the item.

For a native map of dynamic Data arrays, clean up each bucket before the
map. The [grouping test](../experiments/static-extensions/stdlib/implicit/managed/main.kvist)
uses the following cleanup inside the scope of `groups`.

```clojure
(defer (for [_ bucket groups] (data.delete-owned-array! bucket))
       (delete groups))
```

`distinct` on a slice, fixed array or dynamic array of Data preserves the
first occurrence using structural equality. It can take quadratic time.
Native `frequencies` and `group-by` require valid Odin map keys. For
structural frequency counts, use a sequential Data value as the source.

### A final value, a history or an effect

Use the same step for a single result and for a history. For example,
the closing balance alone hides an overdraft.

```clojure
(defn show! [balance: int] (println balance))

(let [changes ([]int [-15 -40 12])
      closing (reduce + 50 changes)
      history (reductions + 50 changes)]
  (println closing)      ; 7
  (run! show! history))  ; 50, 35, -5, 7 on separate lines
```

`reductions` takes an explicit initial value. It accepts `+` or a typed
function from an accumulator and an item to the next accumulator.
The [complete example](../examples/collections/running-balances.kvist)
uses a record to track the lowest balance too. Each call reads its
source once. On a forward-only reader, the second call would begin
where the first finished.

The history is an eager, owned dynamic array with one more value than
the input. Empty input yields the initial value alone. Data values
stay alive in the array. Native values follow Odin copy semantics,
so a series of pointers to one mutable object still points at that
object. Use a value record or make an explicit copy for each snapshot.

`run!` takes a one-argument function with no return value. It visits
every item in order without building a result collection. For an effect
that can fail and must stop, use `reduce` with an inline `reduced` exit.
A [reader](protocols.md#reading-from-a-cursor) can also report its own
error. Check its status before accepting a partial result.

### Choosing an operation

| Expression | Contract |
|---|---|
| `(count xs)`, `(empty? xs)` | Use the existing length operations or a Counted implementation. |
| `(nth xs i)` | Read zero-based index `i`. Native indexing requires an in-bounds index. Data follows `data.nth`. |
| `(reduce step init xs)` | Start with `init`, including for empty inputs. An inline reducer can stop with `(reduced value)`. |
| `(reductions step init xs)` | Collect the initial value and each successive accumulator in an owned dynamic array. |
| `(run! visit! xs)` | Visit every item in order for its effects. Returns no value. |
| `(first xs)`, `(second xs)` | Stop at the requested item and return it with `true`. If missing, return the item's zero value with `false`. |
| `(last xs)` | Traverse the entire input once and return the final item with `true`. Empty inputs return the item's zero value with `false`. |
| `(find pred xs)` | Stop at the first match and return two values, the item and `true`. On a miss return the item's zero value and `false`. |
| `(find-index pred xs)` | Stop at the first match and return its zero-based position, or `-1` if absent. |
| `(some f xs)` | Stop at the first successful `[value ok]` from `f`. A miss returns the result type's zero value and `false`. |
| `(take n xs)` | Return up to `n` items. A nonpositive count reads no items. |
| `(drop n xs)` | Skip up to `n` items and collect the rest. A nonpositive count skips nothing. |
| `(take-while pred xs)` | Collect the initial run of matching items. Read through the first miss and stop. |
| `(drop-while pred xs)` | Skip the initial run of matches. Keep the first miss and everything after it without calling the predicate again. |
| `(take-nth n xs)` | Collect items at indices 0, n, 2n and so on. A nonpositive stride reads no items. |
| `(dedupe xs)` | Keep the first item of each consecutive run of equal values. |
| `(interpose separator xs)` | Insert a separator between each pair of adjacent items. Empty and singleton inputs need no separator. |
| `(remove pred xs)` | Exclude matching items and preserve the order of the rest. |
| `(not-any? pred xs)` | Stop and return `false` at the first match. Empty inputs return `true`. |
| `(not-every? pred xs)` | Stop and return `true` at the first failure. Empty inputs return `false`. |
| `(every? pred xs)` | Stop at the first failure. Empty inputs return `true`. |
| `(into target xs)` | Append to a copy of the target. The transform form `(into Target xf xs)` consumes the source in one pass. |
| `(group-by f xs)` | Preserve input order inside each group. Native results own both a map and the buffers for its groups. |

Local names take precedence over automatic names. The compiler distinguishes
`(map K V)` and `(distinct T)` in type positions from calls in expressions.
The [macro examples](../experiments/static-extensions/stdlib/implicit/templates/main.kvist)
show how a template can emit a pipeline while the macro still uses its
own compile-time collection helpers.

### Collection protocols and helpers

Import `kvist:coll` explicitly to name a [collection contract](protocols.md#collection-contracts)
or call a qualified helper. The usual consumers remain available automatically.
A [compressed signal](../experiments/collection-contracts/README.md) implements
reduction with one named procedure in standard Kvist.

```clojure
(import coll "kvist:coll")
(import "kvist:protocols" :refer [extend-type])
(extend-type Signal coll.Reducible (reduce-step reduce-signal))
```

Some operations stay qualified. `(coll.some? pred xs)` returns a boolean
and stops at the first match. Keeping it qualified leaves room for a
one-argument presence check. `(coll.first-item xs)` reads index zero and
requires a nonempty native input. `(coll.collect f xs)` always builds a
native dynamic array, even for Data input. Adapter authors can use
[`coll.reduce-cursor`](protocols.md#reading-from-a-cursor) to drive a
reader one item at a time.

Use `extend-type` from `kvist:protocols` to register a type with Counted,
Indexed or Reducible. A registration in the struct's own package follows
the struct through imports. For a [separate adapter](protocols.md#what-the-application-chooses),
declare it in the application package or import its package directly.
The compiler selects the target statically. A single implementation of
`reduce-step` supports the positional queries and [fused transforms](transforms.md#sources)
as well as eager reduction. Supply an iterator for `for` loops.

Build with `-define:KVIST_EXPERIMENTAL_EXTENSIONS=true` for inline
implementations, multiple methods and automatic registration of an
iterator with `coll.reducible-from`. In the experimental
[conveyor application](../experiments/static-extensions/dispatch/README.md)
the entry package imports only `plan`. The planner imports `belt`, which
defines `Belt` and registers its reduction, size and indexing operations.

### Selecting exactly one item

Use `coll.single` when an extra item is an error. A report might need
exactly one matching tariff before it can bill any readings.

```clojure
(import coll "kvist:coll")

(let [[rate status] (coll.single ([]int [0]))]
  (when (= status .One) (println rate)))  ; 0
```

The second result has type `coll.Multiplicity`. On `.One` the first result
is the item, including zero or Data `nil`. On `.Empty` and `.Many` it is
the item type's zero value. Two equal items still count as `.Many`.
Any `Reducible` works. The query stops on the second item, so a cursor
can have unread input. Use `first` if later items do not matter.

A selected Data value retains its own reference. Native strings and
slices still borrow their backing storage, including inside records.
Keep that storage alive through the last use of the result. For a reader
that reuses its buffer on the next read, make a stable copy before
offering the item. See the [selection tests](../experiments/collection-contracts/selection/main.kvist).

### Counting by a key

Use `coll.count-by` for a native map of counts. It computes one key per
item of a `Reducible` and keeps one entry per distinct key. To accumulate
counts from more than one source, pass the same map to `coll.count-into!`.

```clojure
(import coll "kvist:coll")

(defstruct Event [code: int])
(let [morning ([]Event [(Event 3) (Event 2)])
      evening ([]Event [(Event 3) (Event 3)])
      counts (coll.count-by .code morning) :defer]
  (coll.count-into! .code (addr counts) evening)
  (println counts[2] counts[3]))  ; 1 3
```

The caller owns the map. A reader error can leave partial counts.
Use a separate map when a failed update must leave earlier totals intact.
Use `group-by` if you need the actual items in each bucket. For adjacent
keys in input order, see [runs](protocols.md#resuming-at-a-change-of-key).

**Keep borrowed keys alive.** A native string key copies a descriptor.
Its bytes must remain valid and unchanged through the last map access.
Kvist [checks returns](ownership.md#returning-a-count-map) for
common Data text projections, including updates to a local table
through `coll.count-into!` and `coll.by-key!`. The caller remains
responsible for the lifetime of keys in an existing table.
For counts that must outlive a Data source, use `(data.count-by data.retain xs)`
on Data keys. See [examples and storage measurements](../experiments/collection-contracts/counts/README.md).

### Reducing by key

A source can offer the same key many times. Use `coll.keyed` for one
running result, or `coll.by-key!` to keep one result per key in a native
map. Both take a projection returning two values and visit items in the
order supplied by the source. An empty source leaves the seed or table
unchanged.

```clojure
(import coll "kvist:coll")

(defstruct Charge [gate: int cents: int])
(defn entry [x: Charge] -> [key: int value: int]
  (return x.gate x.cents))

(defn spend [prior: int present?: bool gate: int cents: int]
    -> [next: int stop?: bool]
  (let [total (+ prior cents)]
    (return total (>= total 30))))

(let [bill ([]Charge [(Charge 7 15) (Charge 3 20) (Charge 7 15) (Charge 4 5)])
      totals (make (map int int)) :defer]
  (println (coll.by-key! entry spend (addr totals) bill))
  (println totals[7] totals[3] (len totals)))
```

This prints `true` and `30 20 2`. Gate 7 reaches the limit on its second
visit. The table includes that charge and the source stops before gate 4.

| Call | Step arguments | Result |
| --- | --- | --- |
| `(coll.keyed entry step init xs)` | accumulator, key, value | Final accumulator |
| `(coll.by-key! entry step dst xs)` | prior, present?, key, value | Whether the step stopped the source |
| `(coll.update-entry! step dst key value)` | prior, present?, key, value | Stop flag for this one update |

Each step returns the next value and a boolean. On a miss, the map
operations supply the zero value and `false`. A stored zero has
`present?` set to `true`. Both operations write before reporting a stop.
Check a fallible source separately. Earlier writes survive a read error.

The caller owns the table. Keep borrowed keys and values alive through
the last access. Neither update helper releases displaced storage.
To keep the last string for each scalar key after the source closes,
see [independent text indexes](#independent-text-indexes).
For immutable updates see [Data](data.md). For a single count per key
use `coll.count-by`. The [worked examples](../experiments/collection-contracts/keyed/README.md)
cover duplicate keys, early exit and reusing an existing table.

### Independent text indexes

Import `(import idx "kvist:coll/text-index")` and supply a projection
that returns a key and a string. Keys may be integers, booleans, enums
or runes. The package uses `coll.keyed` with any `Reducible` source.

* `(idx.build entry xs)` returns a map of copies and a success flag.
  It releases the partial index if allocation fails.
* `(idx.copy-into! entry (addr dst) xs)` updates an empty or exclusively
  managed table. On allocation failure it returns false and keeps all
  earlier updates.
* `(idx.refresh! entry accept? (addr dst) xs)` builds a replacement.
  After a successful build it calls `(accept? xs)` once. A true result
  replaces the whole table and releases the previous copies. Allocation
  failure or rejection returns false and preserves the old table.
* `(idx.destroy! (addr dst))` frees both the copies and the map.

Use the same allocator for all value operations. A fallible source
can expose a report to the [approval callback](../experiments/collection-contracts/refresh/README.md).
With `build` and `copy-into!`, check that report separately. See the [example and ownership rules](../experiments/collection-contracts/text-index/README.md)
and [replacement semantics](ownership.md#storing-and-replacing-text-values).

### Selecting by a key

`coll.min-by` and `coll.max-by` work with any `Reducible`. They evaluate
a key once per item and keep the first item on a tie. For example, two
suppliers offer the same price. The first one wins.

```clojure
(import coll "kvist:coll")

(defstruct Offer [id: int cost: int])
(defn cost [offer: Offer] -> int offer.cost)

(let [offers ([]Offer [(Offer 1 5) (Offer 2 0) (Offer 3 0)])
      [offer found] (coll.min-by cost offers)]
  (when found (println offer.id)))  ; 2
```

Empty input returns the item type's zero value and `false`. A score
of zero and a selected Data `nil` are both valid. Keys must support
native comparisons and stay valid until traversal ends. A string
borrowed from a stable array works. A view into a reader's refillable
buffer can change on the next read. Select a numeric key or copy the
needed bytes into stable storage first.

The existing `arr.min-by`, `arr.max-by`, `data.min-by` and `data.max-by`
use the same [selection rule](../src/kvist/coll/rank/rank.kvist).
A selected Data item can outlive the source. A native view keeps its
ordinary backing-storage requirements.

### Writing bounded batches

Import `kvist:batch` when a writer can process a group before the
reader moves on. The caller supplies the buffer. Its length determines
the number of items in a full batch. The library never collects the
whole source or allocates a second buffer.

```clojure
(import batch "kvist:batch")

(defn add! [total: ^int items: []int] -> batch.Decision
  (mut! total^ += (reduce + 0 items))
  .More)

(let [buffer (zero [2]int) scratch (slice buffer 0)
      total 0
      report (batch.consume! add! (addr total) scratch ([]int [3 4 5]))]
  (println total report.pending)  ; 7 1
  (batch.finish! add! (addr total) scratch (addr report))
  (println total))                ; 12
```

`consume!` calls the writer synchronously for every full batch. The
writer returns `.More` to continue, `.Stop` to accept that group and
stop, or `.Fail` to report a failed write. An empty buffer gives
`.NoSpace` without starting the reduction. After `.Stopped` or `.Failed`
there is no retry or further read. The writer owns any partial progress.

**Check the source before finishing.** A `.Drained` report means the
reduction ended. A file reader may have encountered an error. Only
after a clean end should the caller pass the same buffer, output and
report to `finish!`. It offers any pending items once and updates the
status. Check that status too. If the output must be atomic, stage
earlier writes until the whole operation succeeds.

To filter or project items before writing, use
[`batch.transduce!`](transforms.md#sending-transformed-items-in-batches).
It takes the output item type and a transform in addition to the
usual writer arguments. Both paths use the same buffer and final call.

Each batch is borrowed during the call. Copy values that must survive
the next batch. For managed items see [Data buffers](data.md#reusing-a-data-buffer).
The [peak readings example](../examples/collections/peak-readings.kvist)
selects one value per group. The [file](../experiments/collection-contracts/batches/README.md)
and [journal](../experiments/functional-vev/journal/README.md#indexing-a-buffered-journal-in-batches)
examples handle input errors and a final short group.

## Odin Packages

Kvist can import Odin's `core:*` and `vendor:*` packages directly. This includes
the standard packages for operating-system access, networking, text, encodings,
cryptography, math, concurrency, and maintained bindings such as raylib, SDL,
Vulkan, miniaudio, curl, and Lua.

See [odin.md](odin.md) for the model and examples.

## Optional Official Packages

Official non-core packages are maintained as independent source repositories:

- [kvist-lang/io](https://github.com/kvist-lang/io)
- [kvist-lang/json](https://github.com/kvist-lang/json)
- [kvist-lang/cli](https://github.com/kvist-lang/cli)
- [kvist-lang/html](https://github.com/kvist-lang/html)
- [kvist-lang/http](https://github.com/kvist-lang/http)

Place dependencies in the application repository and import their folders
relative to the declaring Kvist file:

```clojure
(import json "deps/json")
(import http "deps/http")
```

A direct import of `"model"` and a sibling package's import of `"../model"`
reach the same declaration when their normalized paths agree. Invoking
`kvist run app/main.kvist` from the parent or `kvist run main.kvist`
inside `app` preserves that identity. Different symbolic link paths can
lead to different relative dependencies and remain distinct.

The compiler does not fetch, register, or recognize these package names.
Copied directories, Git submodules, and other ways of populating `deps/` have
the same semantics because a dependency is simply a folder.

## Ownership

Helpers ending in `!` generally mutate existing storage. Helpers returning new
dynamic arrays, maps, sets, strings, or compiled regular expressions return
owned values; delete them explicitly, bind them with `:defer`, or return the
ownership. Slice and string-view helpers return borrowed views.
