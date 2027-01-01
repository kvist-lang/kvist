# Static protocols

The standard compiler checks a named operation and selects its implementation
at compile time. A generic function can use the operation on a type it knows
only through a protocol. The generated Odin calls a concrete procedure.

Run [a single-file example](../examples/language/protocols.kvist) or the
[ordering application](../experiments/protocol-candidate/app/main.kvist).

```sh
export KVIST_ROOT="$PWD/src/kvist"
odin build src/cli/kvist -out:./kvist
./kvist run examples/language/protocols.kvist
./kvist run experiments/protocol-candidate/app/main.kvist
```

The first program chooses a job that is ready. The second picks the later
of two releases without exposing version fields to the ordering library.

## What a library author writes

The [ordering package](../experiments/core-foundations/ordering/ops/ops.kvist)
publishes the protocol, its method and an ordinary generic function.

```clojure
(defprotocol Comparable
  (compare [a: $Self b: Self] -> int))

(defn later [a: (Comparable $T) b: T] -> T
  (if (< (compare a b) 0) b a))
```

The first argument selects the implementation. `$Self` introduces the
receiver type and `Self` requires a second value of that same type.
`(Comparable $T)` requires an implementation for the concrete `T`.
The return value of `later` has type `T`, so a caller can read its fields
directly. The method returns an `int`. Only its sign matters. On a tie
`later` returns the first argument.

A function can require implementations for several independent arguments.
Give each receiver its own type variable. Here each comparison is internal
to one pair. The two pairs can have different element types.

```clojure
(defn both-later? [a: (Comparable $A) b: A x: (Comparable $X) y: X] -> bool
  (and (> (compare a b) 0) (> (compare x y) 0)))
```

Each call, including a call forwarded through another generic function,
needs the matching operation on that receiver. A constraint on `$A`
cannot discharge a requirement on `$X`.

The [model](../experiments/core-foundations/model/model.kvist) contains a
plain `Version` struct. A [separate adapter](../experiments/core-foundations/ordering/versions/versions.kvist)
imports the model and the protocol. Its private `compare-versions` function
compares major, minor and patch in order. The registration is small.

```clojure
(import "kvist:protocols" :refer [extend-type])

(extend-type model.Version
  ops.Comparable
  (compare compare-versions))
```

The compiler checks the argument and result types. The adapter author
owns the comparison laws. The [ordering tests](../experiments/core-foundations/ordering/tests/main.kvist)
exercise sign symmetry, transitivity, ties and both integer limits.

## What the application chooses

The [consumer](../experiments/protocol-candidate/app/main.kvist) imports
the adapter directly and refers to the method by name.

```clojure
(import bridge "../bridge")
(import model "../../core-foundations/model")
(import "../../core-foundations/ordering/ops" :as ops :refer [compare])
(import versions "../../core-foundations/ordering/versions")

(let [a (model.Version 1 0 4)
      b (bridge.release 2)
      newest (ops.later a b)]
  (println newest.major (compare a b) (local-order by-patch a b)))
```

This prints `2 -1 1`. The generic call selects version 2.0.0. The direct
comparison places 1.0.4 first. In `local-order` a parameter named `compare`
shadows the import. Its caller supplies a comparison by patch alone, so
patch 4 follows patch 0.

- A registration declared in the package that defines the receiver struct
  follows that type through imports. If `items` defines `Items` and registers
  it with `coll.Reducible`, a `model` package can use `(transduce (filter
  positive?) + 0 (i.Items 3))`. The application only needs to import `model`.
  The [package tests](../tests/compiler_package_identity_test.odin) cover
  sibling files, import order and a second package with its own `Items`.
- The application selects one implementation per protocol and concrete
  receiver for the whole program. To register a type from another package,
  declare the adapter in the entry package or import the adapter directly.
  Loading a separate adapter through a [dependency](../experiments/protocol-candidate/bridge/bridge.kvist)
  alone leaves it inactive. Removing the direct import points to the
  receiver in `ops.later` and identifies the adapter to import.
- Two visible registrations are an error. The diagnostic must name both
  source locations in a stable order. Changing import order cannot choose
  a winner.
- `(compare a 17)` must point at `17` and report `expected Version, got int`.
  A missing or mismatched implementation must fail in Kvist before Odin runs.
- The generic call specializes to a concrete procedure. It and the direct
  call invoke the same comparator. The local function parameter retains
  ordinary Kvist call semantics.

## A second use case for adapter selection

