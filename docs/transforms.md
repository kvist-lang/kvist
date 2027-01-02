# Transforms

Use a transform when several steps can share one traversal. In the
[invoice example](README.md#add-up-paid-invoices), only the total matters.

```clojure
(transduce (comp (filter .paid) (map .amount)) + 0 rows)
```

The compiler generates one loop with a running sum. If you also need
the paid invoices for a second report, keep the result of an
[eager filter](sequences.md) instead. Kvist has no lazy sequence runtime.

## Name a rule once

Suppose a billing report needs both total revenue and the two most
recent payments. The rule for a payment stays the same. Give it a name
with `def` and choose a result at each use.

```clojure
(def paid-totals
  (comp (filter paid?) (map order-total)))

(defn revenue [orders: []Order] -> int
  (transduce paid-totals + 0 orders))

(defn recent-payments [orders: []Order limit: int] -> [dynamic]int
  (let [recent (comp paid-totals (take limit))]
    (into [dynamic]int recent orders)))
```

Run the [billing example](../examples/collections/reusable-transforms.kvist)
with `./kvist run examples/collections/reusable-transforms.kvist`. The
orders arrive newest first. After refunds the payments are 100, 45 and
50. Revenue is 195 and the first two payments are `[100, 45]`.

Each consumer traverses its own source with fresh counters and buffers.
Reusing a name neither caches results nor makes a single-use source
replayable. For a short one-off operation, keep `comp` beside the source.

### When configuration runs

| Form | Use it when |
| --- | --- |
| `(def paid-totals (comp (filter paid?) (map order-total)))` | Several functions share the same rule. Use `def-` to keep it private to a package. |
| `(let [top (comp paid-totals (take (quota)))] ...)` | Several uses should share the limit chosen on entry to this binding. |
| `(deftransform top paid-totals (take (quota)))` | Each use should call `quota` again. The private form is `deftransform-`. |

```clojure
(let [top (comp paid-totals (take (quota)))
      subtotal (transduce top + 0 orders)
      payments (into [dynamic]int top orders)]
  (println subtotal payments))
```

Here `quota` runs once, even if the input is empty. Each traversal
starts with the full quota. A typed `fn` in a local transform captures
the current values of its locals. A copied pointer still points at the
same object. Normal borrowing and ownership rules apply.

A single step also works. `(def amounts (map order-total))` names a
transform. `(map order-total orders)` performs an eager map. Likewise,
`take`, `take-nth`, `drop`, `take-while` and `drop-while` accept a source to [run
immediately](packages.md#prefixes-and-suffixes). A user
function named `comp` keeps its ordinary meaning in an initializer.
Global `take`, `take-nth` and `drop` arguments in a `def` currently accept numeric
literals and named numeric constants. Use `let` for a computed limit.

Transform names are available in `comp` and the consumers below.
They can be aliased, imported and combined. They cannot be returned
from a function or stored in a runtime collection.

### Thread a source through transforms

In a `->>` thread, a consumer can take its transform from the steps
immediately before it. The steps run in source order in one traversal.

```clojure
(deftransform paid-amounts (filter paid?) (map order-total))

(->> orders paid-amounts (take 2) (transduce + 0))
;; Equivalent to
(transduce (comp paid-amounts (take 2)) + 0 orders)
```

Use a bare name for a `deftransform` declared in the same package.
The declaration can wrap a library step. An ordinary call breaks the
sequence, and a consumer with an explicit transform keeps it.

`(->> orders (map order-total) (into totals))` still runs the eager
`map`. With `into`, a step that requires a transform, such as `mapcat`,
`distinct-by` or the declared `paid-amounts`, selects the single traversal.
`(transduce + 0)` always needs a transform, so it also accepts a run of
steps that have eager forms.

### Forward a function into a step

A statically known callback parameter can be used directly in a unary
step. Give the parameter a `$` name and an explicit function signature.
The body uses the ordinary name without `$`.

```clojure
(defn selected-sum [$keep?: (fn [x: int] -> bool)
                    $project: (fn [x: int] -> int)
                    xs: []int] -> int
  (let [selected (comp (filter keep?) (map project))]
    (transduce selected + 0 xs)))
```

Each callback can capture its own local values. For `xs` equal to
`[-1 0 1 2 3]`, a threshold of 1 and a bias of 10, the following call
adds 12 and 13.

```clojure
(selected-sum (fn [x: int] -> bool (> x threshold))
              (fn [x: int] -> int (+ x bias)) xs)
```

A callback can also use the same local as another callback. The
compiler passes the captured values as ordinary arguments, checks
each callback for escape and preserves its identity through forwarding.
Use positional arguments and supply every parameter. To reuse a rule
in several traversals, the corresponding local transform is

```clojure
(let [rule (comp (filter (fn [x: int] -> bool (> x threshold)))
                 (map (fn [x: int] -> int (+ x bias))))]
  (transduce rule + 0 xs))
```

Forwarding requires one input and a single result with clear ownership.
A slice returned through this path must be borrowed. Use `(mapcat fresh)`
directly for a known allocating function so the step can release its
temporary slice, including on early exit. See the
[tracked examples](../experiments/core-expansion/main.kvist).

### Save a step with a local function

When the caller chooses a function at runtime, use an ordinary typed
parameter. A local transform saves its value when you bind the step.
You can reuse the same transform with different inputs.

```clojure
(defn first-pair [accept?: (fn [x: int] -> bool)
                  project: (fn [x: int] -> i64)
                  left: []int right: []int] -> i64
  (let [xf (comp (filter accept?) (map project) (take 1))]
    (+ (transduce xf + (i64 0) left)
       (transduce xf + (i64 0) right))))

(defn positive? [x: int] -> bool (> x 0))
(defn twice [x: int] -> i64 (* (i64 x) 2))

(first-pair positive? twice ([]int [-1 3 8]) ([]int [4 5]))  ;; 14
```

Each traversal has its own limit. Only 3 and 4 reach `twice`. Calling
the saved function can involve an indirect call. Kvist still selects
the source traversal statically. The same rule applies to `into`,
`arr.into!` and a `for` with `:transform`.

This works for scalar `map`, `filter`, `remove`, `take-while` and
`drop-while`. Predicates return `bool`. A local binding wins over a
package procedure of the same name. Later shadowing leaves the saved
value alone. For a step that handles borrowed storage, keep the body
visible so its lifetime can be checked. An opaque runtime signature
cannot tell the compiler which arguments escape.

## Using A Transform

Collect results with `into`:

```clojure
(let [totals (into [dynamic]int paid-totals orders) :defer]
  ...)
```

Reduce without collecting:

```clojure
(transduce paid-totals + 0 orders)
```

Extend the same rule for one report. Here `take` counts paid orders
after filtering. The next use of `paid-totals` still sees all payments.

```clojure
(transduce (comp paid-totals (take 3)) + 0 orders)
```

If several reports need that limit, give the refinement its own name.

```clojure
(def first-three-paid-totals (comp paid-totals (take 3)))
```

Run a loop:

```clojure
(for [total orders :transform paid-totals]
  (println total))
```

Append to an existing dynamic array:

```clojure
(arr.into! totals paid-totals orders)
```

Inline transforms use `comp`:

```clojure
(into [dynamic]string
  (comp
    (filter .active?)
    (map .name))
  users)
```

A single step can appear directly in any transform position.

## Steps

You can [write a stateful library step](#write-a-stateful-library-step)
or compose the following built-in steps.

```clojure
(map f)
(map-indexed f)
(mapcat f)
(filter pred)
(remove pred)
(keep f)
(keep-indexed f)
(take n)
(take-nth n)
(take-while pred)
(drop n)
(drop-while pred)
(distinct)
(distinct-by f)
```

`take-nth` keeps the first item that reaches it, then every nth item.
The counter belongs to the run. With a nonpositive stride the consumer
requests no items. A later `take` counts only the items that pass.

```clojure
(def samples (comp (take-nth 3) (take 2)))
(transduce samples + 0 ([]int [1 2 3 4 5 6]))  ;; 5, after reading 4 items
(into [dynamic]int samples ([]int [9 8 7 6]))  ;; [9, 6]
```

`distinct` and `distinct-by` are available for `Data` pipelines. Standard
native code can use `arr.distinct` or `arr.distinct-by`. The separate
[experimental native step](../experiments/native-keys/README.md) checks
the key lifetime and releases its map at the end of each traversal.

Callbacks can be named functions, typed inline `fn` forms, or field selectors
where supported:

```clojure
(let [minimum 40]
  (into [dynamic]int
    (comp
      (map (fn [order: Order] -> int order.amount))
      (filter (fn [amount: int] -> bool (> amount minimum))))
    orders))
```

`keep` and `keep-indexed` callbacks return two values, `[value ok]`.
Only successful results pass to the next step. A temporary Data result
is released even when the callback returns `false` or a later step stops.

A constant [Callable reader](protocols.md#calling-a-struct-value) with
a named result pair such as `[amount: int present: bool]` works in
`(into [dynamic]int (keep i.amount) rows)`. A recorded zero survives.
If the second result is an enum, use a function to decide which
statuses count as present.

An ordinary overload can serve as the reader. Kvist selects a single
member from the type reaching this step, plus the index type `int`
for `keep-indexed`. Then it checks the pair and its cleanup. A matching
return type cannot break a tie between two possible readers.

```clojure
(def- stored-days (keep b.payment-days))
(transduce stored-days + 0 rows)
```

In the [invoice example](../experiments/functional-vev/attributes/README.md),
`b.payment-days` takes either an entity or an integer ID. The entities in
`rows` select the reader. A stored zero reaches the reducer. An absent
term does not. The read function itself can remain private.

`map-indexed` and `keep-indexed` receive the zero-based index and the
item. The counter advances for each input reaching that step. Earlier
filters can skip an input. Rejecting a result still advances the counter.

```clojure
(defn select-index [i: int, x: int] -> [position: int, ok: bool]
  (return i (= 0 (% x 2))))

(transduce (comp (drop 1) (keep-indexed select-index) (take 2))
  + 0 ([]int [0 1 2 3 4 5 6]))
```

After `drop`, the first item is `1` at index zero. The two even items
are at indices `1` and `3`, so the sum is `4`. See the
[tracked tests](../examples/coverage/packages/transform-exit-tests.kvist).
The same names accept a second argument for an
[eager collection call](packages.md#selecting-successful-results).

### Native buffers returned by keep

A callback can allocate a row before it knows whether to keep it.
A saved transform and an inline step follow the same ownership rules.

```clojure
(defn project-row [x: int] -> [row: [dynamic]int, ok: bool]
  (return ([dynamic]int [x]) (> x 0)))

(def positive-rows (keep project-row))

(let [xs ([]int [-2 1 3])
      rows (into [dynamic][dynamic]int (comp positive-rows (take 1)) xs) :defer]
  (println rows[0][0])
  (for [row rows] (delete row)))
```

The first call allocates a buffer and returns false. Kvist deletes that
buffer. The second buffer reaches `rows`, so the caller can read it and
then delete it. The outer `:defer` releases the array of descriptors.
The callback never sees `3`.

For `keep` and `keep-indexed`, Kvist checks that every return produces
a fresh dynamic array of plain elements or nil. A later `filter`, `drop`
or `take-while` can still discard a successful projection. A scalar
reducer borrows the buffer until its step finishes, including a
`reduced` exit. A scalar mapping or a `mapcat` that yields scalars also
lets Kvist release the row after use. An accepted row passed directly
to `into`, `arr.into!` or a `for` body is yours to release or transfer.

A reducer or mapper that borrows a row cannot delete it. The compiler
also checks a direct `let` alias of the borrowed argument, including
sequential aliases and deferred cleanup. It cannot follow arbitrary
aliases through pointers. To take ownership of a surviving buffer, use
a consumer such as `into` or a transformed `for` as described above.

A callback returning a borrowed buffer on some paths needs explicit
ownership management. Free rejected allocations in the callback and
return nil for a miss. Keep the owner alive for borrowed results.
A local procedure can be called in a typed `fn` so it cannot inherit
the cleanup rules of a same-named package procedure.

### Mapping a temporary row

A slice of a projected row borrows its storage. Wrapping that slice in
a struct leaves the lifetime unchanged. A fresh dynamic array of plain
elements has its own storage.

```clojure
(defstruct Row-View [slots: []int])
(defn wrap-row [row: [dynamic]int] -> Row-View
  (Row-View (slice row 0)))
(defn copy-slots [slots: []int] -> [dynamic]int
  ([dynamic]int [slots[0]]))

(def views (comp positive-rows (map wrap-row)))
(def copies (comp views (map .slots) (map copy-slots)))

(let [xs ([]int [1 2 3])
      rows (into [dynamic][dynamic]int (comp copies (drop 1)) xs) :defer]
  (for [v xs :transform views]
    (println v.slots[0])
    (break))
  (for [row rows] (delete row)))
```

The first loop may read `v.slots` until it exits the iteration. Kvist
releases the original row on `break`, on rejection by a later guard
and after a plain reduction step, including `reduced`. Collecting
`views` directly loses the owner. Kvist diagnoses this for a known
slice of a temporary row or a record with one such slice and otherwise
plain fields. Keep the original row, or collect a copy as above.

For `map` and `map-indexed` on that path, a proven fresh dynamic array
or a whole `(make []T n)` of plain elements replaces the previous
owner. Kvist releases the discarded first copy in the example. The
caller releases each surviving copy. A view of a caller-owned source
can still be collected while the source stays alive. Mixed return
paths, opaque callbacks and arbitrary pointer aliases still require
explicit ownership management.

### Keeping a value in the accumulator

A reducer can read a temporary view during the step. Returning that
view would make the accumulator depend on a row whose lifetime ends
at the step boundary. To keep its contents, copy the plain elements.
Here `positive-rows` and `wrap-row` are the projections above.

```clojure
(import sl "core:slice")

(def projected-wrappers (comp positive-rows (map wrap-row)))

(let [xs ([]int [-1 2 3])
      initial (zero []int)
      first-copy (transduce projected-wrappers
                   (fn [acc: []int v: Row-View] -> []int
                     (reduced (sl.clone v.slots)))
                   initial xs)]
  (println first-copy)
  (delete first-copy))
```

The reducer stops at the first accepted row. The caller owns its
copy. Returning `acc` unchanged would also let Kvist release the
temporary row. Returning `v.slots` would produce a diagnostic, including
through `reduced`. A view into a caller-owned input can survive while
its original owner stays alive. A reducer can also take a whole fresh
copy supplied by a mapper. As with any explicit transfer, arrange
cleanup before replacing a previous owned accumulator.

The [slice and iterator tests](../examples/coverage/packages/transform-exit-tests.kvist)
and [static reduction adapter](../experiments/static-extensions/reduction-only/main.kvist)
exercise the same checks.

### Passing a reducer as an argument

A function parameter can serve as the reducer when the accumulator
and input are plain scalars. Each can have a different type. The
result must match the accumulator. For example, a caller can decide
how to combine the first two numbers.

```clojure
(defn first-two [step: (fn [a: int x: int] -> int) xs: []int] -> int
  (transduce (take 2) step 0 xs))

(defn sum-step [a: int x: int] -> int (+ a x))
(defn last-step [a: int x: int] -> int x)

(first-two sum-step ([]int [3 7 9]))   ;; 10
(first-two last-step ([]int [3 7 9]))  ;; 7
```

A local parameter wins over a same-named package procedure. Kvist
captures the function value once in the generated loop, as it does for
a typed literal calling `(step a x)`. The function argument can require
an indirect call. Source and transformation selection remain static.

For a reducer that receives a borrowed buffer, prefer a visible named
procedure or an inline `fn` so the compiler can inspect the body. Kvist
cannot deduce what an opaque function parameter retains from its
signature. If you call one inside a typed literal, check the lifetime
contract of that call.

## Early termination

`take` evaluates its limit once. A zero or negative limit allows a `defiter`
source to open and runs its declared disposal once, without calling `:next`.
Only values reaching the step count against its limit. The last admitted
value finishes all downstream processing, even if a filter rejects it or a
`mapcat` expands it. No further source pulls or upstream callbacks run.

Before `mapcat`, `take` counts inputs. After `mapcat`, it counts expanded
values across all inputs. For example, `pair` turns `1` into `1, 2`.

```clojure
(defn pair [x: int] -> [2]int
  ([2]int [x (+ x 1)]))

(transduce (comp (take 1) (mapcat pair)) + 0 ([]int [1 2 3]))  ;; 3
(transduce (comp (mapcat pair) (take 1)) + 0 ([]int [1 2 3]))  ;; 1
```

`take-while` stops at the first failed predicate, even in a nested
expansion. It excludes that value and never resumes at the next input.

A reducer's `reduced` ends the whole reduction. A `break` in a transformed
`for` exits that loop, including all generated `mapcat` loops. A nested
user-written `for` or `while` keeps its own `break` target.

### Composing arrays of changes

A transparent array alias works as a collection and as an output type.
The following [invoice example](../experiments/functional-vev/transactions/README.md)
uses an independent array for every group of changes.

```clojure
(defstruct Change [id: int word: string])
(def Tx (dynamic Change))

(defn edits [id: int] -> Tx
  ([dynamic]Change [(Change id "paid") (Change id "posted")]))

(defn first-three [ids: []int] -> Tx
  (into Tx (comp (mapcat edits) (take 3)) ids))
```

For IDs 100 and 200, the result contains both changes for 100 and only
the first change for 200. Each temporary array is released, including
the partially read second array. The caller owns the result. An existing
array can also seed a new one. `(into a a)` copies both sets of entries
into independent storage and leaves `a` unchanged.

When the destination is a dynamic array value, `into` copies its
entries first. The following forms produce the same result using the
[threading rule](#thread-a-source-through-transforms).

```clojure
(into prefix (mapcat edits) ids)
(->> ids (into prefix (mapcat edits)))
(->> ids (mapcat edits) (into prefix))
```

The prefix can be a named array or an expression such as
`(Tx [(Change 10 "draft")])`. Kvist evaluates it once. With
`(->> ids (mapcat edits) (take 3) (into prefix))`, a one-entry prefix
and three new changes give four entries. An empty source or a limit of
zero still returns an independent copy of the prefix.

Evaluating the prefix expression and copying its entries are separate
operations. Kvist evaluates the prefix before the source. It initializes
inline step state, then copies the entries before pulling the first item.
For example, if an inline `take` limit changes an entry in the prefix,
the copy sees the updated value on both native arrays and iterators.

The copies share the string bytes. Keep their backing storage alive
through the last read. See [ownership of the temporary arrays](ownership.md#mapcat-records).

### Expanding a Reducible value with mapcat

A `mapcat` callback can return a concrete type that implements
`coll.Reducible`. Each inner source supplies items directly to the rest
of the transform. For example, `issued-to` can check a lookup status and
return the invoices associated with one account.

```clojure
(into [dynamic]int
      (comp (mapcat issued-to) (filter unpaid?) (map .id) (take 3))
      accounts)
```

This collects up to three unpaid invoice IDs across all accounts.
Empty accounts contribute no rows. Once the third ID arrives, the
consumer signals completion to both reductions. Reversing the order
to `(comp (take 3) (mapcat issued-to))` reads every invoice from the
first three accounts, including any accounts with no invoices.

Use this form with `transduce`, transformed `into` or `arr.into!`.
A transformed `for` needs an iterable expansion. The inner receiver is
borrowed for the duration of its reduction. Keep its backing storage
alive outside the transform. If the adapter reuses scratch storage,
copy the item or project a stable value before collecting it.
The [nested reduction tests](../experiments/mapcat-reducible/README.md)
include a replay of the invoice query and count visits to both sources.

## Static predicates and mappers

The input type selects a [protocol method](protocols.md#using-a-method-as-a-callback)
at each use of the saved transformation. In the [billing example](../experiments/functional-vev/fields/README.md)
the types of `terms` and `drafts` select different implementations of
both operations.

```clojure
(def selected-days (comp (filter b.eligible?) (map b.days)))

(into [dynamic]int selected-days terms)
(transduce selected-days + 0 drafts)
```

Use separate protocols when eligibility and the number of days have
different meanings. Each method takes one argument and returns a fixed
scalar. An attribute value such as `b.terms` still needs an explicit
reader.

## Sources

Transforms accept:

- fixed arrays, slices, and dynamic arrays;
- maps, which feed values by default;
- `Data` lists, vectors, sets, and nil;
- `defiter` calls;
- bounded array producers such as `arr.range` and `arr.repeat`.

A [user-defined type](../experiments/collection-contracts/README.md) can implement
[`coll.Reducible`](../experiments/static-extensions/reduction-only/interval/interval.kvist)
without exposing a cursor. These calls work unchanged on a slice or on
an Interval that supplies the integers 1, 2 and 3.

```clojure
(defn over-one? [x: int] -> bool (> x 1))
(defn twice [x: int] -> int (* 2 x))

(def selected (comp (filter over-one?) (map twice)))

(transduce selected + 0 xs)         ;; 10
(into [dynamic]int selected xs)     ;; [4, 6]
```

`transduce`, transformed `into` and `arr.into!` give the source a typed
callback. The source must stop when the callback returns true in its
second result. A zero quota evaluates the source expression without
calling its reducer. In the extensions build, if the adapter also registers an iterator, the
iterator takes precedence and is opened and closed even for a zero quota.
Both ordinary and transformed `for` require an iterable source.

A quota limits the items requested from a [cursor](protocols.md#reading-from-a-cursor).
The [temperature reader](../experiments/collection-contracts/rows/README.md)
opens its file inside the reducer, so `(take 0)` skips the open.
The [Vev writer](../experiments/functional-vev/journal/README.md) must
validate every frame before it can accept writes. Once the consumer
has collected enough editors, the writer finishes validation from the
same cursor without sending further items to the consumer.

Use `map.entries` when a transform needs both keys and values:

```clojure
(transduce
  (map (fn [entry: (map.entry string int)] -> int
         (+ (count entry.key) entry.value)))
  + 0
  (map.entries scores))
```

Map loops can keep the key while transforming the value:

```clojure
(for [key total scores :transform (filter positive?)]
  (println key total))
```

## Write a stateful library step

The standard compiler supports the **provisional** [`kvist:xf`](../src/kvist/xf/xf.kvist)
interface. Use it when the next output depends on previous inputs. For
example, the [billing rule](../experiments/open-transforms/billing/billing.kvist)
groups paid amounts in pairs, then sums each group.

```clojure
(import "../batch" :refer [partition-all])

(def report
  (comp (filter paid?) (map order-total) (partition-all 2) (map sum)))

(into [dynamic]int report orders)             ; [145, 50]
(transduce report + 0 orders)                 ; 195
(transduce (comp report (take 1)) + 0 orders) ; 145
```

The [batch library](../experiments/open-transforms/batch/batch.kvist)
defines `partition-all` in Kvist. Its public macro supplies four named
functions and a configuration value. The functions can stay private.

```clojure
(import xf "kvist:xf")

(defmacro partition-all [width]
  `(xf.step open-buffer feed finish close-buffer ~width))
```

| Function | Signature | When it runs |
|---|---|---|
| Start | `[config: C] -> State` | Once per traversal with demand. Each use gets fresh state. |
| Feed | `[s: ^State x: I] -> [value: O emit?: bool]` | Once for each input reaching the step. |
| Finish | `[s: ^State] -> [value: O emit?: bool]` | Once when upstream ends and downstream still wants output. |
| Close | `[s: ^State]` | Once per opened step, in reverse order, including after cancellation and errors. |

Configuration and input must be plain values. A global rule needs a
static configuration. A local rule can evaluate it once in `let`. Check
a runtime limit before binding the rule if an invalid limit must always
be reported. A zero quota skips start, feed, finish and close.

Feed and finish each return at most one plain value or owned `Data`.
A false flag skips the offer. The pipeline releases owned outputs after
use. A library that keeps scratch storage in its state must free it in
close. In the billing example, finish offers the final unpaired amount
and close deletes the scratch array. A `take` before grouping can leave
a partial group to finish. A `take` after grouping cancels further groups.

Use `into`, `arr.into!` or `transduce` over a native array, slice,
[iterator](../experiments/open-transforms/iterator.md) or reduction-only
source. A library step cannot be used as a `for` transform.

### Check a failure during feed or finish

The [distance library](../experiments/open-transforms/distance/distance.kvist)
reads odometer values in pairs. Feed can reject a reversed reading. Only
finish can tell that a departure has no arrival. Both functions append the
same error enum to their results, for example
`[km: int emit?: bool err: Trip-Error]`. Use an enum accepted by `try`
with a zero success value. Return `nil` for success.

```clojure
(def journeys (distance.trips 50))
(transduce journeys (xf.checked record reject) (zero Receipt) readings)
```

The [consumer](../experiments/open-transforms/standard/main.kvist)
uses a plain accumulator. A named error handler takes the error alone or
the current accumulator followed by the error, and returns the accumulator
type. The latter lets a receipt keep the accepted prefix. On failure the
pipeline skips remaining offers and finishes, then closes every open step.
A checked reducer handles step errors. A source that reports its own read
errors separately still needs its own check.

Fallible steps require `transduce` with `xf.checked`. Plain `transduce`,
`into` and `arr.into!` reject them. The
[checked consumers](../experiments/open-transforms/checked/collect.kvist)
explore separate policies for fresh and caller-owned storage.

### Experimental extensions

[Multiple offers per call](../experiments/open-transforms/stream/stream.kvist)
and [borrowed output views](../experiments/open-transforms/views.md)
still require `KVIST_EXPERIMENTAL_EXTENSIONS`. The descriptor forms used
in these experiments are private.

The [stream decoder](../experiments/open-transforms/telemetry.md)
uses one named rule on a slice and an input stream. Two stages report
different error types. Ordinary overloads select the conversion for
each stage at compile time. The [writer](../experiments/open-transforms/writer.md)
uses `reduced` on the first failed write. The application returns a
receipt with the number of bytes accepted. A checked consumer can also take a rule composed
entirely of built-in steps.

The [binary decoder](../experiments/framed-stream/README.md) lends each
complete record to a reducer. The reducer can write the bytes immediately
and retain only a receipt. To keep a summary for later steps, use a
[named projection](../experiments/open-transforms/views.md).

## Outputs

`into` can create owned dynamic arrays, maps, sets, or vector `Data`.

For a source with a known length, `into` limits its initial reservation
to that length and any smaller nonnegative `take` quota. Each `mapcat`
can turn a single input into many outputs, so only quotas after the last
expansion bound the reservation. With no such quota the result grows on
demand. A zero or negative quota anywhere prevents any reservation.

Both `into` and `arr.into!` retain values written to a `[dynamic]Data`
array. These values survive cleanup of the temporary collection returned
by `mapcat`, including when the expansion stops early.

For an array of owned Data elements, let Kvist infer cleanup or specify
`:defer-with data.delete-owned-array!` with `kvist:data` imported as
`data`. A plain `:defer` requests native `delete`, which frees only the
array storage. The [tracked examples](../experiments/static-extensions/reduction-only/main.kvist)
show both automatic cleanup of an `arr.into!` target and an explicit
owner for an `into` result.

Map output expects `(map.entry K V)` values:

```clojure
(into map[string]int
  (map normalize-entry)
  (map.entries source))
```

`transduce` accepts `+`, `min`, `max`, a named two-argument reducer,
a [scalar function parameter](#passing-a-reducer-as-an-argument) or a typed
inline reducer. Inline reducers can stop early with `reduced`:

```clojure
(transduce paid-totals
  (fn [sum: int, total: int] -> int
    (let [next (+ sum total)]
      (if (>= next 100)
        (reduced next)
        next)))
  0
  orders)
```

In an inline `reduce` function, `return` finishes the current call.
The source continues with the returned accumulator. Use `reduced` to
stop reading the source entirely.

```clojure
(reduce (fn [acc: int n: int] -> int
          (when (= n 1) (return acc))
          (+ acc 1))
  0 ([]int [1 2 3]))  ; 2, counting both items after 1
```

In both `reduce` and `transduce`, a `cond` can also select the result.
Supply a final `:else` clause. A vector clause may perform work before
its last expression. Only the selected branch runs.

```clojure
(reduce (fn [n: int x: int] -> int
          (cond (> x 2) (reduced n)
                (= x 1) n
                :else (+ n 1)))
  0 ([]int [1 2 3 2]))  ; 1, stopping at 3
```

A branch can record a side effect and then stop. A `let` in this reducer
can unpack the plain results of a known Kvist function. In the
[executable example](../experiments/transform-bindings/reduced.kvist),
`accept` returns an amount and a success flag, and `failed` points to the
caller's error slot.

```clojure
(fn [total: int x: int] -> int
  (let [[amount ok?] (accept x counter)]
    (if ok?
      (+ total amount)
      (do (set! failed^ amount) (reduced total)))))
```

The call runs once per requested item. The first failure updates the
error slot before returning the previous total. Each unpacked result,
including a discarded slot, must be safe to copy without cleanup. Handle
managed values, owned buffers and cleanup modifiers in a helper.

A [typed callback parameter](../tests/compiler_reduced_callbacks_test.odin)
such as `step: (fn [acc: int item: int] -> [value: int done?: bool])`
supplies the same result information. A reducer can write
`(let [[next done?] (step acc item)] (if done? (reduced next) next))`.
An unresolved type variable alone cannot establish that every result
is safe to copy.

## Sending transformed items in batches

A saved rule can feed a synchronous writer directly. The following
example selects even values and doubles them. The writer receives
`[4 8]` during traversal and `[12]` when the caller finishes.

```clojure
(import batch "kvist:batch")

(defn even? [x: int] -> bool (= (% x 2) 0))
(defn twice [x: int] -> int (* x 2))
(def doubled (comp (filter even?) (map twice)))

(defn add! [out: ^int items: []int] -> batch.Decision
  (mut! out^ += (reduce + 0 items))
  .More)

(let [buffer (zero [2]int) scratch (slice buffer 0) total 0
      xs ([]int [1 2 3 4 5 6])
      r (batch.transduce! int add! (addr total) scratch doubled xs)]
  (println total r.pending)  ; 12 1
  (batch.finish! add! (addr total) scratch (addr r))
  (println total))           ; 24
```

The first argument names the type **after** transformation. The
[macro](../src/kvist/batch/batch.kvist) supplies a typed reducer to
`transduce`. A writer returning `.Stop` or `.Fail` ends the reduction
immediately, even partway through a `mapcat`. An empty buffer returns
`.NoSpace` before entering `transduce`.

A quota such as `(take 3)` can leave unread input and a short group
in the buffer. Check the reader and [finish the group](packages.md#writing-bounded-batches)
according to the application policy. In the [Vev example](../experiments/functional-vev/journal/transformed.kvist),
a damaged frame after the third edit prevents delivery of the final
group. Each callback borrows the buffer only until it returns.

## Ownership

`into` returns an owned collection. `arr.into!` mutates its target.
`transduce` returns its accumulator. Transform callbacks may borrow their
inputs; managed intermediate `Data` values are cleaned up when rejected or
replaced by later steps.

Use a direct `for` loop when the pipeline needs unusual state or when it reads
more clearly.

See [the transform examples](../examples/collections/data-transforms.kvist) and
[the iterator example](../examples/collections/log-source.kvist).
