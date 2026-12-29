# A first public contract for static protocols

**Opt-in candidate, 29 December 2026.** A dedicated build now enforces the
subset below. The standard compiler can index these declarations but
rejects them during compilation.
The [language reference](language.md) describes the ordinary compiler.
The [consolidation plan](consolidation-2026-12-29.md) explains the review.

Start with one question. Can a library choose the later of two releases
without knowing how a version is represented? The model should also work
in programs that never import the ordering library.

## Try the candidate

```sh
export KVIST_ROOT="$PWD/src/kvist"
odin build src/cli/kvist -define:KVIST_EXPERIMENTAL_PROTOCOLS=true -out:./kvist-protocols
./kvist-protocols run experiments/protocol-candidate/app/main.kvist
```

This enables the standard collection library, `defprotocol` and named
adapters from `kvist:protocols`. The wider `KVIST_EXPERIMENTAL_EXTENSIONS`
build includes these capabilities and takes precedence if both switches
are set. It also allows operations outside this review.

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

## Where to draw the boundary

| Include in the first review | Keep separate |
|---|---|
| One named method, a plain Kvist struct passed by value as the first argument and a fixed scalar result | Associated types, multiple requirements, callback protocols and owned or borrowed method results |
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
the repository root. It builds three CLIs with Odin. To reuse binaries,
pass `--standard-compiler PATH`, `--candidate-compiler PATH` and
`--compiler PATH` for the ordinary, candidate and wider builds respectively.

```sh
python3 experiments/protocol-candidate/verify.py
```

All three CLIs must show the declared signatures through `doc` and `lookup`.
`xref` must locate the method. `references` must separate the two bindings
and omit the declaration. The ordinary CLI must still reject compilation.
Inspect the two sides of the call independently with the candidate.

```sh
./kvist-protocols requirements experiments/core-foundations/ordering/ops/ops.kvist
./kvist-protocols lifetimes experiments/protocol-candidate/app/main.kvist --calls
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

### What the candidate excludes

The [negative tests](../tests/compiler_protocol_candidate_test.odin) check
method signatures, receiver storage, inferred constraints, passing a method
as a value and attempts to register an adapter through internal forms.
A generic caller forwarding a requirement must declare it too. A local
binding that shadows a method still has its original meaning.

```sh
odin test tests -define:KVIST_EXPERIMENTAL_PROTOCOLS=true -define:ODIN_TEST_THREADS=1 \
  -define:ODIN_TEST_NAMES=tests.protocol_candidate_admits_explicit_value_calls,tests.protocol_candidate_rejects_wider_contracts
```

The integration check compiles an inline adapter in the wider build and
requires the candidate to reject it using the same cache. It also checks
the standard gate again after successful compilations. Before changing
the default, review whether the single explicit constraint and
application-wide selection are sufficient for public libraries. The
ordering and queue examples exercise both choices independently.