The [queue](../experiments/protocol-candidate/queue/app/main.kvist)
chooses between two jobs. Its [generic policy](../experiments/protocol-candidate/queue/policy/policy.kvist)
only needs to ask whether an item is ready at a given time.

```clojure
(defprotocol Runnable
  (ready? [item: $Self now: int] -> bool))

(defn choose [a: (Runnable $T) b: T now: int] -> [item: T found?: bool]
  (cond
    (ready? a now) (return a true)
    (ready? b now) (return b true)
    :else (return a false)))
```

The method has a fixed boolean result. The ordinary procedure can still
return a concrete item and a flag. The [model](../experiments/protocol-candidate/queue/jobs/jobs.kvist)
knows nothing about the scheduling rule. Job 17 is new and due at tick
5. Job 23 has failed once and is due again at tick 8. Job 42 has exhausted
its three attempts. The application prints `-1` if no item qualifies.

| Direct import in `app/main.kvist` | Tick 4 | Tick 5 | Tick 8 | Tick 8 with job 42 replacing job 17 |
|---|---:|---:|---:|---:|
| [`(import rules "../first")`](../experiments/protocol-candidate/queue/first/first.kvist) | -1 | 17 | 17 | -1 |
| [`(import rules "../retry")`](../experiments/protocol-candidate/queue/retry/retry.kvist) | -1 | -1 | 23 | 23 |

The two choices have the same source length. The verifier also preserves
the timestamp and checks `lifetimes --calls` against each selected
procedure. Importing both adapters reports both registrations in stable
order. Importing neither points at the first job passed to `choose`.
A scheduler that needs to switch policies during a run should accept
an explicit function argument.

## Collection contracts

Start with the operation a source can supply. Consumers use the same
core names on native arrays and on new types. Each registration below
stands alone. The [complete examples](../experiments/collection-contracts/README.md)
show the typed procedures, imports and runtime checks.

```clojure
(import coll "kvist:coll")
(import "kvist:protocols" :refer [extend-type])

(extend-type Signal coll.Reducible (reduce-step reduce-signal))
(extend-type Header coll.Counted (count sample-count))
(extend-type Clock coll.Indexed (nth timestamp))
```

| Contract | Promise | Consumers |
| --- | --- | --- |
| `Reducible` | Offer each item in order. Keep the accumulator returned by the step and stop immediately on `done?`. | `reduce`, `reductions`, `run!`, `find`, `some`, `transduce`, `into` |
| `Counted` | Supply the number of items as an `int`. | `count`, `empty?` |
| `Indexed` | Read a concrete plain item at a valid zero-based index. | `nth`, `coll.first-item` |

