# A small core for native Kvist

**Direction agreed 28 December 2026.** This plan extends the
[collection architecture](collection-architecture.md) to ordinary values,
functions and resources. The [language reference](language.md) and
[package guide](packages.md) describe what ships. The interfaces below
are proposals until their individual trials have passed review.

**30 December update.** The [abstractions plan](abstractions-plan.md) now
guides the work. Standard Kvist supports [collection adapters, plain
lookup values and fixed record projections](protocols.md#collection-contracts).

**29 December update.** [Static protocols](protocols.md) support a single
scalar method. [Function composition](packages.md#composing-functions)
ships as an explicit import from `kvist:core` for named scalar functions.
The examples using string results, capturing combinators and wider
protocol signatures below still describe trials.

The [first executable round](../experiments/core-foundations/README.md)
covers P52–P56. The [release manifest](../experiments/core-foundations/README.md#p61-stream-a-release-manifest)
uses the second round, P57–P62. The [inbox](#third-implementation-round)
uses P63–P68 and [runtime thresholds](#p69-save-a-scalar-in-a-local-function).
The result tables distinguish standard behavior from
features that still require `KVIST_EXPERIMENTAL_EXTENSIONS`.

A user should be able to name a rule once, pass it to another package
and find the selected implementation at the call site. A library author
should be able to teach an existing operation about a type defined in a
different package. Neither author should have to install a global method
table or pay for a boxed value at every call.

## Starting point

At `e14c1d6a`, [core](../src/kvist/core/core.kvist) supplies macros for
threading, updates, control flow, printing and inspection. The standard
compiler also exposes [29 collection operations](packages.md#core-collections).
The implementation can live in another Kvist package. A public name in
core is a commitment to an operation's meaning across types.

- [Counted, Indexed and Reducible](../src/kvist/coll/coll.kvist) describe
  independent requirements. Traversal requires neither size nor indexing.
  User declarations and adapters remain behind
  `KVIST_EXPERIMENTAL_EXTENSIONS`. An application explicitly imports its
  adapters. The compiler resolves each operation using static types.
- [Named transforms](transforms.md#name-a-rule-once) describe work that a
  consumer will run. A typed procedure still has an explicit signature.
  An ordinary function called `comp` can already exist in user code.
- Native values follow Odin copying and aliasing rules. [Data](data.md)
  has a managed lifetime. The [ownership audit](ownership.md) follows
  known borrow and cleanup contracts. It cannot prove arbitrary native
  code safe. A convenience function must preserve this distinction.
- `println` and `str` currently use Odin formatting. `str` creates an owned
  string. `tap>` prints and returns its input. `try`, `if-ok`, `defer` and
  cleanup bindings already support fallible operations and resource scopes.

## Five foundations

| Area | Questions a caller should be able to answer | First evidence |
|---|---|---|
| Functions | What is captured, when is it evaluated and can the function escape? | One named rule in a direct call, a collection operation and a transform |
| Values | What makes two values equal, ordered or independent? | A domain type with a separately imported comparison, including ties |
| Collections | Which capabilities does the algorithm actually use? | The same code over a slice and a source that can only reduce |
| Resources | Who owns an input or output, what happens on partial progress and when does cleanup run? | A bounded writer and a failed write after a committed prefix |
| Representation | Can the same value render into a caller's buffer and a stream? | One external implementation, two consumers and explicit errors |

Put algorithms and policy in ordinary Kvist first. Use source macros for
binding, evaluation order and generation. Give the compiler responsibility
for lexical identity, type checking, specialization, lifetime checks and
source locations. Keep native I/O, allocator and calling conventions
available. No implicit lazy sequences, deep copies, protocol registry or
mandatory heap-allocated function environment.

## Functions

The following is the desired application vocabulary. These are design
examples. Each spelling needs a separate check against existing bindings.

```clojure
(def eligible? (every-pred active? verified? adult?))
(def display-name (comp str.trim full-name))
(def summarize (juxt user-id display-name eligible?))
(def expensive? (partial < 1000))
```

| Candidate | Intended behavior | Decisions and evidence needed |
|---|---|---|
| `identity` | Return the input once with the same value semantics. | Preserve a native borrow, a managed node and an owned return without inventing a clone. |
| `constantly` | Capture the result at construction. | Evaluate the captured expression once. A repeated call must not hand out the same unique owner twice. |
| `complement` | Negate a boolean predicate. | Check the result type and preserve short-circuit behavior inside the predicate. |
| `comp` | On values, run the rightmost function first. | Infer intermediate types from known signatures. Preserve transform order, user-defined `comp` and explicit qualification. |
| `partial` | Bind leading arguments in source order. | Evaluate each binding once, distinguish invocation from construction and reject invalid escaping captures. |
| `juxt` | Run projections on the same input in source order. | Decide between multiple return slots and a materialized value. Observe lifetimes independently. |
| `every-pred`, `some-fn` | Compose predicates with early exit. | Start with unary boolean predicates. Decide separately whether `some-fn` should return a successful payload and presence flag. |
| `fnil` | Substitute defaults for missing arguments. | Specify absence per type. Never infer absence from zero, false or a valid nil Data item. |

**Order is observable.** For `(comp f g)` on a value, evaluate `g` then
`f`. A transform `(comp (filter keep?) (map f))` filters each input before
mapping it. A failed function call must point to the offending argument or
intermediate type. A name bound in a library continues to denote that
library's function when a caller defines a function with the same spelling.

Start with known signatures and nonescaping use. Test scalar captures,
then borrowed storage and managed Data. Compare the generated code with
handwritten Kvist before choosing a representation for escaping closures.
An explicit type annotation is preferable to guessing a signature. A
proposal for stored environments must account for copying, destruction,
allocator choice and foreign procedure pointers.

## Values and open operations

A protocol should describe one capability that independent algorithms
can consume. Keep explicit adoption. A method with a matching name alone
cannot establish an ordering law or an ownership guarantee.

| Candidate | Contract to test | Main risk |
|---|---|---|
| `Comparable` | `compare` returns a negative, zero or positive result for two values of the same type. | Comparing by subtraction can overflow. Check sign symmetry, transitivity, tie policy and incomparable inputs. |
| `Equatable` | `equal?` defines an explicit equivalence relation for the chosen abstraction. | Native pointer identity, structural Data equality and domain equality can differ. |
| `Hashable` | Equivalent keys produce equal hashes. | Review together with equality, key stability and storage lifetime. An Odin map still uses its native key rules. |
| `Cloneable` | `clone` creates an explicitly independent result under a stated allocator and cleanup contract. | A shallow native copy can retain references. Decide recursive copying and failure cleanup per type. |

The first ordering trial should use a version or another multi-field value.
Keep the model package free of protocol imports. Define the comparison in
an adapter and use it for at least two operations, such as ordering a pair
and choosing a maximum. Compare lexicographically and test integer limits,
equal keys and a second type. Reject mixed operands. No automatic changes
to `=`, native comparison operators or Odin map semantics.

## Collections

Use the [P51 comparison](../experiments/core-expansion/README.md) as a
test of ordinary function forwarding. At the planning baseline, the
wrapper needed a typed literal around a known parameter. A local alias must never acquire a
different declaration's lifetime proof. Preserve the source of truth for
calls across specialization, imported wrappers and warm builds.

| Candidate | Operations to investigate | Required distinction |
|---|---|---|
| `Lookup` | `get`, `contains?` | A missing key differs from a key whose value is zero, false or nil. Specify key and value types separately. |
| `Associative` | `assoc`, `dissoc`, then updates | Immutable Data, copied structs and mutable native maps have different sharing and allocation behavior. Keep mutation visible. |
| `Emptyable` | `empty` | Constructing an empty result must specify representation, retained capacity and allocator. `empty?` is already a query. |
| `Buildable` | Initialize, add, finish and abandon a result | New destinations can discard partial output. Existing destinations can retain a committed prefix. Verify both with `into`. |

Do not require a cursor from a reduction-only source. Keep grouping
qualified while a caller has to choose between a borrowed slice, a reused
window, retained Data or an independent native row. Native `distinct-by`
needs a key lifetime that reaches the last lookup. Test interruption and
cleanup before making it a common step.

## Resources and representation

| Candidate | Start with | Check before adoption |
|---|---|---|
| `Printable` | Write a value to an explicit destination with `print-to`. | Share one implementation across destinations. Propagate errors and byte counts, including a successful prefix on a failed call. |
| `Writable` | Write a borrowed byte slice synchronously. | Specify partial progress, bounded retries and whether buffering needs a later flush. Reuse Odin writers when sufficient. |
| `Readable` | Fill caller-owned storage. | Handle data and EOF together, short reads, invalid counts and the lifetime of borrowed input. |
| `Closeable` | Close a caller-owned resource explicitly with `close!`. | Decide whether failure is recoverable and which error survives if body and close both fail. |

Use a domain type with an external printer, one fixed buffer and one
stream. Keep the protocol independent of presentation policy. A writer
may borrow bytes during a call and must copy them to retain them. A
successful write does not promise durable storage. A writer owned by the
caller stays open. Compare exact output, counts, allocation and error
paths with a direct implementation. The [record writer](../experiments/framed-stream/sink.md)
already supplies a baseline for partial progress.

Potential consumers are `println`, `str` and `tap>`. Rendering directly
to a writer should permit a caller to avoid an intermediate string.
Building a string still creates owned storage. Keep display text separate
from EDN serialization and round-trip decoding. Decide the fallback for
unadapted native values and how an existing infallible convenience call
handles a write failure before changing those names.

A possible `(with-open [file (try (open path))] ...)` macro must acquire
once, close successfully acquired resources in reverse order and handle
early return, failed acquisition and failed close. Compare with today's
`defer` and `try` before adding syntax. Never close a borrowed handle
automatically just because its type implements a protocol.

## Control flow, numbers and errors

These are independent library investigations. They do not require a
protocol for each convenience function.

- Try `when-not`, `if-not` and `cond->>` as source macros. Preserve a
  single evaluation of the test or initial value, lexical hygiene,
  unselected branch behavior and tail position where supported. Check
  them beside `when`, `cond->`, `as->`, `when-let` and `if-ok`.
- Specify `some->`, `some->>`, `when-some` and `if-some` only after
  distinguishing nullable values, presence flags and typed errors.
  Stopping on failure and skipping an absent optional field are different
  decisions. Existing `try` must continue to propagate the declared error.
- Audit `zero?`, `pos?`, `neg?`, `even?`, `odd?`, `inc`, `dec`, `abs`
  and `clamp` against Odin and existing names. Preserve type and signedness.
  Check zero, unsigned limits, minimum signed integers and floating-point
  edge cases where relevant. Keep pure helpers distinct from `inc!` and
  `dec!`. Specify checked conversion, overflow and parsing separately.
- Try `error?`, `error-message` and `error-kind` with concrete errors.
  Determine which operation allocates and who frees rendered text.
  Contextual propagation such as `(try (load-config path) "loading config")`
  is a design question. Define the result type, retention of the original
  cause and cleanup of partial values before adding syntax. Avoid a
  universal boxed error representation.

## What the protocol mechanism still needs

1. **Associated types.** Preserve the existing collection item inference.
   Try key, value and error types independently. Infer from declarations
   even for empty sources. Reject conflicting constraints at the call.
2. **Combined requirements.** Require only the operations an algorithm
   uses. Check multiple parameters and multiple capabilities of one
   parameter. Distinguish explicit adoption of a composite protocol from
   separate promises about its parts.
3. **Default implementations.** Let one method be expressed through
   simpler methods in Kvist. Specify override precedence and reject
   recursive defaults without a concrete base.
4. **Conditional implementations.** Investigate a wrapper that supports
   comparison or printing when its element does. Require deterministic
   selection and diagnostics for ambiguous and cyclic dependencies.
5. **Static inspection.** A possible compile-time `(satisfies? Printable User)`
   must use the same imports and resolution as a real call. Distinguish
   absent, ambiguous and inaccessible implementations. Use
   [declaration inspection](tooling.md#protocol-requirements) for a
   generic library and [call inspection](tooling.md#inspect-individual-calls) for resolved calls.
6. **Generic forwarding.** Follow a callback or method through multiple
   packages, specializations and lexical scopes. Check edits to the
   implementation body even if the signature stays fixed. A failed REPL
   redefinition must leave the previous working binding usable.

## First implementation round

| Trial | Evidence sought |
|---|---|
| P52. Function composition | Reusable unary composition and predicates in ordinary Kvist. Demonstrate order, single evaluation and direct use by existing consumers. |
| P53. Comparable | An independent adapter, two generic algorithms and negative cases for missing, conflicting or incompatible implementations. |
| P54. Printable | A domain printer consumed by two destinations. Verify partial writes, failures, caller ownership and generated calls. |
| P55. Static callback forwarding | Remove the redundant wrapper in the P51 expansion trial when safe. Preserve shadowing, concrete signatures and sensible errors for unsupported values. |
| P56. Integration and review | Use the capabilities together in one application, compare generated calls and behavior across builds, then decide which contracts are ready for broader use. |

Keep the trials opt-in where they depend on experimental declarations.
Use ordinary Kvist for application logic. Before promoting a name, check
existing applications for collisions, qualified access, cold and warm
packages, generated Odin, memory-tracked execution, source inspection
and the REPL. Record unsupported cases and costs in the
[implementation results](implementation-results-2026-12-25.md). Require
a design review for new public syntax, hidden allocation, changes to
ownership or changes to native equality and dispatch.

## What the trials established

**28 December 2026.** The first round justifies a small shared vocabulary.
It leaves the automatic set of collection functions unchanged. Use the
[release example](../experiments/core-foundations/releases/releases.kvist)
to check a proposed feature against a complete consumer.

| Trial | Evidence | Decision for this round |
|---|---|---|
| P52 | [Named functions](../experiments/core-foundations/README.md#p52-give-a-calculation-a-name) work directly, in eager calls and transforms, across imports and after valid and invalid REPL edits. | Keep `fun.comp`, `fun.every-pred`, `fun.some-fn` and `fun.complement` in an experimental package. Use explicit unary signatures. See P63 for local use. |
| P53 | [Comparable](../experiments/core-foundations/ordering/README.md) supports independent adoption, tied keys, generic consumers and two inputs of the same type. | Keep repeated `Self` experimental. One argument selects the adapter. Native operators keep their meaning. |
| P54 | [Printable](../experiments/core-foundations/printing/README.md) shares a printer between a fixed buffer and a stream. A failed write can consume bytes. | Keep the result and writer explicit. Existing `str` and `println` retain their current behavior. |
| P55 | [Static callback forwarding](transforms.md#forward-a-function-into-a-step) works with direct and captured unary functions and checks known fresh slices through helper calls. | Use the direct callback in standard transforms. Keep `collect.expand` qualified. |
| P56 | [Release selection](../experiments/core-foundations/README.md#p53p56-select-and-print-one-result) uses two explicit adapters for one domain type. The tracked report on an existing slice needs no context allocation. | Keep application rules and algorithms in Kvist. Retain explicit destination, progress and error information. |

## Second implementation round

The [release manifest](../experiments/core-foundations/manifest/manifest.kvist)
needs all four changes in one path. Read it alongside the first release
selector. The first selects a single version without an intermediate
collection. The second must remember previously printed versions until
the traversal ends.

| Trial | Result | Boundary |
|---|---|---|
| P57. Names | [Composition](../experiments/core-foundations/README.md#p57-one-spelling-for-composition) accepts named procedures or transform steps under an explicit `:refer [comp]`. The same package can call `mapcat` with one or two arguments. | Experimental. P57 supported `def` and `def-`. P63 adds simple local bindings. |
| P58. Multiple callbacks | A [predicate and projection](transforms.md#forward-a-function-into-a-step) can each capture locals in one call. Distinct functions with the same signature keep their identity through forwarding. | Standard. Supply all positional arguments. Captures cannot escape. The worker launch contract is separate. |
| P59. Key lifetime | [Native distinct-by](../experiments/native-keys/README.md) keeps the first item per key using fresh state for each traversal. | Experimental. Plain keys are copied, Data keys are retained. Borrowed strings, pointers and slices are rejected. Eager callers still own the key lifetime decision. |
| P60. Protocol results | The [same printer](../experiments/core-foundations/results/README.md) is available with a result record or named outputs, including the accepted byte count on failure. | Experimental value protocols with plain results and checked imported enums. P65 adds Data slots and P70 adds one plain-element slice. P75 derives a plain value from the adapter. Callback operations retain one result. |
| P61. Integration | [Stream a release manifest](../experiments/core-foundations/README.md#p61-stream-a-release-manifest) applies display policy before key selection, observes the output quota and counts complete lines alongside bytes and errors. | One native map lives for the traversal. The destination and page storage remain caller-owned. |
| P62. Generic callbacks | A [single identity function](../experiments/core-foundations/README.md#p62-use-a-generic-function-as-a-step) replaces the domain-specific key helper. Direct calls and transform steps share one managed specialization. | Standard inference from a concrete item for unconstrained `$T -> T` on plain values or Data. Native `distinct-by` remains experimental. Ordinary function composition still needs concrete signatures. |

**Decision.** Keep `comp` available by explicit import for the trial.
The common spelling makes a reusable rule shorter. A reader still needs
to distinguish nested calls from step order. Keep examples of both next
to each other, including a chain where every operand is a symbol.
No new automatic core names or runtime dispatch are required.

## Third implementation round

The [inbox example](../experiments/core-foundations/inbox/inbox.kvist)
shows the tradeoff between collecting and streaming. A summary collects
the visible priorities once so that two projections can use them.
A quota query only visits the envelopes it needs. Both operations call
the same protocol adapter and discard an independently owned history.

| Trial | What works | Where to stop |
|---|---|---|
| P63. [Local composition](../experiments/core-foundations/local/README.md) | A simple `let` can name a closed composition for direct use, static parameters, eager calls and steps. The REPL sees retained definitions. | Operands are still named package procedures. Use a typed `fn` for general captures or P69 for scalar arguments. |
| P64. [Function helpers](../experiments/core-foundations/combinators/README.md) | `juxt` returns scalar slots in source order. `partial` fixes leading literals and leaves one input. `constantly` ignores one evaluated input. | Package-level bindings require numeric or boolean literals. P69 extends local bindings. |
| P65. [Protocol returns](../experiments/core-foundations/results/README.md#p65-carry-a-reference-in-each-data-slot) | Each Data slot in a multi-result value operation survives or is released independently. Tests cover success, discard, failed `try` and early exit. | Use `try` or explicit forwarding for managed results. A lone named Data result and managed aggregates still need separate lifetime proofs. See P70 for a native slice. |
| P66. [Expansion](../experiments/core-foundations/expansion/README.md) | Known collection results let eager `mapcat` use the same step as a streaming consumer. Standard transforms now clean up temporary string descriptor slices made with the default allocator. | Selectors and overloads still use the borrowed wrapper. The owner of the string bytes must remain live. |
| P67. [Generic callbacks](../experiments/core-foundations/combinators/main.kvist) | The same `identity` and constant functions work in eager calls and steps on plain or Data items. A concrete procedure signature follows from the item type. | Unconstrained unary inputs with the same type as the result or a fixed scalar result. No inference of ownership for native views. |
| P68. [Inbox](../experiments/core-foundations/inbox-tests/main.kvist) | Visible revisions yield six priorities and two urgent items. Both outputs and the quota query are tested on an empty input. | Combining the rules adds no new public syntax or automatic name. |

### P69. Save a scalar in a local function

The [runtime trial](../experiments/core-foundations/runtime/README.md)
adds one case to the existing experimental library. Create the rule
where its configuration becomes available.

```clojure
(let [keep? (partial below? (next-limit))
      points (constantly (* weight 2))
      rule (comp (filter keep?) (map points))]
  (println (transduce rule + 0 xs)
           (transduce (comp rule (take 1)) + 0 xs)))
```

`next-limit` runs once, followed by the multiplication. This holds
for two consumers, an empty input and an unused function. Both
consumers use the saved values. A new iteration of an enclosing
`loop` creates fresh bindings. A call to `points` evaluates its
argument even though it always returns the same score.

Use a simple untyped `let` binding and a known numeric or boolean
value. The rule may be called directly or passed to a non-escaping
callback. A saved transform can use that callback. Returning a captured
function, storing it as a procedure value or saving a native view
remains outside this trial. See the [measurements and diagnostics](implementation-results-2026-12-25.md#p69-local-scalar-captures).

### P70–P72. What crosses a function boundary?

**P70. Who owns the result?** An adapter can return one native slice
in a tuple. The [reader](../experiments/core-foundations/native-results/README.md)
has two implementations of this contract.

```clojure
(defprotocol Readable
  (read [x: $Self] -> [items: []int ok: bool]))

(defn take-result [x: (Readable $T)] -> [xs: []int ok: bool]
  (let [items (try (read x))]
    (return items true)))
```

When the reader allocates with `make`, the caller receives the buffer
on success and `try` releases it on failure. When the reader returns a
field borrowed from its input, the original owner keeps it alive on
both paths. The receiver type selects the implementation at compile
time. An implementation that can do either at runtime is rejected.
Independent `Data` results in the same tuple keep their usual rules.

**P71. Which declaration wins?** The [original trial](../experiments/core-foundations/automatic-identity/README.md)
used a temporary library. Its checks now run on the shipped `identity`. An existing local function,
explicit import or retained REPL definition takes precedence. In the
same file, `(identity x)` can name a function while `(identity.reserve dir request)`
uses a package alias. Two existing Ro Agent Ops modules emitted identical
Odin with the trial enabled and disabled.

**P72. What does the callback require?** The [aggregation example](../experiments/core-foundations/callbacks/README.md)
passes a function through `sum-by` and `total` into a `map` step.
A concrete item type lets the compiler specialize a generic function,
resolve a selector or choose a unique overload. The same declaration
checks apply to eager calls and transform steps. A signature query
without an item still needs a concrete function. A local capture can
cross these calls only if it stays within its original scope.

See the [measurements](implementation-results-2026-12-25.md#p70p72-function-boundaries)
for the memory, package and interactive checks.

### P73. Two capabilities on one type

The [combined example](../experiments/core-foundations/combined/README.md)
asks `Comparable` to select a value and `Printable` to write it.
A single generic function works for versions and releases with different
ordering policies. The signature states the comparison requirement.
The printing requirement surfaces when the compiler specializes
the body. P74 makes this requirement visible to the application
author through diagnostics and call inspection.

### P74–P78. Follow the types through a call

**P74. Where did the requirement come from?** The [call inspector](tooling.md#inspect-individual-calls)
shows the concrete methods reached from a generic call. Missing value
operations can now identify both the application call and the library
expression. This works when a requirement follows a parameter directly
and when it only appears after a helper's result is known.

**P75. What type does an empty table contain?** The [lookup trial](../experiments/core-foundations/lookup/README.md)
lets an adapter supply one plain value type in a named result tuple.

```clojure
(defprotocol Lookup
  (lookup [xs: $Self key: int] -> [value: (result Self) ok: bool]))

(defn get-or [xs: (Lookup $C $V) key: int fallback: V] -> V
  (let [[v ok] (lookup xs key)]
    (if ok v fallback)))
```

A dense counter returns an `int`. Inventory returns a `Product`. A
fallback, a callback and a forwarded `try` must all agree with the
selected value type, including for empty input. Bind `$V` when the
signature mentions `V`. Bare names can also refer to Odin types, so
an unbound name may otherwise reach Odin's type checker.

The [Vev attribute example](../experiments/core-foundations/lookup/README.md#borrowed-text-in-an-associated-slot)
shows how the compiler proves the source of an associated `string`,
including the case where the receiver selects the type and another
argument supplies the bytes.

**P76. How long can a reader keep its buffer?** The [line reader](../experiments/core-foundations/reader-consumer/README.md)
consumes each prefix before the next pull. It needs one slice and
the number of valid bytes. An adapter can fill caller storage or
allocate per read. Returning the same allocation in two result
positions could cause two releases. Keep the single-slice rule for
protocol results and procedures that forward one.

**P77. Which type needs which capability?** The [entry report](../experiments/core-foundations/lookup-output/README.md)
uses `Lookup` on the source and `Printable` on its associated value.
A missing key leaves the output buffer untouched. A successful lookup
can still produce a short write. The same source can serve consumers
that never need a printer.

**P78. Can a library supply the default?** The [membership trial](../experiments/core-foundations/membership/README.md)
implements `contains?` in ordinary Kvist using the status from `lookup`.
A known dense receiver uses a bounds check instead. The library groups
the two with `overload`. An independent third receiver automatically
gets the generic behavior by implementing `Lookup`. This covers a
library choosing its own special cases. Letting an external adapter
override the library's choice remains a separate design question.

These trials require `KVIST_EXPERIMENTAL_EXTENSIONS`. See the
[implementation evidence](implementation-results-2026-12-25.md#p74p78-from-lookup-to-a-concrete-consumer)
for concrete call paths, edit tests and allocation counts.

### P79–P82. Choose the smallest useful contract

**P79. One source, two keys.** A [stock table](../experiments/core-foundations/lookup-keys/README.md)
supports both an index and a SKU. The two methods have different
key types and agree on the associated value. `resolve` uses both.
`get-or` takes a static method argument, so one implementation
covers both lookups. The caller supplies the key type. No second
associated type is needed for this example.

**P80. Ownership on a miss.** A [cache](../experiments/core-foundations/lookup-ownership/README.md)
can return the current revision, headers and bytes even if the caller
asked for an older revision. Keep the revision generic and plain. Give
the other slots explicit `Data` and `[]byte` types. The selected adapter
determines whether the bytes are a view or a fresh allocation. Account
for partial results on both sides of `try`. A borrowed view stays
borrowed through a local alias, a branch or a subslice.

**P81. Read the interface.** [Declaration inspection](tooling.md#protocol-requirements)
shows which variable needs a protocol and where the requirement
comes from. In P73 both comparison and printing apply to `T`. In
P77 lookup applies to `C` and printing applies to `V`. The
[combined example](../experiments/core-foundations/requirements/README.md)
follows `V` through the selected method's result. Keep this information
available before a library has a concrete caller. Use `lifetimes --calls`
to inspect the implementations chosen at a call site.

**P82. Two sources with one method each.** A [ranking and price list](../experiments/core-foundations/lookup-methods/README.md)
have different receivers, key types and value types. Their common
algorithm needs a function returning a value and a presence flag.
The fallback already determines the value type. In this case a
static function parameter expresses the whole contract. A function
written without knowledge of either protocol accepts both methods
and ordinary Kvist procedures. This is a useful default for library
authors. Reach for a protocol when the library needs to select
methods itself or refer to an associated type.

User-defined protocols and passing lookup methods as static arguments
still require `KVIST_EXPERIMENTAL_EXTENSIONS`. These trials add no
syntax or automatic names. See the [implementation results](implementation-results-2026-12-25.md#p79p82-keys-ownership-and-generic-interfaces)
for verification and limits.

### Which names belong in core?

[`identity`](packages.md#identity) is now automatic. Its entire implementation
is an ordinary generic Kvist function. A direct slice call preserves a
view. A directly forwarded fresh native buffer still needs an owner.
The [application check](implementation-results-2026-12-25.md#local-rules-and-result-ownership)
found two uses of `identity` as an import alias. Both coexist with an
explicitly referred function. P71 also verifies automatic
resolution in those modules. The separate P71 switch is retired.
Ordinary unary callbacks now work in eager `map` and saved steps
for plain values and Data. The compiler follows unchanged generic
arguments when tracing a borrowed view or an owned dynamic array
of plain values. A matching signature alone cannot establish this.

Keep `comp` and `mapcat` available by explicit import for now. The
two directions of composition and the two destination types of expansion
are useful. Their behavior must also agree when the input is generic
or comes from a local binding. Keep `juxt`, `partial` and `constantly`
in the trial library. Scalar capture is useful on its own. Adding a
runtime function representation would require a separate decision.
At P82 the standard set still had 29 automatic collection operations.
The later [Ro comparison](../experiments/core-foundations/index-search/README.md)
qualified `find-index` as the thirtieth. The implementation uses only
reduction and an ordinary unary predicate. The [backup check](../experiments/core-foundations/first-success/README.md)
adds `some` as the thirty-first. It accepts the same two-result callback
as native `keep` and stops on the first success. The explicit presence
flag preserves a successful `false`, zero or Data `nil`.

### Next evidence to collect

The [consolidation plan](consolidation-2026-12-29.md#work-in-priority-order)
takes precedence after P82. Use these trials to answer concrete library
questions as they arise.

1. **Forward a selected method.** Pass a lookup operation through
   two ordinary Kvist libraries. Compare selecting it at the outer
   call with forwarding the parameter to an inner helper. Check a
   local function of the same name, an adapter edit and a missing
   implementation. Make the chosen path visible to tooling.
2. **Separate absence from failure.** Try a reader with an error
   status alongside a missing key. Keep lookup, decoding and writer
   failures distinguishable. Exercise `try` on partial results and
   identify when a generic error type would actually help.
3. **Conditional behavior.** Format a wrapper when its element has
   a printer. Compare an explicit formatter argument with a generic
   implementation that uses the element's printer. Check a missing
   printer, an ambiguous import and a cycle before deciding whether
   conditional protocol adoption needs language support.

New automatic names, escaping environments and changes to native equality
each require a separate decision.
