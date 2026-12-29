# A first public contract for static protocols

**Release proposal, 29 December 2026.** Keep user declarations and adapters
behind `KVIST_EXPERIMENTAL_EXTENSIONS` while we review this boundary.
The [language reference](language.md) describes the ordinary compiler.
The [consolidation plan](consolidation-2026-12-29.md) explains the review.

Start with one question. Can a library choose the later of two releases
without knowing how a version is represented? The model should also work
in programs that never import the ordering library.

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

- The application selects one implementation per protocol and concrete
  receiver for the whole program. An adapter in the entry package also
  works. Loading the same package through a [dependency](../experiments/protocol-candidate/bridge/bridge.kvist)
  alone leaves its adapter inactive. Removing the direct import must point
  to the receiver in `ops.later` and identify the adapter to import.
- Two visible registrations are an error. The diagnostic must name both
  source locations in a stable order. Changing import order cannot choose
  a winner.
- `(compare a 17)` must point at `17` and report `expected Version, got int`.
  A missing or mismatched implementation must fail in Kvist before Odin runs.
- The generic call specializes to a concrete procedure. It and the direct
  call invoke the same comparator. The local function parameter retains
  ordinary Kvist call semantics.

## Where to draw the boundary

| Include in the first review | Keep separate |
|---|---|
| One named method, a concrete struct receiver by value and a fixed scalar result | Associated types, multiple requirements, callback protocols and owned or borrowed method results |
| `defprotocol`, one explicit constraint and ordinary qualified or referred calls | Inferred public constraints, protocol methods as static arguments and overload selection |
| `extend-type` with a named, typed procedure, including a private one | Inline method bodies, grouped adoptions and `:source` iterators |
| One application-wide choice per pair, made at compile time | Runtime dispatch and per-call adapter selection |

Use an ordinary function argument when the caller already knows which
operation to supply. The [two-source lookup](../experiments/core-foundations/lookup-methods/README.md)
illustrates this choice. Keep the lower-level `experimental-operation`,
`experimental-protocol` and `experimental-extend-protocol` forms internal.
The [Kvist macro](../src/kvist/protocols/protocols.kvist) can continue to
use them. Existing core collection operations retain their own contracts.

## How to check a change

Run the [focused check](../experiments/protocol-candidate/verify.py) from
the repository root. It builds both CLIs with Odin. To reuse existing
binaries, pass `--compiler PATH` for the extensions build and
`--standard-compiler PATH` for the ordinary build.

```sh
python3 experiments/protocol-candidate/verify.py
```

Both CLIs must show the declared signatures through `doc` and `lookup`.
`xref` must locate the method. `references` must separate the two bindings
and omit the declaration. The ordinary CLI must still reject compilation.
With an extensions build named `kvist-ext`, inspect the two sides of the
call independently.

```sh
kvist-ext requirements experiments/core-foundations/ordering/ops/ops.kvist
kvist-ext lifetimes experiments/protocol-candidate/app/main.kvist --calls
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

**Release blocker.** The current switch also admits facilities outside
this proposal. Before enabling the candidate, enforce its boundary in the
ordinary compiler, test the excluded forms as negative cases, and update
the standard-build expectations here. A passing extensions build alone
leaves that decision open.
