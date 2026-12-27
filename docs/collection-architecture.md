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

## Progress on 27 December

The first implementation meets the [Interval test](#the-test-that-drives-this-work).
The [results and regressions](implementation-results-2026-12-25.md#collection-abstractions)
include generated code, ownership checks and a callback forwarding issue.

| Area | Verified | Still open |
|---|---|---|
| A. Static foundation | Built-in operations select explicitly installed implementations. Removing an adapter on a warm build removes that capability. | Public declarations remain experimental. Check new capabilities separately. |
| B. Reduction | A single reduction can feed all three terminal consumers. Quotas work before, between and after nested expansions. | Share more validation and cleanup facts with direct loops. Ordinary `for` still needs an iterator. |
| C. Library steps | [Two Kvist packages](../experiments/library-transducers/README.md) implement selection, stopping and grouping. Two buffers finish in order. | Automate composition. Specify what buffered values may borrow and how to retain managed elements. |
| D. Common library | [22 core operations](packages.md#core-collections), including three positional queries. | Evaluate eager selection and grouping with explicit result ownership. |
| E and F | Direct callbacks preserve identity across wrappers. Managed named results and generic collection returns have new lifetime regressions. | Escaping closures and shared compiler queries remain separate work. |

The next design test is to express the two-buffer example with less
manual wiring, keeping the same pulls, stop behavior and cleanup. Compare
it with the built-in pipeline before choosing a public spelling.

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

Prototype three steps in Kvist. Filter exercises selection, take exercises
state and stopping, and partition-all exercises buffering and completion.
Prove that a separate package can add a step without adding its name to
the Odin emitter. Keep today's direct code generation as a comparison.
Review syntax and the lifetime of buffered values before adoption.

## D. Grow the common library

Keep the automatically available API in `kvist:core`. Implement algorithms
in [Kvist](../src/kvist/coll/algorithms.kvist) and retain qualified helpers
that specify representation, borrowing or mutation. The baseline has
[19 automatic collection operations](packages.md#core-collections).
Aim for 50–70 coherent operations if their contracts justify them.
Count useful algorithms per abstraction and test extension by another
package. A list of exported names alone cannot establish generality.

| Family | Candidates and decisions |
|---|---|
| Queries | first, second and last return a value and a presence flag. Decide how peek, some, min-key and max-key report absence. |
| Selection | take, drop, take-while, drop-while and take-nth must distinguish borrowed slices from collected results. |
| Composition | mapcat, flatten, distinct-by, dedupe, concat, interleave and interpose need element lifetime and ordering rules. |
| Grouping | partition, partition-all, partition-by, split-at and split-with need rules for partial groups and sharing. |
| Reduction and ordering | reduce-kv, reductions, sort, sort-by and reverse should expose one-pass and storage requirements. |
| Lookup and updates | zipmap, get-in, assoc-in, update-in, select-keys, merge and merge-with need clear mutation and ownership semantics. |
| Functions and sources | identity, constantly, complement, partial, comp, juxt, fnil, predicates, range, repeat, repeatedly and iterate need explicit capture and demand rules. |

## E. Function composition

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
