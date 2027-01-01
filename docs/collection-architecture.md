# Programming against collection abstractions

Agreed direction, 27 December 2026. This plan continues
[M2, M3, M5 and M6](implementation-plan.md#milestones-and-dependencies)
and the [shared transform representation](design-review-2026-12-25.md#16-give-transforms-a-shared-representation).
Use [packages](packages.md#core-collections) and [transforms](transforms.md)
for the current language contract. The sections below describe goals and
acceptance criteria. New public syntax needs a design review.

**Use reduction to traverse a collection and transducers to compose work
on its elements.** A library author should be able to provide one traversal,
write an independent transformation and choose a result builder. Application
code should get direct native calls, predictable cleanup and a single pass
when requested. Keep ordinary eager calls eager. No implicit lazy sequences,
runtime protocol registry or mandatory boxing.

## Progress through 1 January 2027

The first implementation meets the [Interval test](#the-test-that-drives-this-work).
The [results and regressions](implementation-results-2026-12-25.md#collection-abstractions)
include generated code, ownership checks and a callback forwarding issue.

| Area | Verified | Still open |
|---|---|---|
| A. Static foundation | Built-in operations select explicitly installed implementations. Removing an adapter on a warm build removes that capability. | [Named reduction, size and index adapters](protocols.md#collection-contracts) now work in standard Kvist. Check new capabilities separately. |
| B. Reduction | All three consumers share source selection, transform parsing and direct loop generation. | Ordinary `for` still needs an iterator. Callbacks sharing an intermediate type can obscure which input supplied a value. |
| C. Library steps | [Named library rules](../experiments/open-transforms/README.md) accept typed configuration and support checked completion on arrays, reduction-only sources and iterators. | The [second decoder](../experiments/framed-stream/README.md) works. Keep the implementation interface private while evaluating simpler library definitions. |
| D. Common library | [31 core operations](packages.md#core-collections), including sampling and adjacent values. | [Owned grouping](../experiments/owned-groups/README.md) still relies on a private producer contract. |
| E and F | Direct callbacks preserve identity across wrappers. Managed named results and generic collection returns have new lifetime regressions. | Escaping closures and shared compiler queries remain separate work. |

The [indexed traversal](protocols.md#traversing-an-indexed-source) and
[exactly-one query](packages.md#selecting-exactly-one-item) compose through
`Reducible`. A type author opts in to index order once. A consumer can
then distinguish a single reading from an ambiguous result after at most
two offers. Both operations live in the installed Kvist library.

## Where a collection capability belongs

A source that can stop after each item can implement
[`coll.Reducible`](protocols.md#collection-contracts) once. The
[Groups and Children example](../experiments/mapcat-reducible/rows)
provides only `reduce-step`. The [same saved transform](../experiments/mapcat-reducible/main.kvist)
runs over those sources with `into`, `arr.into!` and `transduce`.
The test checks the offered items as well as the result. An extra pull
after the quota would fail even if the returned values looked right.

The compiler keeps three decisions separate.

1. [Call syntax](../src/odin/kvist/transform_consumers.odin) identifies
   the source, transform, destination or initial accumulator, and reducer.
   Threading, type inference and lifetime analysis use these same positions.
   A parameter with a local binding keeps its ordinary call semantics.
2. [Traversal](../src/odin/kvist/emit_transform_iterators.odin) selects
   an iterator, a native collection or the installed reduction member.
   A direct loop and a reduction callback can implement the same pipeline.
   A library step can require the callback even for native input.
3. [Argument use](../src/odin/kvist/call_storage.odin) and
   [result dependencies](../src/odin/kvist/experimental_reduction_borrows.odin)
   answer different questions. A function may read a temporary array and
   return a fresh array of strings. Releasing the temporary slots is safe
   only if the bytes those strings reference are still live.

For each protocol receiver with item type `T` and a `[dynamic]T`
result, the borrow check follows the receiver and any other `T` or
`[dynamic]T` argument by parameter position. It uses the declaration even
when the receiver comes first. The signature alone cannot authorize a
delete. For example, a seed contributes its existing entries even when
`(take 0)` prevents every pull from the new source.

### How a call affects storage

The [badge example](../experiments/collection-contracts/effects/README.md)
uses the same [analysis of writes](../src/odin/kvist/storage_effects.odin)
twice. A helper numbers badges without replacing the text they borrow.
A reducer passes a map pointer to another helper and returns the original
pointer. The first proof allows `mapcat` to release temporary batches.
The second lets the caller own a completed tally.

The compiler selects a parameter using the actual argument position or
keyword. It checks every use of that parameter, including writes through
a pointer to a record inside an array. Each recursive query tracks the
procedure and parameter together. A cycle cannot prove a write safe.
Overloads use the types in scope at the call, including loop indices.

[Forwarding](../src/odin/kvist/storage_forwarding.odin) preserves the
caller's argument position. A possible release prevents a second cleanup.
Only a proven release discharges the obligation. The [result path visitor](../src/odin/kvist/emit_result_text.odin)
also checks aliases before it authorizes cleanup at a new destination.

### From a declaration to a borrow check

The [collection contract](../src/odin/kvist/collection_contracts.odin)
reads the linked protocol, formal parameters and returns before generic
specialization. Parameter names and type variable names can change.
The [selection example](../experiments/collection-contracts/selection/main.kvist)
combines a tariff from one receiver with readings from another. The result
of `price` selects the overload of `add-charge`, which updates the bill.

The compiler connects callback inputs by declared type variable. Each
receiver starts a separate search, even when both inputs specialize to
`string`. The analysis follows an input through a callback only if the
callback can return a view of it. A callback that copies its input breaks
that dependency. A store into longer-lived state is checked at the step
where it occurs, even if a later callback discards the value.

A shared intermediate variable can have several producers and consumers.
The analysis follows each callback input and result separately per receiver. It conservatively keeps
all possible sources when the signature does not distinguish them.

| Declaration relationship | Possible source of returned storage |
|---|---|
| The receiver supplies `T` and the procedure returns `T` in a single or named result | Each slot declared as `T` can carry that receiver’s item. A separate status value has its own lifetime. |
| A callback accepts `T` and returns `U` or `[U, bool]` | The first callback result. Reading the item only to compute a flag does not retain it. |
| A callback returns `[K, V]` and a later step accepts both | Either result can carry the input. Follow the selected argument even if both specialize to the same concrete type. |
| A step takes `A` and one or more projected inputs and returns `A` | The original seed, even on empty input, and any item the callback keeps. A history may keep earlier accumulators. |
| An array or map contains groups of `T` | Each copied descriptor can still point at the receiver's storage. |

A [map update](../src/odin/kvist/emit_projected_stores.odin) can keep
a key or a value even if its own result is just a stop flag. Match
each formal map component to the callback result before specialization.
An accumulator can introduce its type on the input for the previous
value. Follow the flow from the projected item through the selected
update result. Observing an item in the stop predicate alone introduces
no dependency on its bytes.

[Direct writes](../src/odin/kvist/emit_direct_stores.odin) use the same
indexed destination and result analysis. A direct helper can forward
several possible inputs through a selected callback. Its parameter mask
covers up to 64 formal slots. The report names one source per map
component, preferring a source with scheduled cleanup. The
[regressions](../tests/compiler_projected_keys_test.odin) cover local
tables, returns through wrappers and writes through caller pointers.
A possible borrow never authorizes cleanup.

The same facts inform checks for scratch storage, deferred owners and
[rejected projections](ownership.md#rejected-native-results). The
compiler adapts each callback argument at most once, even if several
receivers feed it. Cleanup requires proof that the callback owns the buffer
and the consumer ignores rejected values. Transferring an accumulator
still requires a unique direct step and proof that it returns the same
pointer. A change to an imported body
invalidates callers that used it as evidence.

New source types belong in adapters. A new transformation should first
use a [library rule](../experiments/open-transforms/README.md). Changes to
the compiler still need evidence for new control flow, such as a checked
early exit, or for a new way to transfer storage. Test those changes with
an unrelated user function, a shadowed name and a rejected borrow.

## Reusable transforms

The [binding trial](../experiments/transform-bindings/README.md) now
runs on the standard compiler. Prefer a name when it expresses one
domain rule that several consumers share. Keep a one-off composition
inline. The [transform guide](transforms.md#name-a-rule-once) covers both.

```clojure
(def paid-totals (comp (filter paid?) (map order-total)))
(def first-three (comp paid-totals (take 3)))

(transduce paid-totals + 0 orders)
(into [dynamic]int first-three orders)
```

### Binding and execution

An untyped `def` or `def-` can name a static composition, a single
step or another transform. A simple `let` can use runtime configuration.
In `(let [top (comp paid-totals (take (quota)))] ...)` the call to
`quota` runs once when execution reaches the binding. Each use starts
from that value with a fresh counter. A typed callback captures the
values it sees there, including pointer values and managed Data.
Source traversal starts only when a consumer runs.

Existing `(deftransform top (take (quota)))` still evaluates the call
at each use. Preserve that contract. Global `def` limits currently
require numeric literals or named numeric constants. Do not silently
move an effect into a loop or repeat it at every consumer.

[Global resolution](../src/odin/kvist/transform_bindings.odin) runs
after package linking. [Lexical lowering](../src/odin/kvist/local_transforms.odin)
makes captures ordinary bindings before flow and lifetime analysis.
Consumers share the existing typed step checks and generate their own
state. A name cannot escape as a runtime value. No lazy sequence or
runtime protocol table is involved.

## Elements retained across a step

The [composition experiment](../experiments/library-transducers/README.md)
can wire independent steps, complete two buffers and unwind on failure.
An integer is copied by value. A [managed buffer](../experiments/library-transducers/batch/managed.kvist)
retains each Data item until delivery or cleanup. A sink saving the item
past delivery needs its own reference. A [scratch source](../experiments/library-transducers/scratch.kvist)
overwrites every record when its callback returns. The example copies
the fields into an owned row while the borrowed slice remains valid.
These are explicit library choices. The compiler cannot yet infer a safe
retention policy for every borrowed element.

## Library steps across package boundaries

A [Kvist composer](../experiments/library-transducers/README.md) can now
export the procedures it generates. It supports two buffers, failure and
multiple emissions. The author still chooses a typed sink when generating
the procedure. A [second experiment](../experiments/open-transforms/README.md)
leaves that choice to the consumer. Its narrower interface uses four
ordinary functions per step. The compiler specializes their calls at the
point of use. The library chooses how to buffer and emit each group.

```clojure
(def report (comp (filter paid?) (map order-total) (partition-all 2) (map sum)))

(into [dynamic]int report orders)
(transduce report + 0 orders)
(transduce (comp report (take 1)) + 0 orders)
```

The [billing package](../experiments/open-transforms/billing/billing.kvist)
imports the grouping step from another package. Only this step needs the
experimental bridge. [Configuration](../experiments/open-transforms/config.md) can be a
plain value such as a pair of thresholds. Each use gets fresh state. The
step description and the checked consumer interface remain private.

## Groups and completion

**Standard library.** A saved transform can feed
[`batch.transduce!`](transforms.md#sending-transformed-items-in-batches)
through an ordinary typed reducer. The writer borrows caller-supplied
storage. The caller validates the input and decides whether to finish.
A resumable [run reader](protocols.md#resuming-at-a-change-of-key)
preserves a pending key across reductions. These operations require no
extension flag. The following experiments cover the more general case
of a library step in the middle of a pipeline.


**A temporary group needs a clear end to its lifetime.** A [runtime
window](../experiments/open-transforms/views.md) owns one buffer per run.
The next step must immediately read the slice into a plain value using
a named projection. The [allocation comparison](../experiments/open-transforms/README.md#choosing-a-group-representation)
measures one allocation with this approach and 17 with eight retained
Data groups. A fixed block can instead travel by value. Keep these
choices explicit until the result type communicates who owns each group.

**Completion can emit several values.** A [Kvist library](../experiments/open-transforms/stream/stream.kvist)
now supplies `interpose` and `reverse-blocks`. Feed and finish can invoke a
statically selected downstream callback. A downstream stop cancels every
further offer from that stage. A producer can seal its own input while
letting later stages complete. Cleanup runs in reverse order.

**Failure must survive selection.** The [checked batch trial](../experiments/open-transforms/failure.md)
shows how `drop` can swallow an error carried as an ordinary item.
Passing a typed error outside the item stream solves this problem while
preserving `try` at the call site. A checked reduction can sum readings
or compute a summary from the same rule. The experiment rejects
unchecked consumers of fallible steps.

**The source argument chooses execution.** In the standard compiler,
`(take n xs)` produces an owned result immediately. `(take n)` describes
a step. [The same distinction](packages.md#prefixes-and-suffixes) applies
to `drop`, `take-nth`, `take-while` and `drop-while`. Keep `arr` views available for
borrowed results. A named rule carries no traversal or shared mutable state.

## A shared contract for consumers

The same [sampling rule](../experiments/open-transforms/combined.kvist)
runs on a slice, a push-only interval and an iterator with disposal.
It decodes runs, samples ticks and projects borrowed pairs. The first
downstream stop or error decides which offers survive. An ordinary stop
can leave later stages to finish. An error cancels all remaining offers.
Each opened stage closes once, then the iterator releases its storage.

The [checked library](../experiments/open-transforms/checked/collect.kvist)
chooses what survives failure. A new result can discard its partially
filled buffer. An existing destination keeps its committed prefix.
These consumers currently work with concrete item and error types.
A [separate grouping trial](../experiments/owned-groups/README.md)
uses nested native arrays to keep groups after the source is gone.

## Ownership across library boundaries

**A destination can reject an offer.** The [writer](../experiments/open-transforms/writer.md)
accepts a byte or a retained Data page. A failed write calls `reduced`.
The pipeline releases a rejected page and leaves accepted pages in the
caller's care. A separate [command-line program](../experiments/open-transforms/telemetry.md)
uses one generic delivery function with a slice or a stream, two independent
producer error types and real I/O failures. The application chooses how
to combine them into a receipt. The compiler selects direct calls.

**The producer knows how to destroy its result.** Two values of type
`[dynamic][dynamic]T` can have different ownership. The private trial
associates a destructor with a producer and follows it through wrappers.
A caller may let the compiler release an owned group, transfer the entire
result, or project an independent value. A change of destructor affects
the caller even when the wrapper's source and signature are unchanged.
[`kvist lifetimes`](../experiments/owned-groups/README.md#inspect-the-cleanup)
reports the selected destructor and its definition for each result.

**Decision for core, 28 December 2026.** Keep the 29 existing operations
automatic. Keep grouping qualified while the choice of representation
affects what the caller may retain.

| Need | Operation | Lifetime |
|---|---|---|
| Look at an existing array in groups | `arr.partition-all` | Slices borrow the input. |
| Keep groups of Data | `data.partition-all` | Managed vectors retain their contents. |
| Reduce a temporary group immediately | Experimental `batch.windows` | One buffer per run, immediate projection or reduction. |
| Keep independent native rows | Experimental `g.partition-all` | Each row owns its storage. References inside native elements still follow Odin semantics. |

The last option still trusts the package to own all of the inner buffers.
An explicit library choice also keeps that cost visible. No release
commitment has been made for the experimental descriptors.

## Review the library contract

**Decision, 28 December 2026.** Keep the application interface small.
Use a named rule, choose a consumer and let the library define the
algorithm. Keep the experimental machinery for declaring library steps,
checked reducers and nested cleanup private. The two streaming programs
now show why completion, cancellation and resource cleanup are separate
requirements. They give us no reason to expose a new keyword for each.

```clojure
(let [windows (batch.windows width)]
  (transduce windows add-weight 0 xs))
```

The [same calculation](../experiments/owned-groups/compare.kvist) can
use independent rows, project each window or fold it directly. A direct
fold reads every row from one reusable buffer. An eager result can survive
the next input. The choice affects both lifetime and cost, so these calls
stay qualified. The source only needs to support reduction.

A [second parser](../experiments/framed-stream/README.md) lends a
variable-length payload to a writer. The decoder knows when the record
is complete. The writer knows how to retry a partial write. The
application counts completed records and accepted bytes separately.
All three policies are ordinary Kvist. The compiler checks the hand-off
and generates the direct loop. Native callbacks still have to honor the
synchronous write contract.

**Standard compiler.** A reducer can unpack plain results and perform
an effect before `reduced`. A qualified enum variant can supply a branch
type. [Call inspection](tooling.md#inspect-individual-calls) identifies a
selected implementation or a group left to Odin. It shares its answer
about borrowed arguments with the ownership audit. The package cache
tracks the checked function bodies that can change that answer.

## Grow the common library

The [first comparison](../experiments/core-expansion/README.md) covers
eager expansion and distinct keys. Standard Kvist can already compare
`arr.mapcat` with a named transform on borrowed segments. Data supports
both operations as eager calls and steps. An experimental library can
use `Reducible` alone on an interval without indexing, counting or
iteration. Eager expansion uses the existing transform. Native key
selection uses a Kvist reduction and an Odin map.

**P55.** A [typed static parameter](transforms.md#forward-a-function-into-a-step)
can enter a unary transform directly. The wrapper now uses `(mapcat f)`.
Follow borrowed results through forwarded parameters and reject known
allocations at the caller. The direct allocating step still owns and
cleans up its buffer.

**P57–P62.** The [library trial](core-foundations.md#second-implementation-round)
now exercises the three earlier gaps together.

1. [Static calls](transforms.md#forward-a-function-into-a-step) can take
   several nonescaping callbacks with independent or shared captures.
   A specialization carries their parameter positions and forwards
   their compile-time identities even when signatures match.
2. [Explicitly imported names](../experiments/core-foundations/README.md#p57-one-spelling-for-composition)
   distinguish a unary `mapcat` step from the eager two-argument
   wrapper. `comp` resolves named procedures and transform references.
   An existing local function can keep its ordinary meaning.
3. [Native distinct-by](../experiments/native-keys/README.md) tests
   early termination, fresh state per consumer, first occurrence order,
   structural Data equality and snapshots of temporary windows. Borrowed
   native keys remain the eager caller's responsibility.

**P63–P68.** The [inbox](core-foundations.md#third-implementation-round)
uses a single expansion callback with both collectors. If the library
knows the callback's collection result, it can construct an `into`
expression with the appropriate destination. A local composition can
also serve as a static callback. Generic functions with a known input
and scalar or same-type result now work in eager and streaming uses.
In [P69](core-foundations.md#p69-save-a-scalar-in-a-local-function),
a local `partial` or `constantly` evaluates its scalar arguments before
any consumer runs. Each consumer receives the saved values through
the same non-escaping callback path as a typed `fn`.
[P70–P72](core-foundations.md#p70p72-what-crosses-a-function-boundary)
carry the selected adapter's slice lifetime through generic calls and
use the item type to resolve a forwarded unary function. Both choices
are static. The [core name review](core-foundations.md#which-names-belong-in-core)
now includes [`identity`](packages.md#identity) as an ordinary function in standard Kvist.

[P74–P78](core-foundations.md#p74p78-follow-the-types-through-a-call)
extend the same model beyond traversal. A lookup tells the compiler
the value type before any data is read. A consumer can then choose
a printer for that value. A generic membership check only needs
the presence flag. Prefer ordinary generic functions for derived
operations when the library controls their specializations.

[P79–P82](core-foundations.md#p79p82-choose-the-smallest-useful-contract)
distinguish a protocol parameter from a function parameter. Require
the protocol when a library uses several of its operations or needs
an associated value type. If an algorithm only calls a supplied
function and the arguments already determine its signature, it can
accept a protocol method and an ordinary function in the same slot.
The [lookup policy](../experiments/core-foundations/lookup-methods/README.md)
has no dependency on the protocols behind either operation.

Decide each operation separately. Keep a qualified spelling wherever
the result would conceal a lifetime or representation choice. Revisit
public library definitions after the comparison with ordinary functions.

## The test that drives this work

At revision `2ec779c3` an experimental `Interval` adapter with only
`coll.Reducible` can supply 1, 2 and 3 without storing them. Let `over-one?`
select values above 1 and `twice` multiply by 2.

```clojure
(->> xs (filter over-one?) (map twice) (reduce + 0))
(transduce (comp (filter over-one?) (map twice)) + 0 xs)
(into [dynamic]int (comp (filter over-one?) (map twice)) xs)
```

The first call returned 10. The second reported
`transduce expects slice, array, or map source, got Interval`. The third
rejected the same source. Adding a cursor with `defiter` and
`coll.reducible-from` made the second call return 10. A handwritten
`reduce` with a combined callback also returned 10 on both Interval and
a native slice. The missing capability belongs to the consumers.

The target results are 10, 10 and [4, 6]. Only the first version should
build intermediate collections. A source that pushes items into a reducer
need never provide random access, a count, a cursor or replay. A `for`
loop may continue to require an iterator.

## A. A small static foundation

Keep [Counted, Indexed and Reducible](../src/kvist/coll/coll.kvist)
independent. Access combines count and indexing. A consumer declares only
what it uses. An application explicitly selects adapter packages. Verify
that changing import order cannot change the selected implementation and
that an indirect import cannot install a default. Retain the existing
`defprotocol`, `extend-type` and `reducible-from` spellings. Keep public
protocol declarations opt-in until imported types, owned results, generic
forwarding, missing and conflicting implementations, cache invalidation,
editor queries and live redefinition agree.

Evaluate Lookup, Associative, key/value reduction, iteration and result
construction separately. Require at least two useful consumers and a
clear ownership contract before adding a common protocol. Check equality
and hashing together. Native aliases and immutable Data have distinct
update semantics. Do not infer a deep copy to make them look alike.

## B. One reduction contract for transforms

Start with the Interval example. Keep the direct loop for native inputs
and registered iterators. For a reduction-only source, compose the steps
into the callback and use the same statically selected `reduce-step` as
ordinary reduction. A successful step returns the new accumulator and a
stop flag. The source must observe the flag before obtaining another item.

1. Cover map, filter and their composition with `transduce` and transformed
   `into`. Include empty inputs, type changes, captured locals, source and
   initializer effects, and existing bare and qualified calls.
2. Carry per-run state for indexed operations, drop and take. Zero demand
   must never request an item. Preserve the documented opening and disposal
   rules of iterator sources. Propagate `reduced` through every inner loop.
3. Keep input and output types, bounds, state, stop conditions, lexical
   captures, nested expansion and cleanup in one checked description.
   Share it across `transduce`, `into`, `arr.into!` and transformed `for`
   where their control flow permits. Cover `take` on both sides of `mapcat`.
4. Check that every exit releases temporaries exactly once. Compare direct
   and composed loops for callback order, source pulls, disposal, allocation
   and generated code. Report unsupported cases at the source expression.

## C. Library-defined transducers

Use [Clojure's reduction model](https://clojure.org/reference/transducers)
as a guide. Distinguish initialization, feeding zero or more outputs per
input, completion and resource cleanup. Completion may emit a final
partial group. Cleanup must also run after failure. A downstream stop
must prevent further emissions. State belongs to one use of a pipeline.

The first three steps live in Kvist. Filter exercises selection, take exercises
state and stopping, and partition-all exercises buffering and completion.
A separate package adds a step without registering it in the Odin emitter. Keep today's direct code generation as a comparison.
Review syntax and the lifetime of buffered values before adoption.

## D. Grow the common library

Keep the automatically available API in `kvist:core`. Implement algorithms
in [Kvist](../src/kvist/coll/algorithms.kvist) and retain qualified helpers
that specify representation, borrowing or mutation. The current library has
[31 automatic collection operations](packages.md#core-collections).
Aim for 50–70 coherent operations if their contracts justify them.
Count useful algorithms per abstraction and test extension by another
package. A list of exported names alone cannot establish generality.

| Family | Candidates and decisions |
|---|---|
| Queries | first, second and last return a value and a presence flag. find-index returns a position or -1. some returns a projected value and a presence flag. The [shared ranking rule](../experiments/collection-contracts/extrema/README.md) uses the same presence flag for min-by and max-by. Keep peek open. |
| Selection | take, take-nth, drop, take-while and drop-while work as eager calls or steps. |
| Composition | dedupe and interpose work eagerly. Review the mapcat and distinct-by trials before considering flatten, concat and interleave. |
| Grouping | Use [bounded writes](packages.md#writing-bounded-batches) for a fixed buffer. [Resumable runs](protocols.md#resuming-at-a-change-of-key) keep one key across calls. [Count by key](packages.md#counting-by-a-key) combines nonadjacent items. Materialized partitions still need sharing and cleanup rules. |
| Reduction and ordering | [reductions](packages.md#a-final-value-a-history-or-an-effect) keeps one result per item plus the seed. run! needs no output collection. Keep traversal and storage costs visible for sort, sort-by and reverse. |
| Lookup and updates | zipmap, get-in, assoc-in, update-in, select-keys, merge and merge-with need clear mutation and ownership semantics. |
| Functions and sources | `identity` ships. The remaining candidates constantly, complement, partial, comp, juxt, fnil, predicates, range, repeat, repeatedly and iterate need explicit capture and demand rules. |

## E. Function composition

The [core foundations plan](core-foundations.md#functions) connects this
work with values, output, resources and general protocol requirements.

Preserve allocation-free local callbacks. Test a returned scalar capture,
then an owned buffer, and reject an expired borrow. Compare generated code
with handwritten closures before choosing a stored environment ABI.
Exercise partial application, composition and multiple projections as
library operations. Preserve explicit signatures.

## F. Shared compiler facts and release evidence

Resolve bindings, calls, types and result ownership once for each supported
family. Share the facts with diagnostics, the editor, the REPL and the
cleanup verifier. Continue the borrow checks, explicit clone design, typed
macro and comptime trials, [Odin compatibility](odin-compatibility.md) and
[application measurements](implementation-plan.md#measuring-agent-assisted-changes).
Keep the [remaining language work](implementation-plan.md#m8--deliver-individual-language-features)
visible, including native constructor patterns, sequence patterns and
checked numeric decoding.

A release candidate needs positive and negative compiler tests, generated
Odin inspection, memory-tracked execution, clean and warm package builds,
live sessions and external application checks. Record limits and measured
results with each increment. Keep implementation history compact on the
local review branch.