The [signal reducer](../experiments/collection-contracts/signal/signal.kvist)
can stop halfway through a run. A saved transform with `take` starts with
a fresh quota each time. With `take 0` the source expression is evaluated
and the reducer is never called. A `for` loop still needs an iterable
source. See [transform sources](transforms.md#sources).

A reducer returns its accumulator even when reading fails. When an
application needs every row, the source can record the outcome in a
caller-owned report. The [contact reader](../experiments/collection-contracts/refresh/README.md)
records exhaustion, cancellation, consumer stop and read errors
separately. After the file closes, `idx.refresh!` checks the report
through a predicate supplied by the caller.

### Traversing an indexed source

When a type already supplies both `Counted` and `Indexed`, its author can
choose to offer rows in index order. Use `coll.reduce-by-index` inside
a named adapter and register that adapter explicitly.

```clojure
(defn- reduce-clock [step: (fn [acc: $A x: int] -> [value: A done?: bool])
                     init: A xs: Clock] -> A
  (coll.reduce-by-index step init xs))
(extend-type Clock coll.Reducible (reduce-step reduce-clock))
```

The adapter reads the count once. It passes items from index zero to
the step, keeps each new accumulator and stops immediately on `done?`.
Indices must stay valid throughout the reduction. Use this when indexed
reads are cheap and the count describes precisely the accessible range.
For an expensive index or a different traversal order, supply your own
loop. Count and indexing alone never install a reducer.

The [clock and sensor columns](../experiments/collection-contracts/indexed/README.md)
use the same traversal for computed timestamps and records assembled from
two arrays. Both work with ordinary consumers such as `find` and `into`.

A generic caller can also pass a typed step, its seed and an explicit
bound to a [library scan](../experiments/collection-contracts/indexed/README.md#why-a-source-macro).
The receiver determines the element type. The seed can carry an independent
type variable declared by the caller. Kvist checks the step's input and
return types in that scope and preserves the helper's own accumulator
parameter in the generated procedure.

### Reading from a cursor

When a reader already has a next operation, use `coll.reduce-cursor`
inside its adapter. Here `Changes` holds a pointer to a ledger, and
`next!` takes that pointer and returns an `Entry` and a presence flag.

```clojure
(defn reduce-changes [step: (fn [acc: $A item: Entry] -> [value: A done?: bool])
                      init: A xs: Changes] -> A
  (coll.reduce-cursor step init next! xs.ledger))

(extend-type Changes coll.Reducible (reduce-step reduce-changes))
```

The [ledger tests](../experiments/collection-contracts/cursor/main.kvist)
reuse a saved transform on the same cursor. After the second accepted
entry the loop returns the latest accumulator immediately. The next
call starts with the following entry. A missing item ends the loop
without invoking the step.

The cursor owner opens and closes resources, records the reason for
stopping and decides whether a prefix is sufficient. Parse views into
a reusable buffer before the next read if the result must outlive it.
See the [file reader](../experiments/collection-contracts/rows/README.md)
and [journal recovery](../experiments/functional-vev/journal/README.md)
for two different validation policies. For a slice or an existing
`for` source, use `coll.reduce-slice` or `coll.reduce-source` directly.

### Resuming at a change of key

A run groups consecutive items with equal keys. For temperatures
`[-5 -3 0 -7]`, the first frost spell lasts two days. The reader
knows that only after seeing day three. `kvist:runs` keeps that
third day's key, so the next call starts with the warm day.

```clojure
(import runs "kvist:runs")

(defstruct History [days: []int position: int state: runs.State pending: bool])
(defn frost? [temperature: int] -> bool (< temperature 0))

(defn read! [c: ^History] -> [temperature: int status: runs.Read]
  (when (= c^.position (len c^.days)) (return 0 .End))
  (let [day c^.days[c^.position]]
    (inc! c^.position)
    (return day .Item)))

(let [c (History :days ([]int [-5 -3 0 -7]))
      [frozen days] (runs.next! read! frost? (addr c) (addr c.state) (addr c.pending))]
  (println frozen days c.position))  ; true 2 3
```

Keep the same cursor, state and key slot for subsequent calls.
The reader returns `.Item`, `.End` or `.Fail`. Only items call the
classifier. The key must stay valid across reads, including buffer
refills. Keep a stable value such as an integer in the slot.

* A positive length delivers one complete run. In `.Pending` the
  first key of the next run is already stored.
* `.Done` can accompany a final positive length. A zero length ends
  traversal. Further calls make no reads.
* `.Failed` discards an incomplete run and ends traversal. The caller
  decides whether previously delivered runs are still useful.

The [frost example](../examples/collections/frost-spells.kvist) exposes
each run as an ordinary record through `coll.reduce-cursor`. A consumer
takes one record and a second consumer resumes on the same source.
The [file](../experiments/collection-contracts/runs/README.md#resuming-at-the-next-run)
and [database](../experiments/functional-vev/summaries/README.md) examples
exercise errors and cancellation.

## Calling a struct value

A typed attribute can serve as a key in one expression and read a row
in the next. Import `Callable` from `kvist:protocols` and register the
reader once for the struct type. The reader takes the attribute first
and one input second.

```clojure
(import "kvist:protocols" :refer [extend-type Callable])

(defstruct Scale [factor: int])
(def double-it (Scale 2))
(defn- apply-scale [scale: Scale x: int] -> int (* scale.factor x))
(extend-type Scale Callable (invoke apply-scale))

(defn scale-one [scale: Scale x: int] -> int (scale x))
(defn demo [xs: []int]
  (let [doubled (map double-it xs) :defer]
    (println (double-it 7) (scale-one double-it 7) doubled)))
```

Here `(double-it 7)` calls `(apply-scale double-it 7)`. The value
passed to `scale-one` is still a `Scale`. A direct call can also use a
local whose concrete struct type Kvist can infer. A package constant
can serve as a unary callback in `map`, `filter`, a saved `comp`, or a
function parameter with a matching signature. Kvist generates a
procedure that supplies the constant.

A local receiver can carry data chosen at runtime. In a unary transform
or a positional call to a named function with a static callback parameter
(`$f`), Kvist captures the receiver as it would in a typed `fn`.
The [lookup example](../experiments/callable/activity.kvist) reads users
from a slice by index.

```clojure
(let [[reader ready] (u.lookup users)
      [row found] (coll.some reader ids)
      selected (comp (keep reader) u.activity)]
  (when (and ready found) (println row.attempts))
  (transduce selected + 0 ids))
```

A saved transformation keeps the receiver value from the binding site,
even if a nested scope reuses its name. The caller must keep the
underlying rows alive. A parameter declared as `u.Lookup` still gets
the struct itself. Use a typed `fn` to adapt a signature or decide what
to do with an additional status.

For a stateless reader, [`kvist:protocols/readers`](../src/kvist/protocols/readers/readers.kvist)
can generate the receiver type, constant and registration together.

```clojure
(import "kvist:protocols/readers" :refer [defreader])

(defreader Amount amount read-amount)
(defn- read-amount [field: Amount x: int] -> [n: int present: bool]
  (return x (>= x 0)))
```

`(amount 0)` returns zero and true. The public `extend-type` expansion
uses the same one-method, named-procedure contract as a direct call.
A receiver such as `Scale` that stores a factor still needs its explicit
struct and registration.

The [attribute example](../experiments/callable/README.md) uses the same
mechanism with a reader that returns a string and a status.

```clojure
(let [[address status] (u.email user)
      [stored known] (u.read-text u.email user)]
  (and (= address stored) (= status known)))
```

Both calls retain every result. A callback parameter that explicitly
accepts the pair can receive `u.email`. A scalar `map` needs a decision
about missing values, so `(map u.email users)` reports an error at
`u.email`. The [client](../experiments/callable/main.kvist) uses
`(map address-or-label selected)` to preserve a stored empty string
and label a missing address. Its boolean reader works directly in
`(filter u.active? users)`.

A reader returning a named pair such as `[n: int found: bool]` can
serve as a `keep` transform. For example, `(transduce (keep i.amount)
+ 0 ids)` sums only the values whose flag is true. The second result
must be a boolean. An enum status requires an explicit decision about
which values to keep.

Each concrete struct has at most one registration. The two parameters
must be concrete and borrowed, without defaults. The reader may be
private. The usual import rules apply to separate adapters. This
built-in protocol gets its full result signature from the reader.
It adds no runtime dispatch or implicit conversion of ordinary values.

### Exporting a typed query

The [users package](../experiments/callable/users/activity.kvist)
converts its domain status to a presence flag. It exports a reader
and a saved transformation. A [client](../experiments/callable/activity.kvist)
can choose its own result shape.

```clojure
(import coll "kvist:coll")
(import u "./users")

(let [[n present] (coll.some u.recorded-attempts users)
      page (into [dynamic]int (comp u.activity (take 1)) users) :defer
      total (transduce u.activity + 0 users)]
  (println n present page total))
```

`coll.some` takes the first successful read across all users.
`u.activity` filters for active users first. Each consumer starts
a fresh traversal. The page limit counts successful reads.
Kvist binds generic callback results from the entire signature,
including each named status slot. A reader that returns one value
cannot supply a value and a presence flag.

The [Vev ledger](../experiments/callable/ledger/README.md) uses this
pattern with database entities. The [Ro planner](../experiments/ro-config/queries/README.md)
uses it with decoded Data. Both keep validation and the meaning of
absence in the library. Clients can request a summary or compose
their own transformation with the exported rule.

## Using a method as a callback

A unary method with a fixed scalar result can be a predicate or mapper.
Use its name directly. Each call supplies the input type that determines
which procedure runs. Here two independent protocols describe eligibility
and a score.

```clojure
(defprotocol Ready (ready? [x: $Self] -> bool))
(defprotocol Scored (score [x: $Self] -> int))

(def first-two (comp (filter ready?) (map score) (take 2)))

(into [dynamic]int first-two jobs)
(transduce first-two + 0 attempts)
(count-if ready? jobs)
(map score (filter ready? attempts))
```

In the [complete example](../experiments/collection-contracts/methods/main.kvist)
a job is ready when unblocked. An attempt qualifies when earnings cover
its penalty. Jobs use their stored points. Attempts use the difference.
The same saved transformation gives `[0 7]` for jobs and `[2 5]` for
attempts. Both calls start with a fresh quota.

A fixed scalar method can read a record that contains borrowed strings,
including a nested record such as an invoice recipient. The result
cannot carry those strings away. In the [invoice example](../experiments/functional-vev/borrowed/README.md)
the predicate checks an issue code and the mapper reads a number.

```clojure
(defprotocol Availability (available? [row: $Self] -> bool))
(defprotocol Terms (days [row: $Self] -> int))

(defn- ready? [row: books.Row] -> bool (= row.issue .None))
(defn- row-days [row: books.Row] -> int row.recipient.days)
(extend-type books.Row Availability (available? ready?))
(extend-type books.Row Terms (days row-days))

(def available-days (comp (filter available?) (map days)))
(transduce available-days + 0 rows)
(count-if available? rows)
```

The application keeps the snapshot alive during traversal. Both calls
use the original rows. Only the totals need to survive the snapshot.
Fields that require cleanup, slices and pointers are outside this
extension to scalar methods. Associated lookup results still require
plain values.

A library can also ask for a static function of a known signature.

```clojure
(defn apply-to [$f: (fn [x: $T] -> $U) x: T] -> U (f x))
(apply-to score (Attempt 5 3))  ;; 2
```

Here the argument determines `T`, the selected method determines `U`
and the generated call passes the concrete procedure. Use a positional
argument with a static parameter such as `$f`. A method name by itself
has no runtime value. The compiler rejects a missing implementation,
a hidden adapter procedure or a predicate that returns an integer.
Use `kvist lifetimes FILE --calls` to see the selected targets.

The [Vev consumer](../experiments/functional-vev/fields/README.md) applies
this idiom to a projection of stored payment terms and to unsaved drafts.
It also shows a second supported case. A static reader may return a
plain associated item followed by a boolean. Its receiver, key and
result must agree with the concrete signature at the call.

For a borrowed string, keep the underlying storage live. A
[named reader](ownership.md#reading-a-text-field) can identify the
source of the text. The [invoice example](../experiments/functional-vev/attributes/README.md)
keeps an ordinary overload for the database lookup.

## A value and a presence flag

A lookup can associate a value type with each receiver. The first
named slot supplies the value. The second must be `bool`. The names
can differ between the protocol and its implementation.

```clojure
(defprotocol Lookup
  (lookup [xs: $Self key: int] -> [value: (result Self) ok: bool]))

(defn get-or [xs: (Lookup $C $V) key: int fallback: V] -> V
  (let [[v ok] (lookup xs key)]
    (if ok v fallback)))
```

In the [catalog example](../experiments/core-foundations/lookup/README.md)
the same function returns an integer for a dense counter and a product
record for a sparse inventory. The adapter determines `V` even for empty
input. The caller's fallback must already match. A stored zero is present.
The receiver may contain slices. The associated item can be a concrete
plain value or a string with a known origin. Slices, pointers, Data
and records containing borrowed or managed fields remain outside
this result contract.

### Returning text from a lookup

A string in the first slot of a pair ending in `bool` can refer to a
literal, a string argument or a borrowed string field. The compiler
checks every exit of the selected reader, including a miss. A fresh
allocation, a changed descriptor, an unknown origin or a choice between
different fields inside the reader fails this check.

```clojure
(defprotocol Label
  (label [row: $Self present: bool] -> [value: (result Self) ok: bool]))
(defstruct Caption [title: string])
(defn read-title [row: Caption present: bool] -> [v: string ok: bool]
  (return row.title present))
(extend-type Caption Label (label read-title))

(defn label-or [row: (Label $R $V) present: bool fallback: V] -> V
  (or-else (label row present) fallback))
```

Keep both `row.title` and `fallback` alive while a result can refer to
either one. The boolean alone borrows neither. The
[comparison](../experiments/core-foundations/lookup/text/README.md)
follows the selected implementation through forwarding calls, `try`,
destructuring and fallback, including after an imported reader changes.

## Returning an existing record

A method with a fixed record result can return its receiver or one
of its direct fields. The implementation takes one argument and has
a single expression, optionally wrapped in `return`.

```clojure
(defprotocol View (entity [v: $Self] -> Ref))
(defn as-ref [v: Ref] -> Ref v)
(defn account-ref [v: Account] -> Ref v.ref)
(extend-type Ref View (entity as-ref))
(extend-type Account View (entity account-ref))
```

Both records may contain plain values and opaque handles declared with
`(distinct rawptr)`. A copied handle still depends on the lifetime of
its resource. The application keeps that resource alive. This rule
does not apply to an associated item. [Vev](../experiments/functional-vev/README.md)
uses it to recover an entity including its snapshot, then calls an ordinary
overload to read text. A separate [invoice projection](../experiments/functional-vev/borrowed/README.md)
can expose an existing email field through a protocol. The opaque
database handle alone cannot prove how long that email stays valid.

## Where to draw the boundary

| Standard compiler | Outside this contract |
|---|---|
| One user method with a fixed scalar result on a plain struct or one containing borrowed text, a record projection, or a plain value or proven text view with a flag | Arbitrary result tuples, multiple requirements, custom callback protocols, managed results and unproven views |
| Independent named adapters for `Counted`, `Indexed` and `Reducible` on Kvist structs | Automatic iterator registration and qualified Odin receivers |
| `defprotocol`, explicit constraints on several receivers and ordinary qualified or referred calls | Inferred public constraints and overloads of constrained procedures |
| `extend-type` with a named, typed procedure, including a private one | Inline method bodies, grouped adoptions and `:source` iterators |
| Unary scalar methods in typed pipelines and plain lookup methods as static readers | Runtime method values and arbitrary callback results |
| [Callable struct values](#calling-a-struct-value) with one input, including local readers in unary transforms and static callback positions | Multiple arities, escaping closures and discarding a status in a scalar pipeline |
| One application-wide choice per pair, made at compile time | Runtime dispatch and per-call adapter selection |

Use an ordinary function argument when the caller already knows which
operation to supply. The [two-source lookup](../experiments/core-foundations/lookup-methods/README.md)
illustrates this choice. Keep the lower-level `experimental-operation`,
`experimental-protocol` and `experimental-extend-protocol` forms internal.
The [Kvist macro](../src/kvist/protocols/protocols.kvist) can continue to
use them. Existing core collection operations retain their own contracts.

## How to check a change

Run the [focused check](../experiments/protocol-candidate/verify.py) from
the repository root. It builds standard and wider compilers. To reuse
binaries, pass `--standard-compiler PATH` and `--compiler PATH` respectively.

```sh
python3 experiments/protocol-candidate/verify.py
```

Both compilers show the declared signatures through `doc` and `lookup`.
`xref` locates the method. `references` separates the two bindings and
omits the declaration. Inspect the two sides of the call independently.

```sh
./kvist requirements experiments/core-foundations/ordering/ops/ops.kvist
./kvist lifetimes experiments/protocol-candidate/app/main.kvist --calls
```

`requirements` reports `Comparable` on `T` for `later`. The call report
links `ops.later` to its declaration and its selected implementation.
The `selected` row for `compare` reaches the same private procedure.
The check compares these rows with generated Odin, runs flat and package
builds, tests import edits in a shared cache and evaluates a comparison
in a JSONL REPL session.

The [memory test](../experiments/protocol-candidate/tests/main.kvist) uses
`later` inside an eager `map`. The array has one `:defer` cleanup. The function
returns a sentinel for a short input or copies out the second `Version`.
Memory tracking and the ownership audit cover both paths. Records with
owned storage need separate evidence.

Reuse the [ordering verifier](../experiments/core-foundations/ordering/README.md#reproduce)
for wrong implementations, optimized tests and same-size adapter edits.
The [broader trials](core-foundations.md#p79p82-choose-the-smallest-useful-contract)
cover more complex results and constraints.

### Limits of standard protocols

The [negative tests](../tests/compiler_standard_protocols_test.odin) check
method signatures, receiver storage, inferred constraints, passing a method
as a runtime value and attempts to register an adapter through internal forms.
[Collection tests](../tests/compiler_collection_contracts_test.odin) also
check the status slot, the item type and the shape of record projections.
A generic caller forwarding a requirement must declare it too. A local
binding that shadows a method still has its original meaning.

```sh
odin test tests -define:ODIN_TEST_THREADS=1 \
  -define:ODIN_TEST_NAMES=tests.standard_protocols_admit_explicit_value_calls,tests.standard_protocols_reject_wider_contracts,tests.standard_collection_projections,tests.standard_collection_boundaries,tests.scalar_protocol_methods_as_static_callbacks,tests.scalar_protocol_accepts_borrowed_text_in_nested_rows,tests.scalar_protocol_callback_errors,tests.static_lookup_fallback_requires_plain_result
```

The integration check compiles an inline adapter in the wider build and
requires the standard build to reject it using the same cache.
`KVIST_EXPERIMENTAL_EXTENSIONS` enables the wider contracts. The
standard compiler accepts protocol declarations in source files.
An interactive session can call operations defined by those files.
