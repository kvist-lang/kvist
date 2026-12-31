# Static extension across Kvist packages

25 December 2026 · [M5 extension](../../docs/implementation-plan.md#m5--prove-open-extension-across-package-boundaries)
and [M6 mapping](../../docs/implementation-plan.md#m6--validate-generic-collections-with-map)

The standard build includes [core collection operations](#collections-without-imports).
It also accepts explicit imports of `kvist:coll` and [named collection
adapters](../../docs/protocols.md#collection-contracts), including the
[reduction-only suite](reduction-only/main.kvist). The wider experiments
below still use the extensions flag.
Build with `-define:KVIST_CORE_COLLECTIONS=false` to compare a program
with implicit collection operations disabled. Enabling experimental
extensions always enables the core operations too.

Start with the [standard library example](#standard-library-trial) to run
the current implementation, or read the [protocol syntax](#protocol-syntax)
to implement an adapter. The [conveyor application](dispatch/README.md)
uses the same loading algorithm on a custom collection and a native slice.
The [application measurements](core-discovery.md#applications-with-adapters)
compare builds and edits for Dispatch and [Ledger](ledger/README.md).

A third package can add a concrete collection to an existing overload.
The [application](main.kvist) imports [invoicemap](invoicemap/adapter.kvist)
and uses the same operation for three different inputs.

```clojure
(let [a (ops.map inc numbers)
      b (ops.map wrap values)
      c (ops.map serial batch)]
  ...)
```

The first two calls use a [declared operation](operations/ops.kvist) with
the original [slice and Data procedures](../../examples/coverage/packages/overloadops/ops.kvist).
The last generates a direct call to the adapter.
Neither the overload package nor the [billing package](billing/billing.kvist)
imports the adapter. The compiler infers the owned `[dynamic]int` result and
emits cleanup for it. The same adapter also returns arrays of other types.

## Protocol syntax

On 26 December 2026 we chose this syntax and explicit protocol adoption
for Kvist. These forms still require the [experimental compiler](#reproduce).
Some examples below also exercise the lower-level forms.

### Declaring a protocol

A protocol declares one or more named functions. Its package exports the
protocol and each function. A value operation uses `$Self` for the argument
that selects the implementation. A fixed return type such as `int` is
checked against each implementation. With `(result Self)` the implementation
supplies the item type.

```clojure
(defprotocol Access
  (size [xs: $Self] -> int)
  (at [xs: $Self, i: int] -> (result Self)))

(defn head [xs: (Access $C $T)] -> T
  (at xs 0))
```

The [verifier](verify.py) builds this example across three packages. A
second package adopts Access and the application calls `size` and `head`.
Both methods are checked even though `head` calls only `at`. The example
assumes a nonempty batch.

```clojure
(import lib "../lib")
(import "kvist:protocols" :refer [extend-type])

(defstruct Row [n: int])
(defstruct Batch [rows: []Row])

(extend-type Batch
  lib.Access
  (size [xs: Batch] -> int (len xs.rows))
  (at [xs: Batch, i: int] -> Row xs.rows[i]))
```

The [extend-type macro](../../src/kvist/protocols/protocols.kvist) accepts typed bodies
and references to existing functions. It generates private functions for
inline methods. A protocol name starts a new group of methods. Missing,
duplicate and mismatched methods fail at compilation. The application can
declare its own adapters or import an adapter package directly.

The import `(import "../lib" :refer [Access at])` also permits the bare
name `Access` in both `extend-type` and a type such as `(Access $C $T)`.
An unqualified `(at xs 0)` then calls the same declared operation.

### Reading a constrained signature

| Parameter | Types available in the body | Requirement |
|---|---|---|
| `xs: (ops.Counted $C)` | `C` is the input type | Implements Counted |
| `xs: (ops.Indexed $C $T)` | `T` comes from the result of nth | Implements Indexed |
| `xs: (ops.Reducible $C $T)` | `T` comes from the step's item parameter | Implements Reducible |

The optional second variable requires a method that defines an item type.
A protocol with several such methods must agree on that type. A declaration
of `(ops.Counted $C $T)` fails because the answer to `count` says nothing
about the items. A fixed array, an empty typed source and an iterator
use the same compile-time rule. No first element is read to determine T.

Explicit adoption is a separate promise. An adapter that registers
`count` and `nth` under a combined Access protocol can call those functions.
A parameter constrained to Counted requires adoption of Counted. A plain
`xs: $C` still permits a generic function to rely on individual operations
in its body.

### Independent protocol parameters

A procedure can constrain several inputs. Each receiver and item variable
is introduced once. The [binary example](constraints/algorithms/algorithms.kvist)
uses the item types from two collections to select an overloaded callback.

```clojure
(defn combine-first
  [$f: (fn [x: X, y: Y] -> $R), xs: (coll.Indexed $C $X), ys: (coll.Indexed $D $Y)] -> R
  (f (coll.nth xs 0) (coll.nth ys 0)))
```

Both inputs must be nonempty. Swapping an invoice batch and an integer
array selects a different concrete procedure. The [tests](constraints/main.kvist)
also combine three receivers and exercise a captured callback.

### Choosing an overload across several inputs

The [pricing example](constraints/quotes/quotes.kvist) accepts two nonempty
indexed collections of invoices and prices. The generic procedure uses
`nth` twice. Three alternatives can read a known representation directly.

```clojure
(def cost (overload indexed fixed batch batch-fixed))
```

| Member | Invoices | Prices |
|---|---|---|
| `indexed` | Indexed | Indexed |
| `fixed` | Indexed | `[$N]int` |
| `batch` | `billing.Batch` | Indexed |
| `batch-fixed` | `billing.Batch` | `[$N]int` |

Kvist first discards members that do not match every receiver. At
each position an exact type ranks above a fixed array of variable
length, which ranks above a protocol. The selected member must achieve
the best rank in **every** position. Declaration order, argument order
and the number of exact arguments never break ties.

For a batch and a fixed price table, `batch` and `fixed` each improve
one position. Removing `batch-fixed` makes that call ambiguous.
Supplying an invoice slice and a fixed table still selects `fixed`.
The [verifier](verify_constraints.py) checks both member orders after
a warm edit, restores the missing procedure and inspects the direct
calls in generated Odin. A generic wrapper postpones the choice until
the receiver types are known.

This experiment requires `KVIST_EXPERIMENTAL_EXTENSIONS=true`. One
member must declare every protocol position. At each such position
an alternative can keep the same protocol or specialize to a concrete
type or fixed array family. A concrete position does not require
adopting the protocol. Receiver patterns must be independent. Reusing
another receiver's type or a common length variable as an equality
constraint is unsupported. Every member must have equal arity, and
callers supply all arguments positionally. Callbacks and result types
do not participate in ranking. Ordinary overloads retain Odin's rules.

```sh
odin build src/cli/kvist -define:KVIST_EXPERIMENTAL_EXTENSIONS=true -out:/tmp/kvist-protocols
KVIST_ROOT="$PWD/src/kvist" /tmp/kvist-protocols test experiments/static-extensions/constraints/main.kvist --track-memory --ownership-audit
```

### Overlapping protocols

In the [access example](../../src/kvist/coll/coll.kvist), Counted and Access share
the same declared `count` operation. The [verifier](verify.py) uses the
[adapter's existing procedures](access/adapter/adapter.kvist) to satisfy
both protocols in one block.

```clojure
(extend-type domain.Batch
  ops.Counted (count count-batch)
  ops.Access  (count count-batch) (nth nth-batch))
```

Each group must provide all its methods. The compiler records both
adoptions and registers one target for `(ops.count batch)`. It resolves
the function before comparing implementations, so different import
aliases can name the same function. Two separate functions with identical
names and signatures still conflict. Inline methods each generate a new
private function. Use a named procedure when sharing a method.

Adopting the same protocol twice for one receiver is an error. A raw
`experimental-extend` registration cannot reuse a protocol's slot either.

### Standard library trial

The experimental compiler now imports [kvist:coll](../../src/kvist/coll/coll.kvist)
and [kvist:protocols](../../src/kvist/protocols/protocols.kvist) directly from
the standard library. Build a separate binary and run the [example](stdlib/example/main.kvist)
from the repository root.

```sh
work=$(mktemp -d)
odin build src/cli/kvist -define:KVIST_EXPERIMENTAL_EXTENSIONS=true -out:"$work/kvist"
export KVIST_ROOT="$PWD/src/kvist" KVIST_CACHE_DIR="$work/cache"
"$work/kvist" run experiments/static-extensions/stdlib/example/main.kvist
"$work/kvist" test experiments/static-extensions/stdlib/main.kvist --track-memory --ownership-audit
```

The example prints `4 20 [4, 10, 12, 14] [10]`. The window holds the
four latest samples. The eager call maps all four. The transformed call
stops after doubling the first odd sample.

```clojure
(import "kvist:coll" :as coll :refer [count nth empty? map filter reduce])

(defn final-item [xs: (coll.Access $C $T)] -> T
  (nth xs (- (count xs) 1)))
```

The [tests](stdlib/main.kvist) compare native and Data calls with
`kvist:arr` and `kvist:data`. They also import two adapters for a rolling
window. The [first](stdlib/basic/basic.kvist) supplies Counted, Indexed
and Reducible. The [second](stdlib/combined/combined.kvist) adopts Access
using the same size and indexing functions. Removing the second import
makes `final-item` fail its Access check even though both operations are
still available. The caller must supply a nonempty input.

Explicit `:refer` names take precedence over implicit core macros, so
`(empty? samples)` uses Counted. Inferred views such as `fixed[:]` work
as protocol arguments. Both `(arr.reduce + 0 xs)` and `(reduce + 0 xs)`
sum native integer slices. The [verifier](verify.py) copies the library
to a private root before testing changes to its declarations.

A type defined in the application can implement just the protocol it
needs. Here `empty?` uses the local implementation of `count`.

```clojure
(package main)
(import "kvist:coll" :as coll :refer [empty?])
(import "kvist:protocols" :refer [extend-type])

(defstruct Report [n: int])
(extend-type Report
  coll.Counted (count [r: Report] -> int r.n))

(defn main [] (println (empty? (Report 0))))
```

### Collections without imports

With the standard compiler, run the
[invoice example](stdlib/implicit/main.kvist) from the repository root.

```sh
./kvist run experiments/static-extensions/stdlib/implicit/main.kvist --ownership-audit
```

```clojure
(defn paid-total [invoices: []Invoice] -> int
  (->> invoices
       (filter paid?)
       (map amount)
       (reduce + 0)))
```

The two paid invoices have amounts 120 and 45. The result is 165. Each
eager step builds its own array. Kvist binds and releases the two temporary
arrays in the generated procedure. For a temporary native array containing
Data, Kvist also releases each element before deleting the buffer. The
[managed tests](stdlib/implicit/managed/main.kvist) cover reductions, counting
and mapping back to plain values. A new array of strings may still borrow
its input. Bind the owner explicitly and keep it alive through the last
read. To stop a source early, use a transform and `take` as in the
[window example](stdlib/example/main.kvist).

The [public list](../../docs/packages.md#core-collections) is
available through core. An explicit import of `kvist:core` also gives
qualified access. The algorithms and protocol declarations live in
`kvist:coll`. An implicit call never opts the program into an adapter.

The [collection tests](stdlib/implicit/tests/main.kvist) include eager and
transform forms, Data, type constructors and `:refer`. The
[qualified tests](stdlib/implicit/qualified/main.kvist) exercise a renamed
core import, a local function and a callback. The
[Counted tests](stdlib/implicit/counted/main.kvist) combine user-defined
receivers with the existing length operations on arrays, maps, strings
and Data. [Templates](stdlib/implicit/templates/main.kvist),
[keyword names](stdlib/implicit/keywords/main.kvist) and
[lexical scopes](stdlib/implicit/shadow/main.kvist) exercise local and
imported macros, quoted data and bindings named `map` or `distinct`.
The [dependency benchmark](core-discovery.md) measures which programs
pay for discovering the collection implementation.

The [ledger application](ledger/README.md) extends the invoice example
to read an EDN file, reconcile payments and report ageing by customer.
It uses a single generic reduction on a borrowed view and on native
customer buckets. The [transcript](ledger/sample.txt) shows how the
cutoff date affects partial payments and credits.

### Deriving a reduction from an iterator

The [rolling window adapter](rolling/bridge/bridge.kvist) is the complete
example for a library with an existing iterator. It reuses the public
functions from the package that defines the window.

```clojure
(package bridge)
(import ops "kvist:coll")
(import window "../window")
(import "kvist:protocols" :refer [extend-type])

(extend-type window.Window
  ops.Counted (count window.size)
  ops.Indexed (nth window.at))

(ops.reducible-from window.items)
```

The [reducible-from macro](../../src/kvist/coll/coll.kvist) asks
`(iterator-signature iterator)` for the receiver and yield types.
It emits one private, typed procedure using `reduce-source` and registers
the same iterator as the source for transforms. In this case the types
are `window.Window` and `int`. The compiler checks the generated method
against Reducible in the same way as a handwritten procedure.

The query is scoped to the current expansion. It sees ordinary `defiter`
declarations in the loaded source, including later declarations. Iterators
generated by other macros and iterators with default or multiple parameters
are outside this first version. A source with a custom reduction can still
provide its own `reduce-step` and omit the iterator.

## Declaring an operation in Kvist

The [operations package](operations/ops.kvist) declares the relationship
between a callback, ordinary arguments, the receiver and the result.
The form is experimental. The package uses existing slice and Data
procedures, and the application adds a Batch implementation with
`experimental-extend`.

```clojure
(def map-indexed
  (experimental-operation [f: (fn [i: int, x: $Item] -> $Out), xs: $C] -> (result C Out)
    (overload indexed-slice indexed-data)))

(def every?
  (experimental-operation [pred: (fn [x: $Item] -> bool), xs: $C] -> bool
    (overload every-slice? every-data?)))
```

The compiler reads the signature before specializing a generic caller.
For example, `map-indexed` and `reduce` both take a binary callback.
The former supplies an integer index. The latter binds its accumulator
from a separate argument. Similarly, `filter` and `every?` accept the
same predicate and have different result rules.

| Operation | Callback | Other inputs before the receiver | Result |
|---|---|---|---|
| `map` | `Item → Out` | None | `(result C Out)` |
| `filter` | `Item → bool` | None | `(result C)` |
| `reduce` | `Acc, Item → Acc` | `Acc` | `Acc` |
| `map-indexed` | `int, Item → Out` | None | `(result C Out)` |
| `every?` | `Item → bool` | None | `bool` |

`(result C Out)` lets the selected implementation specify the actual
return type using the receiver and the fresh callback output. A wrapper
can name the type with `(def Indexed (experimental-result map-indexed))`.
The wrapper stays independent of concrete implementations.

```clojure
(defn enumerate [$f: (fn [i: int, x: $T] -> $U), xs: $C] -> (Indexed C U)
  (map-indexed f xs))
```

In the [application](main.kvist), `(report.numbered label batch)` returns
`[dynamic]Document`. The same expression with integer input returns
`[dynamic]string` and with sequential Data returns Data. The caller
specializes through two packages and supplies one concrete callback.
The generated Odin contains ordinary procedures and overload groups.
The operation declarations and associated type constructors disappear.

### An independent library

After the compiler is built, the [verifier](verify.py) writes a new
`inspection` package in a temporary directory. Its operation returns
an integer count. Its callback takes an index, a caller-supplied bound
and an item. The generic wrapper reorders the arguments.

```clojure
(def inspect
  (experimental-operation [test: (fn [i: int, limit: $Bound, x: $Item] -> bool),
                           limit: Bound, xs: $C] -> int
    (overload inspect-packet inspect-batch)))

(defn count-hits [items: $Items, $test: (fn [i: int, limit: $K, x: $T] -> bool), limit: K] -> int
  (inspect test limit items))
```

Both receivers are named domain types. With the same Batch and callback
group, an integer bound selects one procedure and a boolean bound selects
another. A Packet selects a third. This exercises the same resolver without
a slice or Data member in the overload.

The [declaration checker](../../src/odin/kvist/experimental_operations.odin)
checks fixed arity, concrete callback inputs, repeated type variables,
the slice element and ordinary return types before a call is required.
The verifier also removes the declaration from a group whose procedures
have exactly the old map signatures. Using that plain overload as an
associated result is rejected. The package interface hash includes the
operation declaration and its member list. With two Packet procedures
present throughout the test, switching only the selected member changes
the same cached client’s output from 0 to 1 and back to 0.

## Grouping operations into a protocol

The [operations package](operations/ops.kvist) groups its five declared
operations with one additional form.

```clojure
(def Collection (experimental-protocol map filter reduce map-indexed every?))
```

This is an opt-in compiler experiment. The application and the
[Batch adapter](invoicemap/adapter.kvist) keep their existing calls and
registrations. The group makes two promises. For each receiver, all five
operations are available and all five take the same item type in the
last parameter of their callback.

| Receiver | Shared item | What can still vary |
|---|---|---|
| Generic slice | The element type of the slice | Local type variable names such as `$T` and `$Value` |
| Data | Data | The mapper can return Data and the predicate returns `bool` |
| Batch | Invoice | The accumulator, the mapper output and the result container |

For example, `(report.numbered label batch)` can return an array of
Document while `(report.valid? keep-item? batch)` returns a boolean.
Both callbacks see an Invoice. The compiler derives that fact from the
implementation signatures. The index and the accumulator are separate
inputs and do not participate in item equality.

### What fails at compile time

Removing the registration `(experimental-extend ops.reduce reduce-batch)`
while leaving the other four produces the following diagnostic, even if
the application never calls `reduce`.

```text
incomplete protocol Collection for Batch: missing reduce
```

The error points to the first present implementation in protocol order.
A receiver implemented only for the last operation still needs the other
four. The compiler lists every missing name in declaration order.

Changing only the predicate input of `filter-batch` from `domain.Invoice`
to `int` places the error on that procedure.

```text
protocol Collection for Batch has inconsistent item types: map uses Invoice, filter uses int
```

The [checker](../../src/odin/kvist/experimental_protocols.odin) uses the
same linked members as static call resolution. It compares fully qualified
types after resolving aliases. A second package's Invoice remains distinct.
Validation runs after the application selects visible adapters and before
specialization or Odin emission. Registrations declared alongside a
receiver struct follow that type. A transitive import of a separate
adapter adds no registrations. A receiver with no visible implementation of any member
has made no promise. Calling an unsupported operation still gives the
ordinary missing implementation error.

### Scope of the experiment

All listed operations are required. Operations outside a protocol stay
independent. A package may group imported operations and protocols may
overlap. Obligations apply to the visible set across the compilation, so
different adapters can contribute to one implementation. In a manual
check, moving only the Batch reducer into a second adapter kept the
application working in both import orders. Adding a required operation
can invalidate an existing adapter. The [small protocols experiment](#small-protocols-and-explicit-adoption)
compares this behavior with explicit adoption.

The declaration contributes to package interface hashes. The
[verifier](verify.py) removes and restores a required operation while
keeping the same incomplete adapter. In a live REPL it removes the Batch
implementation of `every?`, observes a compile error during an unrelated
query and restores the adapter. The same query then succeeds. It also
compares generated Odin with and without the protocol declaration.
All 22 emitted files were byte-identical in the recorded run. This check
isolates the cost of grouping operations. Generic specialization can
still emit separate procedures for different concrete types.

## Small protocols and explicit adoption

The [access fixture](access/main.kvist) separates the ability to count,
index and reduce. Its [algorithms](../../src/kvist/coll/algorithms.kvist)
import the operations and know nothing about the billing types.

```clojure
(defn empty? [xs: (ops.Counted $C)] -> bool
  (= 0 (ops.count xs)))

(defn first-item [xs: (ops.Indexed $C $T)] -> T
  (ops.nth xs 0))

(defn last-item [xs: $C] -> (ops.Item C)
  (ops.nth xs (- (ops.count xs) 1)))
```

The caller of `first-item` or `last-item` must supply a nonempty indexed input. The
algorithm inherits the underlying bounds behavior. Native arrays keep
Odin bounds checks and `data.nth` returns nil Data for a missing entry.
The [report package](access/report/report.kvist) forwards the same
signature through a second generic function. The compiler specializes
both bodies using the concrete collection and the return type of `nth`.

| Input | Operations available in the example | Result of `last-item` |
|---|---|---|
| Slice, dynamic array or fixed array of int | count, nth, reduce | int |
| List or vector Data | count, nth, reduce | Data |
| Batch | count, nth, reduce | Invoice |
| Feed | count | Compile error, missing nth |
| Interval or Stream | reduce | Compile error, missing count or nth |

### Defining an operation without a callback

The [library](../../src/kvist/coll/coll.kvist) declares positional operations.
One `$Self` selects the receiver. All other parameters have fixed types.
The operation can return a fixed type or its associated element.

```clojure
(defprotocol Indexed
  (nth [xs: $Self, i: int] -> (result Self)
    (overload nth-slice data.nth nth-fixed)))

(def Item (experimental-result nth))
```

An operation may omit its overload if all members come from adapters.
The verifier defines one such operation with `$Self` in the middle after
building the compiler. Callback operations retain their existing order.

An explicit `:refer [count nth]` imports these operations. With a
qualified import alone, bare `count` keeps its usual core meaning. `(nth xs i)` uses collection-first order. The qualified
`(arr.nth i xs)` retains its existing argument order. Value operations
use distinct slice and fixed-array signatures. The latter accepts
`[$N]$T` directly, avoiding the temporary array previously needed to
turn an array parameter into a slice. Ordinary parameter passing still
follows Odin rules.

### Choosing which protocols to implement

The [adapter](access/adapter/adapter.kvist) provides typed procedures.
An explicit registration names one protocol and one receiver.

```clojure
(experimental-extend-protocol ops.Counted domain.Batch [count count-batch])
(experimental-extend-protocol ops.Indexed domain.Batch [nth nth-batch])
```

For a protocol declared with `:explicit`, an external receiver promises
the entire group only when it adopts that protocol. The library also
defines `Access` containing both `count` and `nth`. Feed supports Counted
on its own. Replacing its registration with an incomplete Access block
fails at the adapter, even without a call. Each block must provide every
member exactly once. The receiver must match each implementation at the
declared position. Operations still have a single implementation per
receiver across the program. Built-in members are checked as a group.
The earlier implicit form remains available for comparison.

### Deriving algorithms in Kvist

The interval example implements only reduction. A generic `count-if`
works over this interval, a slice and Batch. Its accumulator starts at
zero, including on an empty input.

```clojure
(defn count-if [$pred: (fn [x: T] -> bool), xs: (Reducible $C $T)] -> int
  (reduce (fn [n: int, x: T] -> int (if (pred x) (+ n 1) n)) 0 xs))
```

### Early termination through Reducible

The [access library](../../src/kvist/coll/coll.kvist) derives `count-if`, `every?`,
`some?` and `collect` from one operation. A source needs neither random
access nor a known size. These functions are ordinary Kvist definitions
in the [collection library](../../src/kvist/coll/algorithms.kvist).

```clojure
(defn every? [$pred: (fn [x: T] -> bool), xs: (Reducible $C $T)] -> bool
  (reduce (fn [ok: bool, x: T] -> bool
            (if (pred x) ok (reduced false)))
    true xs))
```

An inline reducer can finish with a value computed from the current
item. The following example returns 6 when fed 1, 2, 3, 4, 5 in order.
The source never reads 4.

```clojure
(reduce (fn [sum: int, x: int] -> int
          (let [next (+ sum x)]
            (if (>= next 6) (reduced next) next)))
  0 xs)
```

`reduce` is a library macro in this experiment. It translates an ordinary
tail value into two return values, the accumulator and `false`. A tail
`(reduced value)` returns the accumulator and `true`. The macro follows
the last expression of a typed inline function through `if`, `let` and
`do`. Its generated result names are fresh. A named two-argument reducer
runs to exhaustion. `(reduce + 0 xs)` uses the initial value to type both
operands. The independent `arr.reduce` macro now also accepts `+` and
infers the element type from the native input.

The [stream adapter](access/stream/stream.kvist) uses a `defiter` source.
The compiler checks the type and order of the step results across package
boundaries. Result names and type parameter names are local to each
implementation.

```clojure
(defn reduce-stream
  [step: (fn [acc: $State, x: int] -> [next: State, stop?: bool]),
   init: State, xs: Stream] -> State
  (ops.reduce-source step init (items xs)))

(experimental-extend-protocol ops.Reducible Stream
  [reduce-step reduce-stream :source items])
```

The library helper `reduce-source` expands to a `for` loop that saves the
new accumulator before testing the stop flag. A `break` exits the loop
and runs normal iterator cleanup. Each implementation must honor the flag.
The signature alone cannot prove this behavior for a custom loop.

The [tracked tests](access/main.kvist) count calls to the source's
`:next`, including any final request that discovers exhaustion.

| Consumer | Available items | Requests | Disposals |
|---|---:|---:|---:|
| `some?` matches immediately | 100 | 1 | 1 |
| `every?` rejects item 3 | 100 | 3 | 1 |
| `some?` matches the last item | 3 | 3 | 1 |
| `some?` finds no match | 2 | 3 | 1 |
| Full reduction on an empty stream | 0 | 1 | 1 |
| `into` with `take 0` on the explicit iterator | 5 | 0 | 1 |
| `into` with `take 0` on the stream itself | 50 | 0 | 1 |
| Filter out 1 and 2, double the rest, take 3 | 8 | 5 | 1 |

`collect` uses the address of a local dynamic array as its accumulator.
It appends mapped values directly, including owned Data. This can grow
the result buffer when the size is unknown. The adapter itself adds no
runtime protocol lookup.

### Capturing a local in a generic algorithm

The predicate below can use a local even though `some?` calls it from
another anonymous function inside `reduce`.

```clojure
(let [target 3]
  (algorithms.some? (fn [x: int] -> bool (= x target)) xs))
```

The compiler infers the item type from the typed function literal.
It passes the captured values as extra Odin arguments. Forwarding through
`report.all?` and capturing multiple values also work. A function that
saves the callback for later is rejected. The experiment still supports
one capturing callback per call.

### Using a protocol source in a transform

With the stream registration above, the same value can go straight into
a transform. For a stream starting at 1 with at least five items, this
returns `[6 8 10]` and closes the cursor after reading 5.

```clojure
(let [start 2]
  (into [dynamic]int
    (comp (filter (fn [x: int] -> bool (> x start)))
          (map twice)
          (take 3))
    xs))
```

The optional `:source items` names a unary `defiter` in the adapter
package. Its parameter must match the receiver and its yield type must
match the callback item. The compiler checks `:next` and any `:dispose`
when linking the adapter. Each receiver can have one visible source.
The adapter author is responsible for producing the same items in the
same order through both interfaces.

With a registered iterator, `for`, `for :transform`, transformed `into`,
`arr.into!` and `transduce` use direct iterator loops. An explicit
`(stream.items xs)` still works. A zero quota opens and closes the cursor
without a pull. For iterator inputs, `into` currently builds a dynamic array.

The [Interval adapter](reduction-only/interval/interval.kvist) supplies
only `coll.Reducible`. The three terminal consumers give its implementation
a single typed step. They check for zero demand before calling it and
propagate a stop through nested expansions. Both paths evaluate the
receiver once. A [generic caller](reduction-only/report/report.kvist)
can use either path without knowing which one will be selected.
A `for` loop still requires a cursor for a custom source.

The [generic algorithm](access/algorithms/algorithms.kvist) below works
unchanged with a slice or a stream of integers. The [caller](access/report/report.kvist)
can forward its own type parameter. Neither package imports the adapter.

```clojure
(defn sum-first [n: int, xs: $C] -> int
  (transduce (take n) + 0 xs))
```

### Five algorithms from Reducible

The [collection library](../../src/kvist/coll/algorithms.kvist) adds five
operations. A new source only implements `reduce-step`. The [interval
adapter](access/adapter/adapter.kvist) has no iterator registration, count
or indexing. This example works even when the interval is empty.

```clojure
(import "kvist:coll" :refer [find frequencies group-by distinct into])
(import adapter "adapter")

(defn parity [x: int] -> int (% x 2))

(defn example []
  (let [xs (adapter.Interval 1 6)
        target 3
        [x ok] (find (fn [n: int] -> bool (= n target)) xs)
        counts (frequencies xs) :defer
        unique (distinct xs) :defer
        groups (group-by parity xs)
        seed ([dynamic]int [0]) :defer
        out (into seed xs) :defer]
    (defer
      (for [_ bucket groups] (delete bucket))
      (delete groups))
    (println x ok counts[3] unique out)))
```

| Call | Native result | Sequential Data result |
|---|---|---|
| `(find pred xs)` | First matching item and a boolean | Same pair with a Data item |
| `(frequencies xs)` | `map[T]int` | Data map with structural keys |
| `(group-by f xs)` | `map[K][dynamic]T` | Data map of vectors, with a Data key function |
| `(distinct xs)` | `[dynamic]T` in first-seen order | Data vector in first-seen order |
| `(into seed xs)` | A fresh dynamic array containing the seed and then the inputs | Data list, vector, set or map according to the seed |

`find` follows the existing Kvist `arr.find` convention. The boolean
distinguishes a match on zero or nil from an exhausted source. The
reducer stops at the match. The native aggregate implementations use local
mutable buffers and Odin map keys. Groups preserve input order within
each bucket. The caller owns the native result, including the separate
arrays in a grouped map. A seed retains its original contents.

The Data overloads reuse the existing Data operations for structural
equality and collection-specific insertion. A list prepends each input,
a vector appends, a set deduplicates and a map consumes two-item entries.
The two-argument `into` expects a matching native dynamic array for a native
source or a Data target for a Data source. Conversions between the two
families remain explicit. The macros preserve `(distinct)` in a transform
and `(into [dynamic]int (take 3) xs)` with the same imports.

#### Binding the item type

`frequencies` has no callback or initial value that could tell the compiler
what type to use as a key. Its experimental signature names both types.

```clojure
(defn- native-frequencies [xs: (ops.Reducible $C $T)] -> (map T int)
  (let [counts (make (map T int))]
    (discard
      (reduce (fn [dst: (ptr (map T int)), x: T] -> (ptr (map T int))
                (mut! (deref dst)[x] += 1)
                dst)
        (addr counts) xs))
    counts))

(def frequencies (overload native-frequencies data.frequencies))
```

`C` is the original receiver. `T` is the item type in the selected
implementation's callback. Both are known before the first read.
For example, `(group-by .serial batch)` uses the Invoice field even when
the batch has no rows. An overloaded key function resolves against the
same item type. A wrapper such as [unique-count](access/report/report.kvist)
can forward the call and get the correct cleanup for an array or Data.

See [independent protocol parameters](#independent-protocol-parameters) for multiple inputs.
An explicit protocol requires an
actual adoption for external members. A lone method registration is
insufficient. An overload can pair a single protocol implementation
with several alternatives of the same arity. An exact receiver wins,
followed by a fixed array with a matching element type and a variable
length, then the protocol implementation. Duplicate receiver types are
rejected even if the length variables have different names. Ordinary
Odin overloads keep their existing rules.

For example, [`distinct`](../../src/kvist/coll/algorithms.kvist) selects
separate procedures for Data, `[]Data`, `[dynamic]Data` and `[$N]Data`.
The native Data arrays need structural equality and retained references.
An array of integers still uses a native map. Selection happens at
compile time.

The [process output adapter](consumers/README.md) exercises this model
across repositories. A generic report can stop at the first failing
line of a real process or read a slice of strings. Only the application
imports the adapter.

The [allocation comparison](access/measure/main.kvist) measures the two
hash-based operations on slices with many or few distinct values.
[Recorded results](../../docs/implementation-results-2026-12-25.md#derived-collection-algorithms)
show why the input length alone is a poor estimate of the output size.

## An independent rolling window

The [window library](rolling/window/window.kvist) keeps the last N integer
samples in caller-provided storage. It works with the default compiler.
It knows how to push a sample, report its size, look up an index and
iterate in chronological order. A zero-capacity window discards writes.
Copies and cursors borrow the same storage. Keep it alive and finish
reading before writing another sample.

The [bridge](rolling/bridge/bridge.kvist) is a separate package. With the
experimental compiler, importing it opts the application into three
protocols. The window library imports none of them.

The [complete bridge](#deriving-a-reduction-from-an-iterator) names two
existing procedures and derives the third from `window.items`. An unrelated
helper package cannot supply these members. Plain `experimental-extend`
still requires a local implementation.

### Using the window

Run this example from the `rolling` directory with the experimental
compiler. The physical storage holds 7, 2, 5, 6 after the fifth write.
The first item seen by both consumers is 2.

```clojure
(package main)
(import window "window")
(import bridge "bridge")
(import "kvist:coll" :refer [count nth reduce map filter into])

(defn odd? [x: int] -> bool (= (% x 2) 1))
(defn twice [x: int] -> int (* x 2))

(defn main []
  (let [storage (zero [4]int)
        xs (window.create storage[:])]
    (for [x ([]int [9 2 5 6 7])] (window.push! (addr xs) x))
    (let [all (map twice xs) :defer
          top (into [dynamic]int (comp (filter odd?) (map twice) (take 1)) xs) :defer]
      (println (count xs) (nth xs 0) (reduce + 0 xs) all top))))
```

The output is `4 2 20 [4, 10, 12, 14] [10]`. The first map builds an
array. The second runs inside the consumer and stops at the first odd
sample. The [tests](rolling/main.kvist) also exercise the following calls.

| What the source supplies | What the application can use |
|---|---|
| Counted | `count`, `empty?` |
| Indexed | `nth`, plus `last-item` with Counted |
| Reducible | `first`, `second`, `last`, `reduce`, `every?`, `some?`, `count-if`, `find`, `collect`, `map`, `filter`, `map-indexed`, `distinct`, `frequencies`, `group-by`, both forms of `into`, `transduce`, `arr.into!` |
| Optional iterator on Reducible | `for` and `for :transform` |

### Derived mapping versus dedicated implementations

The [collection library](../../src/kvist/coll/algorithms.kvist) derives
eager mapping, filtering and indexed mapping from reduction. The index
is the number of items already emitted. The compiler uses the item type
to resolve an overloaded callback such as `(int, Invoice) -> int`.
Sequential Data uses the existing Data operations. Filtering a native
array of Data retains the selected nodes so the input can be released.

Two Kvist overloads select the length hint at compile time. Native
one-to-one mapping reserves the input length. [Selection](capacity/README.md)
allocates on the first match. Other reducers grow as needed. This avoids a counting pass over a one-shot
source. The [allocation test](access/measure/main.kvist) compares the
number of output items, allocation requests and bytes with the qualified
array functions for a slice of 1,024 integers.

The [earlier Collection experiment](operations/ops.kvist) requires five
implementations per new receiver. The smaller protocols let a library
start with a single reduction and opt into indexing or iteration as
needed. This is the recommended starting point for the public design.
The iterator macro and a handwritten reducer both pass the same stream
tests for early exit, cleanup, captured callbacks and empty inputs.

## Generic map

The application opts into the bare name with a normal import. The
[fixture](main.kvist) uses one overloaded callback for three input types.

```clojure
(import "operations" :as ops :refer [map])

(def render (overload render-invoice render-number wrap))

(map render numbers)  ; [dynamic]string
(map render batch)    ; [dynamic]Document
(map render values)   ; Data
(map .serial batch)   ; [dynamic]int
(into [dynamic]int (map inc) numbers)
```

The last expression uses the existing transform loop. The two-argument
calls map eagerly. The compiler first selects the operation using the
collection. For a slice the element type follows from the slice type. For
a Batch the [adapter](invoicemap/adapter.kvist) supplies it directly.

```clojure
(defn map-batch [f: (fn [invoice: domain.Invoice] -> $U), batch: domain.Batch] -> [dynamic]U
  (arr.map f batch.invoices))
```

The [callback resolver](../../src/odin/kvist/experimental_mapping.odin)
selects the unique unary overload accepting Invoice. Its declared result
binds `U`. In generated Odin the call is equivalent to
`map_batch((proc(Invoice) -> Document)(render), batch)`. The explicit
procedure type selects a member statically and keeps a local variable
named like that member from changing the call. Field selectors resolve on
Invoice, so an empty Batch needs no sample element. A captured function
can also use a local offset.

The tests check callback counts, a side-effecting input, empty inputs,
nil Data and cleanup. A native array of Data requires a release for every
element before deleting the buffer. The Data overload delegates to the
same implementation as `data.map`, including its runtime kind check.
A manual check with the scalar Data value `'17` produced the same
`data.map expects nil, list, vector, or set Data` panic in both cases.
The verifier also reverses import and overload order and checks source
locations for missing receivers, ambiguous or missing callbacks, invalid
fields and a Data callback with the wrong result type. The live REPL
maps the same overload over an integer slice and a Batch.

For the two-element fixture, mapping a fixed array, slice and dynamic
array together allocated three times the bytes and three times the
allocation count of one direct `arr.map` call. The direct call allocated
one buffer. A fifth call through `report.rows` on the same slice allocated
one buffer of the same size. All five buffers were released. Execution
time was not measured.
The current fixed-array conversion makes an addressable
stack copy, including for a by-value parameter or a function result.
Pass a slice for large addressable arrays to avoid that copy.

## Mapping through generic functions

The [projection package](projection/projection.kvist) imports only the
overload library. It has no knowledge of invoices, the Batch adapter or
the application's Document type. The [report package](report/report.kvist)
forwards the collection and a compile-time callback.

```clojure
;; projection
(def Mapped (experimental-result map))

(defn project [$f: (fn [x: $T] -> $U), xs: $C] -> (Mapped C U)
  (map f xs))

;; report
(defn rows [$render: (fn [x: $T] -> $U), items: $Items] -> (projection.Mapped Items U)
  (projection.project render items))

;; application
(report.rows render numbers)  ; [dynamic]string
(report.rows render batch)    ; [dynamic]Document
(report.rows .serial batch)   ; [dynamic]int
(report.rows as-data batch)   ; [dynamic]Data
(report.rows render values)   ; Data
```

For the second call, Batch selects the application adapter. Its callback
input is Invoice. The compiler can now select `render-invoice` and bind
`U` to Document in both functions. The generated Odin passes the selected
procedure as a constant through both wrappers. The adapter call is direct.
The field selector follows the same path and reads `x.serial` in the loop.

### Associated result types

`Mapped` is a name chosen by the library. The [declaration](projection/projection.kvist)
associates it with a particular overload. In `(Mapped C U)`, `C` is the
input collection type and `U` is the callback's result for **one** item.
The [resolver](../../src/odin/kvist/experimental_results.odin) selects the
implementation for `C` and substitutes `U` into its declared return type.
The application needs no type annotation at the call site.

| Explicit signature | Promise | Example |
|---|---|---|
| `-> [dynamic]U` | Always return a dynamic array | A native array of rendered documents |
| `-> C` | Preserve the input type | `report.refresh` on dynamic integers or Data |
| `-> (Mapped C U)` | Use the result of the selected map implementation | `report.rows` on slices, Batch or Data |

The last two application calls above both produce Data **elements**.
Mapping over Batch returns an array whose elements each need a release
before deleting the buffer. Mapping over Data returns one Data value
with one release. The test also nests two Data calls and checks the
result with memory tracking enabled.

To check that the implementation controls the result, the [verifier](verify.py)
keeps the caller, Batch type and callback fixed. It changes the adapter
to collect the rows with `data.vector-from-array`, then restores the
original. The caller's generated count changes from `len` to
`kvist_data_count` and back. All three runs return 2. Renaming `Mapped`
to `Rows` in the two packages also works. The declaration and its type
applications disappear from the emitted Odin.

### Local results

When the mapped value stays local, the signature can describe just the
integer returned to the caller.

```clojure
(defn mapped-count [$f: (fn [x: $T] -> $U), xs: $C] -> int
  (let [ys (map f xs)]
    (count ys)))
```

| Call | Concrete type of `ys` | Counting and cleanup |
|---|---|---|
| `(report.total numbers)` | `[dynamic]int` | `len` and `delete` |
| `(report.total batch)` | `[dynamic]int` | `len` and `delete` |
| `(report.total values)` | `Data` | `kvist_data_count` and `kvist_data_release` |

The test deliberately materializes the intermediate to exercise cleanup.
For a same-type transformation, `update-all` declares `-> C`. The tests
return a fresh dynamic integer array and a fresh Data value through
`report.refresh`, then read both original inputs.

### How the compiler handles the call

1. The [inference pass](../../src/odin/kvist/experimental_forwarding.odin)
   records the operation, receiver type parameter and callback position.
   It follows calls across package boundaries until the requirements stop
   changing. It also handles a wrapper that supplies its own callback.
2. At the concrete call the [resolver](../../src/odin/kvist/experimental_mapping.odin)
   selects the collection implementation before resolving the callback.
   Unknown receivers and missing or ambiguous callback overloads in the
   fixture produce errors at the application call.
3. The [specializer](../../src/odin/kvist/emit_managed_generics.odin)
   emits concrete bodies in the caller's package. An extra function
   parameter alone cannot tell Kvist how to release `ys` before Odin
   instantiates the function. Lifetime analysis uses each callee's own
   parameter types. Only actual calls request emitted bodies.
4. The cache keys include the forwarded bodies, even in programs with no
   external adapter. Changing only the count expression two packages away
   changes a compiled client's output from 2 to 12 and back. The REPL
   emits specializations on demand and skips runtime registration of
   the generic templates.

This trades generated code for type-specific cleanup. The verifier counts
six distinct `project` signatures in the application. Calls that bind the
same types in a different order share a body within a package. Separate
calling packages can still generate their own copies. No cross-package
code size or execution time comparison has been made for this approach.

## Generic filter and reduce

The [library](../../examples/coverage/packages/overloadops/ops.kvist) delegates
to `arr` and `data`. The [qualified calls](../../examples/coverage/packages/ownership-overload-tests.kvist)
with individually named callbacks work in the normal compiler for slices
and Data. A manual check with scalar Data `'17` produced the same
collection-kind panic through the generic wrappers as through
`data.filter` and `data.reduce`, respectively.

The [adapter](invoicemap/adapter.kvist) supplies five operations for Batch.
A caller imports the names it wants with
`:refer [map filter reduce]`. The single-argument `(filter pred)` still
denotes a transform inside `into`.

The [projection package](projection/projection.kvist) expresses two
different result rules with explicit signatures.

```clojure
(def Filtered (experimental-result filter))

(defn select [$pred: (fn [x: $T] -> bool), xs: $C] -> (Filtered C)
  (filter pred xs))

(defn fold [$step: (fn [acc: $A, x: $T] -> A), init: A, xs: $C] -> A
  (reduce step init xs))
```

| Operation | What selects the callback | What determines the return type |
|---|---|---|
| `map` | Item type | The implementation and callback output, expressed as `(Mapped C U)` |
| `filter` | Item type, with a required `bool` result | The implementation for `C`, expressed as `(Filtered C)` |
| `reduce` | Accumulator and item types, in that order | The type `A` of the initial value, which the step must also return |

A Batch contains invoices. Filtering it produces `[dynamic]Invoice`.
Filtering sequential Data produces Data. Returning `C` from `select` would
incorrectly promise a Batch for the first call and a slice for a slice input.
Reducing either result needs no associated type. The following calls use
the same overloaded callback and the same slice of integers.

```clojure
(defn digit [acc: int, x: int] -> int (+ (* 10 acc) x))
(defn any-large? [acc: bool, x: int] -> bool (or acc (> x 1)))
(def collect (overload digit any-large?))

(let [numbers ([]int [1 2 3])]
  (report.summarize collect 4 numbers)      ; 4123
  (report.summarize collect false numbers)) ; true
```

The [report package](report/report.kvist) also combines the two operations.

```clojure
(defn summarize-matching [$pred: (fn [x: $T] -> bool), $step: (fn [acc: $A, x: T] -> A),
                          init: A, items: $Items] -> A
  (let [selected (projection.select pred items)]
    (projection.fold step init selected)))
```

For Batch the generated body filters through the adapter, reduces a native
array and deletes that buffer. For Data it reduces Data and releases the
intermediate. The two passes are eager. The [verifier](verify.py) inspects
all three specialized bodies, including the integer slice case. It also
renames the eager operations to `choose` and `combine` and reverses the
overload members. The declared signatures travel with their new names.
Only the existing transform syntax still uses the names `map` and `filter` here.

The [runtime fixtures](main.kvist) cover the empty slice, empty Batch and
nil Data, a Data accumulator, retained Data items, boolean field selectors,
captured locals and single evaluation of fixed-array and seed expressions.
For a slice of three integers the qualified and forwarded filters each
allocate one equally sized buffer. Both integer reductions allocate
nothing. These are allocation checks for that fixture. They do not
measure throughput.

## One default per program

The application selects the default by importing the
[customer adapter](customerids/adapter.kvist). Every package then uses
`Customer.id` for `entity-id`. A CRM comparison can supply its own key
directly to the same generic algorithm. Here two customers have different
internal IDs and share one external ID.

```clojure
(defn external-id [c: customers.Customer] -> int c.external-id)

(let [a (customers.Customer 1 100)
      b (customers.Customer 2 100)]
  (identity.same-id? a b)              ; false
  (identity.same-by? external-id a b)  ; true
  (identity.same-id? a b))             ; false
```

The [executable test](main.kvist) checks all three results. The explicit
key is a compile-time argument and affects only the middle call. It needs
no second registration. Two competing registrations remain an error.

## Forwarding through generic functions

The [search package](search/search.kvist) imports only [pairs](pairs/pairs.kvist).
Neither package knows the Customer type or the adapter.

```clojure
;; pairs
(defn matches? [a: $T, b: T] -> bool
  (identity.same-id? a b))

;; search
(defn contains-entity? [xs: []$U, target: U] -> bool
  (for [x xs]
    (when (pairs.matches? x target)
      (return true)))
  false)
```

At the application call site, the element type is concrete. These calls
compare internal IDs even when the external IDs suggest the opposite.

```clojure
(let [clients ([]customers.Customer [(customers.Customer 1 100)])]
  (search.contains-entity? clients (customers.Customer 1 200))  ; true
  (search.contains-entity? clients (customers.Customer 2 100))) ; false
```

Previously the compiler tried to look up an implementation for `$T` while
compiling `matches?`. Now the [inference pass](../../src/odin/kvist/experimental_forwarding.odin)
records that `matches?` needs `entity-id` for `T`. It follows the call in
`contains-entity?` and infers the same requirement for `U`. This repeats
until no new operation and type parameter pairs appear. Only then does
the compiler split the program into packages.

The application supplies `customer-id` to `contains-entity?`. Both generic
functions pass it on as an Odin compile-time parameter. In the generated
Odin, with names shortened, the loop looks like this.

```odin
contains_entity :: proc(xs: []$U, target: U, $impl: $F) -> bool {
    for x in xs {
        if pairs.matches(x, target, impl) { return true }
    }
    return false
}
```

The same source functions work for User and int. The verifier also calls
a function requiring two distinct receiver types, reverses import order
and removes one adapter. The error points to the concrete call in the
application. An explicit key passed to `same-by?` needs no inferred default.

## Reproduce

From the repository root, with Python 3 and Odin on the path, run

```sh
python3 experiments/static-extensions/verify.py
```

The script builds a separate CLI with
`-define:KVIST_EXPERIMENTAL_EXTENSIONS=true`. It copies the inputs, edits
the copies and uses a private cache. The normal compiler leaves the
experimental forms disabled. To keep the generated Odin for inspection, run

```sh
work=$(mktemp -d)
odin build src/cli/kvist -define:KVIST_EXPERIMENTAL_EXTENSIONS=true -out:"$work/kvist"
KVIST_ROOT="$PWD/src/kvist" KVIST_CACHE_DIR="$work/cache" "$work/kvist" test \
  experiments/static-extensions/main.kvist --track-memory --ownership-audit \
  --generated "$work/main.odin"
KVIST_ROOT="$PWD/src/kvist" KVIST_CACHE_DIR="$work/cache" "$work/kvist" test \
  experiments/static-extensions/access/main.kvist --track-memory --ownership-audit \
  --generated "$work/access.odin"
```

## Where the generic algorithm gets its implementation

The [identity library](identity/identity.kvist) supplies an integer ID
operation and a generic equality algorithm. The algorithm calls its
compile-time parameter twice. It has no domain imports.

```clojure
(defn same-by? [$get-id: (fn [item: $T] -> int), a: T, b: T] -> bool
  (= (get-id a) (get-id b)))
```

The [invoice adapter](invoiceids/adapter.kvist) implements the operation
using a private helper and registers its public function with
`(identity.implement invoice-id)`. To add support, the application imports
the adapter and calls `(identity.same-id? invoice other)`. The library's
macro binds the first argument once, looks up the implementation for that
local's type and supplies the function to `same-by?`. With package names
shortened, the two forms of generated calls look like this.

```odin
identity.same_by_p(invoices.invoice_id, item, other)
batches.map_batch(serial, batch)
```

Odin specializes the first procedure on the selected function. The second
call already names its target. The values retain their original layouts.
There is no runtime protocol table, wrapper or type switch. The generic
body appears once in the generated library source. This says nothing about
how many machine-code copies Odin emits.

## Comparison

| Approach | Three independent adapters | Adapter calls the library's integer helper |
|---|---|---|
| A. Assemble the group in the algorithm package | Works when the library imports all three adapters | Source import cycle from library to adapter and back |
| B. Select at the caller and pass a compile-time procedure | Works with the original library and an extra application import | Works with the same dependency direction |

A is a hand-assembled control generated by the script. It removes the
registration macros and their imports, then puts the three functions in
the library's group. This demonstrates the dependency issue for that
placement of the group. Other compilation strategies could move the body.
B uses the experimental compiler. Its macro requests an implementation.
The compiler resolves it at a concrete call site, including through the
generic calls above.

On macOS arm64 with Odin `dev-2026-09:a2fb372b7`, one run generated 2,901
bytes of Odin for A and 2,844 for B, counting the entry and package files.
One cold build each took 0.369 s and 0.354 s respectively. These samples
only check scale. The dependency graph is the reason to pursue B.

## Behavior under test

- A package can implement a protocol for its own struct across any import
  chain. The application opts in to separate adapters by declaring them
  locally or importing them directly. One set applies to the whole compilation.
- A missing invoice adapter gives a Kvist error from the lookup in
  `same-id?`. Two competing adapters give the same conflict with both
  source locations in either import order. Adding the adapter back works.
- User, Order, Invoice and Odin's `time.Duration` have equal and unequal
  cases. A counter checks that two side-effecting arguments run twice in total.
  The three mapping calls run under memory tracking and the ownership audit.
- Cold and warm builds agree. Changing only the invoice registration
  changes the default in both the application and a separate compiled
  caller. An explicit comparison by serial number stays unchanged. Replacing
  the body of `matches?` with structural equality removes the inferred
  parameter from two package interfaces. Restoring the body adds it back. Package
  invalidation currently includes the visible members and every package
  interface whenever extensions are active. This is deliberately broad.
- A live REPL observes adapter edits through the search loop, redefines
  a caller with the macro inside `not` and defines a generic caller. The
  REPL reuses the loader's canonical prefix when a macro package is first
  imported transitively. Compile-time parameters have no runtime slots,
  and a nested Odin procedure inspects only its own parameters and locals.

## Before making this a language feature

The experimental forms are internal probes. The registration form links a
named procedure to a known overload after expansion. Value operations select a receiver by the position of `$Self`.
Plain extensions use the last positional argument and the arity. The lookup
form accepts a local witness for a unary operation. The experiment covers
named structs and qualified Odin types. Callback operations take one callback
first and a receiver last. The callback receives its item last. Earlier
inputs are concrete types or type variables bound by value arguments.
Each receiver needs a unique implementation. Callback operations accept the array family via
slices. Value operations can declare a separate fixed-array member.
Overload selection requires a concrete input type and a unique matching
declaration. Ranking polymorphic candidates and resolving arbitrary
overlapping signatures remain open. Ordinary unresolved group calls can
still reach Odin diagnostics.

Forwarding covers calls to named functions with all arguments supplied
positionally. The outer call must determine the receiver and callback
types. Unary lookup uses the experimental macro. Collection operations require an explicit
declaration. Ordinary Odin overloads retain their normal behavior.

The associated result is currently supported as the entire single return
type of a named function. Its arguments must be type parameters that
match an inferred operation. Indexing and filtering take one type
argument and mapping takes two. The prototype covers the native array
and Data result shapes above. Nested type applications and arbitrary
protocol operations are still open.
