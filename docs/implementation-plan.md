# Kvist implementation plan

**Design direction agreed 27 December 2026.** The
[design principles](design-principles.md) guide language and library
decisions. The [language reference](language.md) describes the standard
compiler. The [design review](design-review-2026-12-25.md) records the
original findings and [implementation results](implementation-results-2026-12-25.md)
record the experiments. The original planning baseline was `0142e82e`.

[Library trial](#a-kvist-library-across-builds-editors-and-the-repl) ·
[Milestones](#milestones-and-dependencies) · [First changes](#first-changes) ·
[Architecture](#shared-compiler-architecture) · [Experiments](#experiments-and-language-work) ·
[Odin](#odin-compatibility) · [Verification](#verification-and-release) ·
[Coverage](#coverage-of-the-design-review)

## Current priorities

The [1 January review](review-2027-01-01.md#work-in-priority-order)
prioritizes shared binding and call resolution, storage effects across
helpers, consistent editor queries and macro name lookup. The
[first integration](review-2027-01-01.md#first-integration) records the
implemented subset and remaining limits.
[Programming against abstractions](abstractions-plan.md) tracks the
library and application checks with Vev and Ro. The
[release candidate plan](release-candidate-plan.md) records the nine
preceding rounds, application evidence and integration baseline.

The [29 December review](consolidation-2026-12-29.md) recorded the order
after P82. Consolidate the language and ship proven library functions
first. Share call and ownership decisions alongside this work. The
milestones below retain the original acceptance criteria and history.

The [first consolidation round](consolidation-2026-12-29.md#first-consolidation-round)
ships [`identity`](packages.md#identity), preserves native array ownership
through exact generic returns and audits [array growth](ownership.md#views-across-array-growth).
See the [56 findings](findings-status.md), [switch inventory](experiment-status.md)
and [static protocols](protocols.md) for decisions and evidence.
The [second round](consolidation-2026-12-29.md#second-consolidation-round)
isolates the smallest protocol interface, shares a proof for generic
returns and covers package identity and cleanup in Vev. It also compares
[integer boundaries](../experiments/data-integer-ranges/README.md) and
[installed composition](../experiments/core-foundations/installed-composition/README.md).
The [third round](consolidation-2026-12-29.md#third-consolidation-round)
ships [static protocols](protocols.md) and [composed functions](packages.md#composing-functions).
It also records the target and argument of direct generic returns during
lowering. The [fourth round](consolidation-2026-12-29.md#fourth-consolidation-round)
covers direct multiple returns and adds [native map helpers](packages.md#selecting-keys-and-updating-values).
The [fifth round](consolidation-2026-12-29.md#fifth-consolidation-round)
follows named results through branches and imported procedures. It also
compares integer policies, typed pattern schemas and Vev's suite selector.
The [sixth round](consolidation-2026-12-29.md#sixth-consolidation-round)
ships checked integers, follows generic and protocol results and
tests a reusable projection in Ro Next.
See [next priorities](consolidation-2026-12-29.md#priorities-after-the-sixth-round)
for the next call family, library checks and remaining design questions.

## Core beyond collections

The [core foundations plan](core-foundations.md) records the agreed
direction for functions, values, collections, resources and representation.
[P52–P56](core-foundations.md#first-implementation-round) test general
function composition, comparison, output and static callback forwarding.
[P57–P62](core-foundations.md#second-implementation-round) put these
operations together in a [streaming report](implementation-results-2026-12-25.md#composition-and-callbacks).
Standard positional calls now support several callbacks that capture
local values. The other new library contracts remain explicit experiments.
[P63–P68](core-foundations.md#third-implementation-round) use local
rules, generic functions and managed protocol results in an inbox.
[P69](core-foundations.md#p69-save-a-scalar-in-a-local-function) makes
the threshold and score configurable at runtime.
[P70–P72](core-foundations.md#p70p72-what-crosses-a-function-boundary)
track native protocol results, test automatic `identity` in isolation
and forward unary functions through another library procedure.
[P73](core-foundations.md#p73-two-capabilities-on-one-type) tests two
independent requirements on the same generic type.
[P74–P78](core-foundations.md#p74p78-follow-the-types-through-a-call)
trace those calls, derive a lookup value from its adapter, process
borrowed and owned reader buffers, select a printer for an associated
value and compare a generic library default with a concrete overload.
[P79–P82](core-foundations.md#p79p82-choose-the-smallest-useful-contract)
check independent keys, explicit ownership on a miss and requirements
before specialization. A static function parameter lets unrelated
protocols share the same algorithm.
The [protocol questions](core-foundations.md#what-the-protocol-mechanism-still-needs)
also cover associated types, combined requirements, defaults, conditional
implementations and inspection. Public names remain individual decisions.
The [first results](implementation-results-2026-12-25.md#core-foundations)
and [next work](core-foundations.md#next-evidence-to-collect) separate the
standard callback change from the experimental library contracts.

## Collection abstractions

The [collection architecture plan](collection-architecture.md) connects
the original M6/P5 reduction-only source test with the common transform
representation, open library steps, generic core operations, closures
and shared compiler facts. [P24 and P25](#m6--validate-generic-collections-with-map)
establish the traversal contract and test library-defined steps.
P26 adds [reusable transforms](collection-architecture.md#reusable-transforms)
and P27 composes independent library steps. P28 tests managed groups and scratch
storage. P29–P31 [cross package boundaries](collection-architecture.md#library-steps-across-package-boundaries)
and let the consumer choose the result of a named library rule. P32–P35
cover [selection, group lifetimes, completion and failure](collection-architecture.md#groups-and-completion).
P36–P40 exercise [a shared contract for consumers](collection-architecture.md#a-shared-contract-for-consumers).
P41–P45 verify [ownership across library boundaries](collection-architecture.md#ownership-across-library-boundaries)
with fallible writers and independent groups. P46–P50 [review the library
contract](collection-architecture.md#review-the-library-contract) against
a second binary stream, direct folds and call-site inspection. P51
[compares eager operations with transforms](collection-architecture.md#grow-the-common-library).
P55 removes the callback wrapper for supported unary signatures. P57
and P59 exercise name resolution and native key lifetimes. Review both
against real consumers before proposing automatic names.

## A Kvist library across builds, editors and the REPL

**27 December 2026.** The [typed encoder](../experiments/typed-macros/README.md)
and the [strict record codec](../experiments/derivation/records/README.md)
now work with the typed macro flag alone. A library can expose
`(json.defencoder encode-user User)` to a file or a live session.
A client of that file can call the generated function. The
[change fixtures](../benchmarks/agent_changes/README.md) exercise the
same workflow from the command line.

1. **Discovery.** Packages, source queries and the REPL share the
   rule for identifying the destination argument. The source tools
   follow aliases and references across files without executing the
   generator. Asking for references at the declaration used to find
   only the declaration itself. It now finds both example clients.
2. **Edits.** The REPL retains imported requests and checks that an
   edit cannot silently rename a retained function. Regenerated bodies
   bypass stale native adapters even when the signature is unchanged.
   The import cache preserves the original declarations used by typed
   macros. An edit to a helper used in a cached expansion invalidates
   dependent code.
3. **Reuse.** The strict decoder selects direct or translated decoding
   in a Kvist helper. Both generations of the library share the same
   child validation, conversion and error handling. Tests compare them
   with the same inputs and check the typed version against handwritten
   readers. The compiler has no record-specific rule.

**Next decision.** Keep typed macros opt-in and prefer them for new
experiments. Direct generators now accept types created in the same file
in either order. The [edit and session measurement](../experiments/typed-macros/README.md#measuring-an-edit-and-an-interactive-session)
tracks the cost of the declaration snapshot. Keep `derive` and
`build-call` as controls while testing a package-level target-width
requirement. It must survive imported constants, cache hits and REPL
edits, including the edit that removes the requirement. Keep conditional
destinations and computed names outside discovery.

## Measuring agent-assisted changes

The [first pilot and runner](../benchmarks/agent_changes/README.md)
cover the following changes. Keep the starting revision, task description,
acceptance tests and allowed tools fixed for each controlled run.

| Task | What to verify |
| --- | --- |
| Add a minimum amount to the [invoice total](../examples/collections/paid-total.kvist) | Empty input, unpaid rows, boundary equality and one traversal without intermediate collections |
| Add a field to a record used by an imported encoder | Correct keys, discoverable callers, source locations, REPL replacement and clean versus warm results |
| Repair a function that returns a view into temporary storage | The returned value survives cleanup and the owner is clear |
| Convert retry delays in one batch | Both bounds, duplicates, order, empty input and release of a partial result on a later invalid value |

Record the model, tokenizer, toolchain, target, build flags, cache state
and context supplied. Run more than one attempt. Keep failed attempts
in the results. Use equivalent, idiomatic starting programs and the same
observable behavior for a Rust comparison. Separate existing library
support from work the agent had to implement.

- **Correctness and safety.** Report first-pass and eventual success,
  regressions and invalid programs accepted. Classify each failure as a
  compile error, warning, runtime check, test finding or manual obligation.
  Passing tests alone cannot establish a memory-safety guarantee.
- **Cost of a verified change.** Report input and output tokens, including
  tool responses and repair attempts, with cached input identified. Count
  each token once. Include elapsed time, calls and files touched. Report
  total tokens across attempts divided by successful changes alongside
  the success rate. If none succeed, report the failure and total cost.
- **Human review.** Ask a reviewer without the agent transcript to explain
  the change, ownership and main costs, and to make a follow-up edit.
  Record mistakes, time and required context.
- **Native behavior.** Measure runtime, allocations and peak memory on the
  same inputs with comparable release settings. Report build and edit
  latency separately. Inspect the generated loop where relevant.

Use the first runs to find avoidable context and weak diagnostics. Keep
correctness, human review and native costs visible even when a change
saves tokens. Four small invoice submissions exposed a misleading
transform diagnostic. This is enough to justify the diagnostic fix.
The [retry pilot](../benchmarks/agent_changes/README.md#retry-pilot-on-27-december-2026)
had four successful first edits. One used an early `nil` that previously
caused four conservative warnings.
The [session runner](../benchmarks/agent_changes/README.md#measuring-complete-sessions)
now accepts per-attempt counters and replayable submissions. Synthetic
accounting tests establish no relative cost or safety claim. A controlled
run still needs actual usage records and independent human review.

## Milestones and dependencies

Each row has a testable outcome. Dependencies apply to the supported
implementation. Small experiments can run earlier to challenge the design.
The IDs are local to this plan and imply no calendar commitment.

| ID | Requires | Deliverable | Exit evidence |
|---|---|---|---|
| M0 | Reviewed revision | Reproducible compiler and runtime baseline | Clean and warm results, failure fixtures, toolchain identities |
| M1 | M0 | Independently releasable correctness fixes | Executable regressions for names, iteration, caching and resource cleanup |
| O | M0 | Odin compatibility matrix and promotion recommendation | Same revision tested with each toolchain, rollback verified |
| M2 | M0 and overload fixtures | Resolved bindings, calls and result facts for a narrow subset | Overloaded map passes type and memory checks in both declaration orders |
| M3 | M2, corresponding M1 fixes | Shared ownership and control-flow decisions | Cleanup verified at each exit, no silent loss of a known obligation |
| M4 | M1 cache and naming fixes, M2 declaration identities | Hygienic expansion and library-driven derivation | External Kvist macro generates working code for a caller-defined type |
| M5 | M2, M3 call contracts, M4 package identities | Open extension with static dispatch | Add a type through a separate adapter without editing existing libraries |
| M6 | M5, M1 transform semantics | Generic collection operations | Qualified and generic calls agree on results, effects, cost and ownership |
| M7 | M2, M4 dependency tracking, M3 for owned results | Ordinary Kvist functions during compilation | Same helper runs at build time and runtime with equivalent results |
| M8 | M2 for coverage, M3 for control flow and captures | Independent language increments | Per-feature acceptance cases below |
| M9 | Relevant earlier milestone | Measured library, editor and build improvements | Benefit demonstrated on a named workload or user task |

**Two independent design questions matter early.** Can the compiler select
a callable across package boundaries and retain its ownership facts? Can a
Kvist library inspect a type without depending on the emitter? M6 records
the protocol syntax decision. M7 covers compile-time execution.
M5 can start with hand-written adapters. M7 is not a prerequisite for M5.

## First changes

### M0 — Freeze the comparison

1. Record the exact compiler source revision, platform, Odin binary and root,
   LLVM version, build flags, dependency revisions and cache settings. Use
   disposable source copies and a short private temporary root per run.
2. Build the CLI from that revision. Run the [verification commands](#verification-and-release)
   and save elapsed times, peak memory where available, generated Odin,
   warnings, stdout and exit status for the small reproductions.
3. Repeat the mixed Kvist/Odin directory test with a clean temporary root
   and the CLI in its expected package layout. The previous run had 1,026
   passes and one interrupted child. The isolated pass does not establish
   a fully green baseline.
4. Preserve each observed failure as a runnable fixture. Pair a failing test
   with its repair before integration. Record known failures explicitly
   during comparison. Never count a timeout, missing dependency or retry as
   a clean pass.
5. Extend the generated tests with two invariants. Renaming a local while
   preserving scope cannot change output. A composed transform must match
   a reference loop on values, side effects, pulls and cleanup. Save failing
   seeds and reduce each divergence to a deterministic case. Run the same
   programs with a warm cache and a new cache.

### M1 — Repair behavior in small, reversible changes

Use the [numbered programs](design-review-2026-12-25.md#reproductions-and-observations)
as test inputs. Each row can land with its own tests and documentation.
Protect externally visible behavior first. Keep long-term internal changes
separate so a small fix can be released on its own.

| Order | Change and first code to inspect | Required observation |
|---|---|---|
| 1 | Names, findings 1, 2, 5. [Name mapping](../src/odin/kvist/reader.odin#L905), [generated names](../src/odin/kvist/emit_transforms.odin) | `kvist-item` prints `42 1`, `øk` returns 3. Distinct source names produce `1 2` or a diagnostic at both declarations, never `2 2`. Preserve ordinary public Odin symbols. Cover reserved `map`. |
| 2 | Early exit, findings 3 and 6. [Transform loops](../src/odin/kvist/emit_transforms.odin) and [statement emission](../src/odin/kvist/emit_statements.odin) | Reduction returns 1, transformed break prints only 1. For the proposed strict pull rule the three callbacks run 0, 1 and 1 times. Test nested user loops, downstream rejection, zero quota, iterator pulls and exactly one disposal. |
| 3 | Build dependencies, finding 4. [Macro file reads](../src/odin/kvist/macro_eval_builtins.odin#L486), [fingerprints](../src/cli/kvist/fingerprint_cache.odin), [package artifacts](../src/odin/kvist/package_artifacts.odin) | After a template change, cold/warm/fresh outputs are `hello`, `world!`, `world!`. Test same-length edits, deletion, imported macros and a changed dependency set. Explain invalidation and correct the `read-file` guide. |
| 4 | [Range cleanup](design-review-2026-12-25.md#follow-up-evidence-for-the-cleanup-contract) and overload leak | Reproduce the 64-byte leak with and without the second binding. Both reach zero leaks and zero bad frees with automatic cleanup. Explicit `:defer` still destroys once. Preserve the overload fixture for M2. |
| 5 | [Assertion expansion](../src/kvist/test/test.kvist#L133), finding 9 | Both message variants of `t.is` use Data equality. Check a failure as well as a pass, with each operand evaluated once. |
| 6 | Output sizing, finding 7 | For 100,000 inputs and `take 1`, capacity is bounded independently of source length. Measure bytes. Do not apply a stale bound across a later expanding step or evaluate the limit twice. |

Before changing `take`, confirm whether zero quota may initialize a source
and which effects initialization can have. In all cases distinguish opening
an iterator from calling its next operation. Preserve currently unsupported
combinations as explicit diagnostics until their cleanup and exit tests pass.

For macro inputs, persist the last expansion's resolved files per artifact.
Validate them before a graph hit, including on the fast path. Invalidate
old manifests that cannot establish their dependencies. If a read cannot be
tracked, bypass reuse for that artifact. Retest the same sequence in a
persistent REPL session.

## Shared compiler architecture

### M2 — Resolve a call once

The current [lowering pass](../src/odin/kvist/lower.odin) largely forwards
declarations. [Overload return inference](../src/odin/kvist/emit_type_inference.odin#L414)
can lose information when same-arity members return different types.
First capture binding and call facts beside the current forms. Convert
one family at a time. Keep readable Odin as the output.

| Boundary | Information produced once | Consumers |
|---|---|---|
| Source expansion | Original span, expansion parent, definition and use context, files read | Diagnostics, hygiene, cache |
| Binding resolution | Package and scope identity, binding ID, source spelling, emitted name | References, captures, generated names |
| Type and call resolution | Structural type ID, selected declaration, substitutions, ordered results and failure convention | Contextual typing, protocols, ownership, REPL |
| Ownership and flow | Per-result ownership, borrowed places, mutation effects, logical exits and cleanup actions | Odin emission, lifetime inspection, verification |
| Code generation | Odin expressions, specialization symbols and source maps | Native build, debugging and error mapping |

Start with locals, parameters, calls, slices, dynamic arrays, Data and named
types. Keep source spellings for diagnostics. Treat unknown Odin types as
opaque and continue forwarding ordinary interop that needs no extra proof.
When correctness requires a missing fact, report it at the Kvist call site.
Avoid guessing a type from overload order. Keep IDs local to the compilation.
Persistent cache keys use stable qualified identities and dependency content.

**First experiment.** Recreate the [overloaded map experiment](design-review-2026-12-25.md#open-extension-with-static-dispatch)
with a generic slice wrapper and a `Data` wrapper. Call each wrapper directly
and through the same overload, in both member orders. Use an integer increment
and a Data callback producing `{:n x}` over three elements. Test annotated
and unannotated bindings, nested `count`, a named callback and a capturing
callback. Isolate failure to resolve the result from failure to release it.

Use the following core of the reproducer with `kvist:arr`, `kvist:data`
and `kvist:test` imported as `arr`, `data` and `t`. Calling the overload
directly isolates dispatch from the reserved spelling `map`.

```clojure
(defn map-slice [f: (fn [x: $T] -> $U) xs: []T] -> [dynamic]U
  (arr.map f xs))
(defn map-data [f: (fn [x: Data] -> Data) xs: Data] -> Data
  (data.map f xs))
(def map-items (overload map-slice map-data))
(defn wrap [x: Data] -> Data {:n x})

(t.deftest overload-cleanup
  (let [values: Data [1 2 3]
        result (map-items wrap values)]
    (t.is (= (data.count result) 3))))
```

First compare `map-items` with `map-data` using `data.count`. Then replace
it with unqualified `count` to exercise contextual type propagation.

**Planning check, 25 December.** The isolated example above was run with
the review CLI and `--track-memory --ownership-audit`. The direct
`map-data` control passed. The `map-items` variant leaked 768 bytes in
eight allocations with zero bad frees. The reduced test reproduces the
failure without a native array call or a macro named `map`.

**Accept** when the native result is `[2, 3, 4]`, the Data result contains
three correct maps, both counts are 3, and tracked execution has zero leaks
and bad frees. The earlier Data case leaked eight allocations totalling
768 bytes. Compare generated cleanup against direct calls. A type annotation
or a wrapper must not be required to hide an unresolved result.

**Migration rule.** Compare old and new decisions on existing valid programs
before switching a family. Compare in-memory source, [package compilation](../src/odin/kvist/compiler.odin#L754),
eval and REPL paths. Share the selected declaration with the ownership
pass. Retire the old inference path for a family once covered. If resolution
disagrees with Odin, minimize the case and narrow the supported subset before
adding more syntax. Never silently select a different implementation.

### M3 — Make cleanup a checked contract

**27 December 2026.** [Local storage](ownership.md#views-into-local-arrays)
now participates in borrow analysis even when it has no destructor.
Definite escapes through a slice or an alias produce a default warning.
Conditional paths are available under `--ownership-audit`. The
[repair fixture](../benchmarks/agent_changes/borrow/solution.kvist)
makes the copy and the caller's cleanup explicit. The analysis now
follows direct slice fields through named records, copies, swaps and
replacements. Check nested records and store-through-pointer cases
separately. Classify false positives in application builds before
deciding which proven escapes should become errors.

Feed resolved calls into the existing [ownership lowering](../src/odin/kvist/ownership_ir_lowering.odin)
and [flow analysis](../src/odin/kvist/ownership_ir.odin). Keep the independent
cleanup verifier. One recognizably owned result must be destroyed once,
transferred once or produce a visible unresolved-obligation diagnostic.
Start by collecting diagnostics on existing consumers before choosing
which uncertain cases block a build.

- Distinguish value copies, borrowed views and storage owners. Reassignment,
  branch joins, early returns, break, continue and loop back edges must
  preserve obligations for each result and owned field.
- Model growth, replacement and deletion separately. A later use of a
  potentially invalidated slice produces an audit finding. A refreshed
  view and an unused stale view stay quiet. Include definite destruction as
  a positive control. Check foreign contracts against exact signatures.
- Replace arbitrary recursion cutoffs incrementally with memoized queries,
  cycle detection and conservative fixed points. Test wrappers on both
  sides of current cutoffs and borrowing base cases.
- Give transformed loops logical exit targets and shared step facts for
  cardinality, pulls, captures and cleanup. Compare `for`, `into`,
  `arr.into!` and `transduce` with a reference model. Repeat that comparison
  when extending the supported operations after nested `mapcat`.

**Accept** when agreement holds between the verified plan and runtime
tracking on success, failure, aliasing and transfer cases. Include the
[existing ownership suites](testing.md) and show the local reasoning in
`kvist lifetimes`. Preserve native descriptor copies, explicit allocators
and ordinary pointer access. No inferred deep copies or general native
reference counting.

## Experiments and language work

### M4 — Let a library generate code from declarations

**27 December 2026.** The [typed macro experiment](../experiments/typed-macros/README.md)
supports `(json.defencoder encode-user User)`, private library helpers
and caller-side type resolution. A direct substitution in a public
`defn` template supplies the name for downstream imports, editor
navigation and REPL replacement, including imports made at the prompt.
A symbol inspection alone creates no declaration.

A missing `Type` argument on a direct function generator can now
resolve against a type produced by ordinary expansion in the same file.
The import test repeats this with a cached package and a changed client.
Keep cross-file visibility tied to discoverable declarations. Test
ambiguity between referred and local names separately from discovery.

**27 December 2026.** The [derivation experiment](../experiments/derivation/README.md)
passes the encoder, enum, cache and REPL checks below. The
[results](implementation-results-2026-12-25.md#derivation-and-build-time-helpers)
include a trial on Vev. The [syntax](macros.md#deriving-a-function)
requires an explicit destination and emits one named procedure per
request. The [record codec](../experiments/derivation/records/README.md)
now exercises strict decoding and nested records. A generator can
point to the offending field or variant in a second file, including
in the REPL. The independent [hygiene experiment](macro-hygiene.md)
now handles marked locals, private helpers, import aliases, re-exports
and generated bindings across nested quotes. The record codec accepts
[explicit child encoders](../experiments/derivation/records/README.md#choosing-an-encoder-for-each-field)
by native field name. [Interpolated bindings](macro-hygiene.md#interpolated-bindings)
now resolve after the generator assembles its template. Before promotion,
check macros that build entire forms with list operations or deliberately
look up caller names.

[Source expansion](../src/odin/kvist/compiler.odin#L169) currently precedes
program parsing. [Struct metadata](../src/odin/kvist/emit.odin#L325) is
available during emission. Test a read-only interface between those stages.

1. Expand ordinary declaration-producing macros. Index the resulting
   visible declarations with the existing [field parser](../src/odin/kvist/parse.odin#L989).
   Return ordered source names, type forms and spans. Preserve package
   identity through alias rewriting.
2. Run explicitly requested derivations against that snapshot. Pass the
   resulting source forms through ordinary parsing and ownership checks.
   For the first experiment reject requests depending cyclically on their
   own output and show the dependency chain.
3. From a separate package, generate `user-to-data` for a caller's `User`.
   Put a different `User` in the library. Change a field, rebuild with warm
   caches and redefine in the REPL. Verify keys, order, ownership and source
   locations against a handwritten function.
4. Exercise a second use, such as deriving enum labels, before freezing the
   interface. Keep key policy and generated bodies in Kvist. A new compiler
   branch for each derived operation fails this experiment.

Test macro hygiene separately. Two expansions of `value#` must get distinct
identities. A macro's private helper and the caller's identically named
unquoted call must resolve independently. Test nested quasiquotes, splices
and intentional bindings from existing macros. Keep explicit `gensym`.
The [migration check](macro-hygiene.md#checking-an-existing-macro) found
two silent changes in valid programs. Preserve the current default until
existing users can opt into the new template rules deliberately. An
imported macro and its caller may have different migration schedules.

### M5 — Prove open extension across package boundaries

The [opt-in experiment](../experiments/static-extensions/README.md) passes
the concrete caller cases with B. [Generic forwarding](../experiments/static-extensions/README.md#forwarding-through-generic-functions)
also works across packages for unary operations on values and slice
elements. M6 builds on this with callback selection for concrete collections.
Keep [`defprotocol` and `extend-type`](../experiments/static-extensions/README.md#protocol-syntax)
as the public forms. Keep the lower-level `experimental-*` forms internal.
Associated type notation remains open.

The test is whether a separate library can add behavior to an existing
type while the operation, the type and a generic algorithm remain unchanged.
The [earlier experiment](design-review-2026-12-25.md#open-extension-with-static-dispatch)
proved static overloads with a central list. Remove that last requirement.

| Fixture package | Responsibility |
|---|---|
| identity | Declares the ID operation and a generic same-ID algorithm. Knows no domain packages. |
| model, sales, billing | Define unrelated User, Order and Invoice structs. Know no protocol. |
| Three adapter packages | Each supplies one implementation for one type. |
| app | Imports the algorithm, types and adapters. Calls it on equal and unequal pairs. |

**Experiment A.** Assemble Odin procedure groups from visible implementations.
Check whether an independently compiled generic body can see a new adapter
without creating a dependency cycle. An overload group visible only inside
the application is insufficient.

**Experiment B.** At specialization, resolve the operation against the
visible implementations and pass the selected declaration as a compile-time
parameter or emit a specialized body with a direct call. Check visibility
of private helpers, stable symbol names and duplicate code across packages.
Compare emitted size and build time with A. Try library macros for declarations
and registration on top of the smaller successful compiler interface.

**Decision (model 3).** The application explicitly imports adapters. Every
package in that program uses the same default implementation for a given
operation and concrete receiver type. A transitive import cannot install
or override a default. Reject ambiguity with both locations regardless of
import order. For a different comparison, pass a key function explicitly,
as in [the customer example](../experiments/static-extensions/README.md#one-default-per-program).
The explicit choice applies only to that call.

Record the selected implementation in the specialization key and track
visible candidates, including additions, in invalidation.

**Pass** when adding billing support changes only the new adapter and the
application imports and calls. Removing it must report a missing implementation.
Two competing adapters must fail deterministically. Repeat in reversed import
order, clean and warm builds, and REPL redefinition. Inspect generated Odin
for a direct call or a statically resolved group. No runtime registry,
protocol lookup, object wrapping or layout change is allowed. Repeat with
an owned result and an imported Odin type before calling the design general.
If neither alternative passes, keep explicit overloads and adapters while
revising specialization.

### M6 — Validate generic collections with map

The [opt-in mapping experiment](../experiments/static-extensions/README.md#generic-map)
selects overloaded callbacks and infers owned results for native arrays,
Data and a third-party Batch. The bare eager and transform forms coexist.
[Generic forwarding](../experiments/static-extensions/README.md#mapping-through-generic-functions)
also works through two packages when the outer call determines the
collection and callback. An [associated result type](../experiments/static-extensions/README.md#associated-result-types)
now lets one explicit signature cover native and Data results. The library
names the type and the selected implementation supplies its definition.
The [filter and reduce experiment](../experiments/static-extensions/README.md#generic-filter-and-reduce)
reuses the selection and specialization passes. Filtering needs only the
collection type to determine its result. Reducing returns the accumulator
type directly. [Operation declarations](../experiments/static-extensions/README.md#declaring-an-operation-in-kvist)
now express those relationships in a Kvist library. The same compiler
handles `map-indexed`, `every?` and a separately defined operation with
two named receivers and a three-argument callback. The
[protocol experiment](../experiments/static-extensions/README.md#grouping-operations-into-a-protocol)
checks completeness and a shared item type for each visible receiver.
The [small protocols experiment](../experiments/static-extensions/README.md#small-protocols-and-explicit-adoption)
also supports explicit adoption.

**Decision, 26 December 2026.** Each protocol requires explicit adoption.
An adapter that implements Access supplies `count` and `nth`. To satisfy
`(Counted $C)` it must also adopt Counted. A generic function that only
needs `count` can still call it on an unconstrained `$C`.

Keep the [protocol syntax](../experiments/static-extensions/README.md#protocol-syntax)
from the trial. Use `defprotocol` for declarations, `extend-type` for
adapters and `reducible-from` to derive a reduction from an iterator.
Write `(Protocol $C)` to bind the receiver type or `(Protocol $C $T)` to
bind the item type as well. The [standard subset](protocols.md) covers a
single explicit constraint and a named scalar method. Associated types,
multiple requirements and custom collection adapters still need
`KVIST_EXPERIMENTAL_EXTENSIONS`.

| Phase | Status and next test |
|---|---|
| P1 | Value operations accept one `$Self` in any position and optional built-in members. Explicit adapter blocks check every required member and its receiver. Callback operations still use the last argument as receiver. |
| P2 | Counted and Indexed support generic functions across two packages. Fixed arrays use their own generic members for count and nth. Compare code size across callers and examine the existing callback path's fixed-array copy separately. |
| P3 | [Reducible](../experiments/static-extensions/README.md#early-termination-through-reducible) now supports count-if, every?, some? and collect from one typed step. Tests cover managed accumulators, array results containing Data and invalid step signatures. |
| P4 | Inline reducers use `reduced` across package boundaries. The source stops before its next pull and retains the final accumulator. Predicates and mappers can capture locals through nested and forwarded callbacks. Investigate named short-circuiting reducers. |
| P5 | [Protocol sources](../experiments/static-extensions/README.md#using-a-protocol-source-in-a-transform) feed for, into, arr.into! and transduce directly through an optional defiter. Zero demand opens and closes once without pulling. P24 adds the alternative for sources without a cursor. |
| P6 | [Five derived algorithms](../experiments/static-extensions/README.md#five-algorithms-from-reducible) now work in Kvist. The [allocation comparison](implementation-results-2026-12-25.md#derived-collection-algorithms) shows the cost of growth versus reserving for every input. P21 compares five reservation policies. |
| P7 | Two explicitly adopted protocols can [share a named implementation](../experiments/static-extensions/README.md#overlapping-protocols). Both import orders give direct calls and the same diagnostics for conflicting targets. Duplicate adoption remains an error. P21 lifts the limit of one constrained parameter per procedure. |
| P8 | The [experimental standard library packages](../experiments/static-extensions/README.md#standard-library-trial) now expose the protocols and derived algorithms directly. Explicit `:refer` takes precedence over automatic core macros in both compiler modes. The [allocation check](implementation-results-2026-12-25.md#collection-packages) compares map, map-indexed and filter with arr. |
| P9 | An [external consumer](implementation-results-2026-12-25.md#collection-packages) found the installed packages and used a local adapter. CLI lookup, REPL edits, cache invalidation and transitive import isolation are covered. P21 enables core calls and retains the flag for protocol declarations. |
| P10 | The [core collection trial](../experiments/static-extensions/README.md#collections-without-imports) runs the invoice pipeline without imports. Tests cover owned intermediates, native and Data results, a custom Counted type, type syntax, explicit overrides, editor lookup, eval and cache changes. |
| P11 | The [EDN ledger](../experiments/static-extensions/ledger/README.md) runs one ageing calculation on an Open view and native customer buckets. The [application trial](implementation-results-2026-12-25.md#ledger-application) covers generated calls, input errors, memory tracking and remaining ownership questions. |
| P12 | The [ledger follow-up](implementation-results-2026-12-25.md#ledger-follow-up) covers indexed Data traversal, explicit map cleanup, caller-backed names, test assertions and literal decoding. Keep the input document alive while reading invoice names. |
| P13 | [Automatic names](implementation-results-2026-12-25.md#automatic-collection-names) now cover macro templates, local bindings, Odin keywords and managed intermediates. The [discovery measurements](../experiments/static-extensions/core-discovery.md#after-narrowing-static-dependencies) separate cold dependency scanning from the cost of compiling eager calls. |
| P14 | [Package reuse](../experiments/static-extensions/core-discovery.md#reusing-emitted-libraries-after-a-change) now spans frontend checks, native commands and split compilation. A callback edit reuses three of five packages. The [cache regressions](implementation-results-2026-12-25.md#library-reuse) cover caller specializations, defaults, decoder keys, macro names and library selection. |
| P15 | [Resolved imports](implementation-results-2026-12-25.md#reusing-resolved-imports) and expanded library declarations survive an application edit. The [measurements](../experiments/static-extensions/core-discovery.md#reusing-resolved-imports) separate validation, loading, publication and linking. Analysis still checks the current program. |
| P16 | [Native collection linking](implementation-results-2026-12-25.md#linking-native-collections) keeps the checked library available for reuse and omits unused Data code from native pipelines. The [paired measurements](../experiments/static-extensions/core-discovery.md#linking-native-collections) include cold builds, edits and exact hits. |
| P17 | The [application trial](implementation-results-2026-12-25.md#applications-with-adapters) exercises a circular conveyor and mixed Data pipelines. [Paired builds](../experiments/static-extensions/core-discovery.md#applications-with-adapters) measure signature lookup and package reuse. |
| P18 | [External consumers and selection](implementation-results-2026-12-25.md#static-collections-in-existing-applications) cover process output, protocol overloads, eager and fused calls, and ownership across return slots. [Private package edits](../experiments/static-extensions/core-discovery.md#private-package-edits) reuse imports while preserving the clean package graph and source maps. |
| P19 | [Application compatibility](implementation-results-2026-12-25.md#application-compatibility) now covers Ro, Kimen, Vev and twelve other projects. [Paired checks](../experiments/static-extensions/applications/README.md#frontend-cost) measure ownership analysis on a large source tree. Borrow checking follows individual iterator fields through forwarding calls. |
| P20 | [Collection ownership and linking](implementation-results-2026-12-25.md#collection-ownership-and-linking) covers transformed views, pointer field replacement, native result paths and single-file output. [Ro entry edits](../experiments/static-extensions/ro/README.md#replaying-entry-edits) exercise file-dependent macros and check the warm graph against clean builds. |
| P21 | [Core collections by default](implementation-results-2026-12-25.md#core-collections-by-default) ships eager calls, bounded selection buffers, native generic wrappers and stronger return checks. [Several constrained inputs](../experiments/static-extensions/README.md#independent-protocol-parameters) are available in the protocol build. |
| P22 | [Overloads across several inputs](../experiments/static-extensions/README.md#choosing-an-overload-across-several-inputs) require a unique best member across all positions. Direct and forwarded calls agree. Scalar arguments between owned receivers keep their source order. |
| P23 | [Temporary mapcat buffers](implementation-results-2026-12-25.md#p23-and-application-policies) cover early exits, aliases, captured callbacks and mixed return paths. [Iterator fields](../experiments/static-extensions/consumers/README.md#borrow-check) keep the lifetime of their source even under explicit iteration. |
| P24 | [Reduction-only transforms](implementation-results-2026-12-25.md#collection-abstractions) support `transduce`, transformed `into` and `arr.into!`. Quotas work across nested `mapcat`. Core adds `first`, `second` and `last` using the same traversal contract. |
| P25 | [Library-defined transducers](../experiments/library-transducers/README.md) demonstrate filter, take and partition-all, including failure handling and ordered completion of two buffers. Check static callback identity when forwarding across packages. |
| P26 | [Ordinary transform bindings](../experiments/transform-bindings/README.md) cover static definitions, local captures, aliases and imported names. A local limit runs once and every use gets its own state. |
| P27 | [Automatic composition](../experiments/library-transducers/README.md#compose-once-and-reuse) connects typed steps in Kvist. Preserve demand, completion and failure behavior with one or two integer buffers. The macro interface remains experimental. |
| P28 | [Managed groups and scratch input](../experiments/library-transducers/README.md#when-an-item-expires-before-the-group-is-full) exercise explicit copying, retention across two buffers and cleanup of nested local owners. |
| P29 | [Generated functions](macros.md#exporting-generated-functions) keep their invoking package and visibility across nested expansions, sibling files, protocol registrations and warm edits. |
| P30 | [Reusable recipes](../experiments/library-transducers/README.md#compose-once-and-reuse) choose different sinks for one rule. Reject [escaping scratch slices](ownership.md#scratch-storage-in-a-reduction) and preserve independent copies. |
| P31 | [Open transforms](../experiments/open-transforms/README.md) test a library step inside ordinary compositions, fresh state per consumer, early stop and completion. Compare scalar, fixed-block and Data costs. |
| P32 | [Eager selection](packages.md#prefixes-and-suffixes) adds take, drop, take-while and drop-while to core. Compare results and source reads with their one-argument transform forms. |
| P33 | [Runtime windows](../experiments/open-transforms/views.md) reuse one buffer and check immediate consumption. Reject expired views and shadowed projections. |
| P34 | [Emitting steps](../experiments/open-transforms/emissions.kvist) exercise zero or more outputs, partial final groups and both producer and consumer stops. |
| P35 | [Checked consumers](../experiments/open-transforms/failure.md#separate-errors-from-items) keep typed errors out of value filters. Compare two accumulators, early exit and cleanup through two stages. |
| P36 | [Core sampling and adjacent values](packages.md#sampling-and-adjacent-items) add eager take-nth, dedupe and interpose. A named take-nth step shares demand across consumers. |
| P37 | [Typed configuration](../experiments/open-transforms/config.md) separates a reusable rule from per-run state. Test named constants, snapshots and structs. |
| P38 | [Iterator sources](../experiments/open-transforms/iterator.md) run library rules and dispose after stage cleanup, including on failure and zero demand. |
| P39 | [Checked delivery](../experiments/open-transforms/failure.md#choosing-what-to-keep-on-failure) covers bursts, borrowed windows, owned results and committed prefixes. |
| P40 | [Owned groups](../experiments/owned-groups/README.md) exercise partial batches, retained Data and explicit nested cleanup. Keep this library experimental. |
| P41 | [Checked writers](../experiments/open-transforms/writer.md) stop at a rejected byte or Data page, including during completion. An ordinary `try` propagates a known error-only reduction. |
| P42 | [Independent errors](../experiments/open-transforms/handlers.kvist) use a static overload per error type. A handler can also receive the accepted prefix. |
| P43 | [Nested cleanup](ownership.md#nested-group-results-in-the-extension-trial) follows producer and wrapper returns, partial failure and discarded results. A change of destructor invalidates the cached caller. [Inspect the selected cleanup](../experiments/owned-groups/README.md#inspect-the-cleanup) with `kvist lifetimes`. |
| P44 | [Temporary results](../experiments/owned-groups/temporaries.kvist) preserve evaluation order and survive until their last consumer. Test conditional acquisition, Data retention and escapes. |
| P45 | [Streaming telemetry](../experiments/open-transforms/telemetry.md) uses one rule for native input and a buffered reader, with a byte writer, separate error domains and a committed byte count. |
| P46 | [Variable-length records](../experiments/framed-stream/decoder.md) use a fixed buffer. Check the same decoder on a slice, a reduction-only interval and a cursor. |
| P47 | [Synchronous delivery](../experiments/framed-stream/command.md) retries partial writes and records the accepted prefix before early termination. Verify separate decoder, reader and writer failures. |
| P48 | [Inspect calls](tooling.md#inspect-individual-calls) at their source positions. Attribute specializations, overload selection, state-backed views and cleanup to declarations. |
| P49 | [Follow borrowed storage](ownership.md#which-input-backs-a-view) through helper calls, named arguments and separate results. Recheck imported implementations when the signature stays the same. |
| P50 | [Compare eager rows and temporary windows](../experiments/owned-groups/README.md#when-can-one-buffer-replace-all-the-rows). Keep grouping qualified and the experimental machinery private. |
| P51 | [Expansion and distinct keys](../experiments/core-expansion/README.md) compare native and Data operations with transforms. Test generic slice results, a reduction-only input and warm edits to both callbacks. |
| P52 | [Named unary functions](../experiments/core-foundations/README.md#p52-give-a-calculation-a-name) share explicit signatures across direct calls, eager collections, transforms, imported packages and the REPL. |
| P53 | [Comparable](../experiments/core-foundations/ordering/README.md) selects one ordering adapter for a pair of the same type. Check ties, integer limits and missing, ambiguous and incompatible adapters. |
| P54 | [Printable](../experiments/core-foundations/printing/README.md) writes into caller-owned buffers and streams. Preserve partial progress, explicit errors and ownership. |
| P55 | [Forward static functions](transforms.md#forward-a-function-into-a-step) into unary steps. Check lexical identity, captures and slice ownership through helper chains. |
| P56 | [Select and print a release](../experiments/core-foundations/README.md#p53p56-select-and-print-one-result) using both adapters, a named predicate and a fused transform. Verify results, allocation, generated calls and live edits. |
| P57 | [Resolve functions and transforms](../experiments/core-foundations/README.md#p57-one-spelling-for-composition) across explicit referrals, local and package shadowing, cached imports and the REPL. |
| P58 | [Forward multiple captures](../experiments/core-expansion/README.md#capturing-two-local-values) through static calls. Distinguish separate bodies with the same signature. |
| P59 | [Keep native keys](../experiments/native-keys/README.md) for one traversal, rejecting borrowed descriptors and cleaning up on early exit. |
| P60 | [Compare named protocol results and records](../experiments/core-foundations/results/README.md). Retain failure progress and reject results with unproven lifetimes. |
| P61 | [Write a version manifest](../experiments/core-foundations/README.md#p61-stream-a-release-manifest) through all four features. Test byte prefixes, newline accounting and map cleanup. |
| P62 | [Infer a generic transform callback](../experiments/core-foundations/README.md#p62-use-a-generic-function-as-a-step) from its current input. Use the same `identity` for integers, versions and Data. Check managed specialization reuse. |
| P63 | [Compose local rules](../experiments/core-foundations/local/README.md) in a lexical binding with stable procedure identity. |
| P64 | [Combine projections and bind literals](../experiments/core-foundations/combinators/README.md) with `juxt`, `partial` and `constantly`. |
| P65 | [Track Data results separately](../experiments/core-foundations/results/README.md#p65-carry-a-reference-in-each-data-slot) in direct calls, generic wrappers and guarded bindings. |
| P66 | [Collect or stop inside a buffer](../experiments/core-foundations/expansion/README.md) with the same cleanup rules in both arities of `mapcat`. |
| P67 | [Check eager and streaming calls](../experiments/core-foundations/combinators/main.kvist) with generic identity, numeric and boolean callbacks. |
| P68 | [Review an inbox](../experiments/core-foundations/inbox/inbox.kvist) with both collecting and short-circuiting consumers. [Check the names](core-foundations.md#which-names-belong-in-core) against existing applications. |
| P69 | [Bind computed scalars](../experiments/core-foundations/runtime/README.md) once for local `partial` and `constantly`. Check evaluation order, reuse, discarded Data, REPL edits and rejected escapes. |
| P70 | [Prove ownership of a native slice](../experiments/core-foundations/native-results/README.md) in a named protocol result. Exercise partial outputs, `try`, aliases, generic forwarding and adapter edits. |
| P71 | [Check automatic identity](../experiments/core-foundations/automatic-identity/README.md) in the installed library. The original separate flag is retired. Compare editor lookup, REPL sessions, package aliases and unchanged applications. |
| P72 | [Forward unary functions](../experiments/core-foundations/callbacks/README.md) across a package boundary. Check generics, selectors, overloads and local captures with shared declaration checks. |
| P73 | [Combine comparison and printing](../experiments/core-foundations/combined/README.md) on one type. Compare two ordering policies, forwarding, missing adapters, duplicate adoption and import order. |
| P74 | [Trace value methods](../experiments/core-foundations/combined/README.md#p74-inspect-both-requirements) to each application call. Report both caller and library locations in the editor and CLI. |
| P75 | [Infer a lookup value](../experiments/core-foundations/lookup/README.md) from a named result. Check empty inputs, fallbacks, callbacks, `try` and adapter signature edits. |
| P76 | [Copy the first N lines](../experiments/core-foundations/reader-consumer/README.md) through fresh and reused buffers. Preserve short writes, read errors and cleanup on early exit. |
| P77 | [Print the associated value](../experiments/core-foundations/lookup-output/README.md) for versions and products. Keep missing keys separate from writer errors. |
| P78 | [Derive membership in Kvist](../experiments/core-foundations/membership/README.md) with a generic implementation and a dense fast path. Check member order and removal. |
| P79 | [Choose between index and SKU](../experiments/core-foundations/lookup-keys/README.md) using a static method argument. Check the key on empty input. |
| P80 | [Read a cache entry](../experiments/core-foundations/lookup-ownership/README.md) with a plain revision, retained Data and a borrowed or owned payload. Trace cleanup through `try`. |
| P81 | [Inspect declaration requirements](../experiments/core-foundations/requirements/README.md) for a receiver and its associated value. Compare with concrete calls in the CLI and visit evidence in Emacs. |
| P82 | [Pass a method to a plain generic function](../experiments/core-foundations/lookup-methods/README.md). Let a ranking and a price list support independent operations. |

**Decision, 26 December 2026.** Make the general collection operations part
of the automatically available `kvist:core` API before enabling protocols
by default. The [implementation results](implementation-results-2026-12-25.md#core-collections-by-default)
cover ownership, caching and the installed compiler. The implementations can stay in `kvist:coll`. Keep the
protocols and iterator helpers there and the adapter syntax in
`kvist:protocols`. Keep representation-specific operations in `kvist:arr`
and `kvist:data`. A package should need imports for implementing protocols
or choosing a specific representation, never just to call `map`.

The [external process adapter](../experiments/static-extensions/consumers/README.md)
now checks direct imports, missing registrations and restoration on a warm
cache. The [window trial](../experiments/static-extensions/core-discovery.md#editing-a-window-adapter)
covers adapter edits. Ledger and Dispatch reuse previously resolved
imports when one local package changes only private procedures.
Keep checking diagnostics and source maps against clean builds.

**Next checks after P25.** Keep public protocols opt-in. Look for application
code that needs a relationship between the types or lengths of two inputs.
The current rule treats each independently. Investigate explicit ownership
contracts for opaque callbacks and allocators before extending buffer
cleanup to `arr.mapcat`. Extend per-slot cleanup only
with evidence for every return and for the lifetime of keys stored in
native maps. Recheck the allocation policy on clustered inputs if measured
workloads justify another change.

The [M4 declaration experiment](#m4--let-a-library-generate-code-from-declarations)
now shares a typed field-name helper with [M7](#m7--execute-ordinary-kvist-at-build-time).
Keep these flags independent of the collection rollout. Continue the
[Odin matrix](#odin-compatibility) on the remaining platforms.

The [public names](packages.md#core-collections)
keep the predicate `coll.some?` qualified. A new
owned buffer can still contain borrowed elements. Keep negative lifetime
tests for those pipelines alongside the memory-tracked examples.

Keep traversal eager. A short-circuiting consumer must stop the source
itself, including for a reducer that never inspects another item.
Runtime protocol dispatch and lazy sequences are outside this design.

Keep `(map f)` in transform position and test `(map f xs)` as eager mapping.
Make the collection the dispatch argument. Infer the element type before
resolving an overloaded callback such as `render`. Derive output type and
ownership from both. Preserve `arr.map`, `data.map` and existing `:refer`
imports. Keep the opt-out build for comparison during rollout.

| Input | Reference | Check |
|---|---|---|
| Fixed array, slice, dynamic array | `arr.map` | Same native result, callback count and buffer allocations |
| Sequential Data or nil | `data.map` | Same immutable result, structural equality and reference balance |
| Unsupported static type | No candidate | Located compile error before Odin generation |
| Data containing an unsupported kind | Current Data contract | Same runtime validation as qualified Data operations |

Include empty inputs, field selectors, captured locals and callbacks whose
result type differs from the input. Compare costs to the same qualified
call. A Data kind check is inherent to Data. No extra runtime selection
between native and Data paths is allowed. Preserve the qualified filter
and reduce contracts, including the initial accumulator on empty inputs.
Review borrowed results such as `take` separately.
Automatic fusion remains optional and requires equivalent effects and lifetime.

### M7 — Execute ordinary Kvist at build time

**27 December 2026.** The [typed macro decision](design-review-2026-12-25.md#typed-macro-parameters)
now has a standalone [implementation](../experiments/typed-macros/README.md).
It preserves untyped parameters and adds `Form`, `Symbol`, `Type`,
`int`, `bool` and `string`. Direct helper calls and `comptime` use
the same checked scalar evaluator. Tests cover lookup precedence,
runtime input, call counts, skipped branches, effect rejection,
lexical shadowing, package visibility and dependency edits. The field
and application fixtures, string operations, integer guards and transitive
dependencies run with the typed flag alone. The tests distinguish core
macros from replacements even through imported aliases.

**Next.** Compare width requirements at the package boundary on the
same 32-bit and 64-bit targets. The current typed evaluator rejects a
wide intermediate even when the final result is a boolean. Keep the
portable check until the target requirement covers every output path.

**27 December 2026.** The [integer trial](../experiments/buildtime/README.md)
now compares the same ordinary function in a separate analyzer, a native
worker and an [opt-in derivation](../experiments/buildtime/README.md#computing-integers-inside-a-generator).
The [bounded evaluator](../experiments/buildtime/README.md#which-helpers-can-run)
checks every branch and executes only the selected path. It handles up to
four scalar arguments, immutable locals, predicates, checked integer
arithmetic and [cross-package calls](../experiments/buildtime/dependencies/README.md).
The [field policy](../experiments/buildtime/README.md#sharing-a-field-name-function)
and integer trials cover REPL edits and warm caches. The
[Vev trial](../experiments/static-extensions/applications/README.md#using-existing-vev-functions-during-compilation)
uses three existing transaction predicates, including one that calls
[string operations](../experiments/buildtime/README.md#working-with-strings).
[Ro and Kimen](../experiments/buildtime/applications/README.md) now use
ordinary string normalization and setting validation during compilation.
Check other pure rules against their runtime versions before expanding the
supported subset. Keep the conversion budget and error paths covered.
[Integer width checks](../experiments/buildtime/README.md#target-integer-width)
let Odin enforce the requirement when the target becomes known. Target
queries remain unavailable. Keep native execution outside the compiler.

Compare the [resident expression subset](../src/odin/kvist/semantic_expr.odin)
with a separately compiled host worker. Measure cold startup, repeated calls,
incremental edits, cleanup and diagnostics on identical inputs. Start with a
pure integer helper, then a field-name conversion shared by a runtime importer
and the M4 generator. Use one ordinary typed definition for both evaluations.

- Keep syntax objects and computed values distinct. Serialize supported
  results by value. Reject host pointers and escaping worker allocations.
- Begin with deterministic operations. Define the trust and effect policy
  before broadening native execution. Process separation alone cannot
  enforce file or network restrictions. Any allowed external read must
  participate in M1 dependency validation.
- Record host, target, compiler, transitive helper inputs and evaluation
  mode. Test a target-dependent property under cross-compilation. Resolve
  it using target semantics or reject the operation with a precise error.
- Reject cyclic stage dependencies. Test a worker failure, time limit,
  changed helper, deleted input and independent REPL session. No application
  initialization or historical interactive state may leak into the build.

**Pass** when runtime and build-time values agree, generated constants need
no runtime helper execution, and a warm build after each change agrees
with a fresh build. Decide on a single engine or hybrid only from those
results. Keep a narrow supported subset if broader execution cannot be
made predictable.

### M8 — Deliver individual language features

Each row can be reviewed separately. Add runnable positive and negative
examples, mapped diagnostics, memory tests and REPL parity before updating
the language reference. Keep explicit signatures and mutable `let` bindings.

| Feature and prerequisite | First deliverable and acceptance test |
|---|---|
| Exhaustive `case` after M2 | [Enabled by default](../experiments/exhaustive-case/README.md) for provably complete local and imported Kvist enums. Keep the final unpaired default and literal `:else`. Foreign enums and unions still require a fallback. |
| Native `match` after coverage and M3 | Review [constructor and payload patterns](../experiments/native-match/README.md) against the executable field tests before settling syntax. Check nested constraints, first match, one subject evaluation, borrowed captures and incomplete payloads. Preserve dot access and Data-only `:keys`. |
| Sequence patterns after M3 | Explore rest slices and nested patterns. Check short inputs, temporary owners and exact multiple-return arity separately. |
| `loop`, `recur` and direct tail calls after M3 | [Enabled by default](language.md#loop-and-recur). [Tracked suites and a small-stack check](../experiments/recur/README.md) cover simultaneous replacement, ownership, nested targets and a million iterations. Extend intermediate results beyond plain values only with transfer proofs. |
| `try` after M3 | [Enabled by default](language.md#propagating-failure-with-try). [Seven tracked suites](../experiments/try/README.md) cover source exits, named progress, cleanup and forwarding. Keep unknown foreign contracts and ambiguous ownership explicit. Extend block values beyond scalars only with transfer proofs. |
| `clone` after M3 | Clone owned children recursively, retain Data, preserve external pointers and copy visible slice contents. Destroy the original first. Inject partial allocation failure and reject unknown resource contracts. Decide internal self-references before supporting them. |
| Closures after M3 | First preserve value captures and allocation-free local calls. Then return a captured scalar and an owned buffer safely. Reject expired loans. Compare against [callback benchmarks](../benchmarks/closure_helpers.kvist) before choosing a stored environment ABI. Preserve ordinary `fn` and test library `partial` and composition. |
| Checked decoding | [Per-call range checks](data.md#checked-integers) preserve native casts by default. Keep validation and decoding in agreement on nested paths, signedness, missing fields and target-dependent widths. |

### M9 — Improve the library and development loop where measured

- **Data.** Establish the [consumer baseline](../benchmarks/README.md) first.
  Compare scoped builders with existing bulk operations, indexing during map
  construction and hashed distinct with linear scans. Test 31, 32 and 33
  entries, duplicates and collisions. Preserve order, ownership and abort
  cleanup. Keep persistent typed collections in independent libraries.
- **Diagnostics.** Use M2 and M3 facts for type and lifetime inspection,
  macro traces, stable CLI/editor JSON and explanations. Check a non-ASCII
  source line and the same error through the CLI and an editor overlay.
  Report estimated cost separately from measured allocations.
- **Tools.** Require idempotence and unchanged expansion for formatting,
  individually selectable lint checks, and consistent symbol identity for
  LSP navigation. Test multiline REPL recovery and execute documentation
  examples. Add a toolchain diagnostic command alongside O if useful.
- **Builds.** Measure building the CLI once per test configuration in isolated
  fixture layouts. Cache parsed/expanded forms only after dependency parity.
  Try manifests and lockfiles on one mixed project with local overrides
  and an offline rebuild. Keep single-file use working.
- **CI.** Start with automatic focused tests on changes and the full
  tracked suites at integration. Move longer generated and downstream
  comparisons to scheduled runs once repeatability and cost are known.
  Verify an intentionally failing fixture makes each new job fail.

## Odin compatibility

The [Odin comparison](odin-compatibility.md) covers four macOS
distributions, [repeated library loads](odin-compatibility.md#native-generations-on-macos)
and seven cross-compilation targets including [two i386 targets](odin-compatibility.md#32-bit-limits).
Keep the August CI pin. [LLVM 20 and 22](odin-compatibility.md#llvm-discovery-on-macos)
both work on macOS. Linux arm64 passed with a system LLVM library.
The Linux archive still lacks a shared library of its own. Native
Windows execution and Linux process handles need separate checks.

Follow the [review's compatibility checklist](design-review-2026-12-25.md#odin-10-readiness).
The versions below are the recorded baseline and proposed comparison.
No installation, promotion, scheduled job or upstream publication is part
of this document.

| Lane | Purpose | Acceptance |
|---|---|---|
| CI pin `dev-2026-08` | Reproduce the four existing workflow configurations | Record each supported platform's actual coverage and failures |
| Review build `dev-2026-09:a2fb372b7` | Reproduce local observations independently of CI | Match M0 or explain the difference |
| Candidate `dev-2026-12` | First isolated upgrade trial | Pass the same matrix and downstream checks after documented fixes |
| Upstream revision | Proposed weekly early warning and per-release trial | Record exact commit, first failing release and reduced example |

Use separate compiler roots, PATH, build outputs and caches. Verify the
Odin invoked by Kvist and subprocesses. Compare old and new tools on the
same Kvist source, then run each needed compatibility patch on both.
Test unquoting, sorting, SOA, encoding and allocator return contracts,
defines, LLVM discovery, editor protocols, reload and Darwin initialization.
Classify failures as compiler build, emitted Odin, library/API, runtime,
tooling or test assumptions. Reproduce the smallest failure with intervening
monthly versions when necessary.

**Promotion decision.** Keep the supported pin until the candidate meets
its baseline on macOS and Linux, the existing Windows subset, and the
consumer tests below. Record unsupported combinations. Update pins and
installation advice together. Prove rollback by restoring the former pin
and rebuilding in isolation. Recheck cached artifacts across the version
boundary. Repeat for 1.0 candidates and the final release. Continue testing
core and vendor libraries separately from language stability.

## Verification and release

Run these checks during implementation from a disposable checkout with the
chosen Odin first on PATH. Some scripts rebuild `./kvist`. Keep fixtures
that test automatic package discovery free of inherited `KVIST_ROOT`.
Use an isolated temporary directory and cache per compiler. The commands
below are the proposed POSIX baseline, not results of this planning pass.

```sh
set -eu
unset KVIST_ROOT
run_dir=$(mktemp -d /tmp/kvist-plan.XXXXXXXX)
export TMPDIR="$run_dir/" KVIST_CACHE_DIR="$run_dir/cache"
export KVIST_PBT_CACHE_DIR="$run_dir/pbt-cache"
odin version
odin build src/cli/kvist -o:speed -out:./kvist
./kvist root
odin test tests -define:ODIN_TEST_THREADS=4
odin test src/cli/kvist -out:./cli-tests -define:ODIN_TEST_THREADS=1
KVIST_TEST_REQUIRE_ODIN_LLVM=1 odin test src/odin/kvist_repl -define:ODIN_TEST_THREADS=1
for suite in core-collection ownership-transfer ownership-data-matrix ownership-data-api ownership-data-edge
do
  ./kvist test "examples/coverage/packages/${suite}-tests.kvist" --track-memory --ownership-audit
done
KVIST_WORKFLOW_COMPILER="$PWD/kvist" ./scripts/repl_workflow_report.sh \
  benchmarks/repl_native_packages.kvist benchmarks/repl_workflow.jsonl
```

For the standalone REPL test with the macOS archive, use the
[archive loader setting](odin-compatibility.md#llvm-discovery-on-macos).
Use the [testing guide](testing.md) for the separate PBT dependency and
[benchmark guide](../benchmarks/README.md) for Vev and HTML checkout paths.
Set overrides when running from a temporary checkout. Record every dependency
revision and any retries, including those performed by scripts.

```sh
set -eu
./scripts/test_pbt.sh --num-tests 1000 --seed 20261030 --text
./scripts/test_pbt_compiler.sh --tag ownership --num-tests 50 --text
./scripts/check_examples.sh
./scripts/test_tooling.sh
./scripts/test_references.sh
./scripts/test_nrepl.sh
./scripts/profile_data_consumers.sh
./scripts/bench_data_consumers.sh 7
```

| Point in delivery | Required evidence |
|---|---|
| Each change | Minimal failing case before the fix, passing case after, adjacent counterexample, generated Odin or diagnostic and relevant focused tests |
| Integration | Compiler and CLI suites, tracked runtime tests, property seed and counts, batch/eval/REPL parity, cold and warm equivalence |
| Toolchain or language release | Platform-specific [CI](../.github/workflows/ci.yml), [smoke and installer](../.github/workflows/smoke.yml), [nREPL](../.github/workflows/nrepl.yml) and [editor](../.github/workflows/editor-nrepl.yml) coverage, pinned Vev memory/unit/sanitizer runs and HTML consumer checks |

**Performance policy for discussion.** On the same machine and optimization
level, compare seven paired samples of cold build, warm build, single-file
edit, REPL submission and affected runtime workloads. Report medians and
ranges. Investigate a repeatable median slowdown above 10% or additional
allocations in equivalent work. A small timing difference inside run-to-run
variation is inconclusive. Require zero new leaks, bad frees or sanitizer
failures. Compare each consumer's post-teardown memory to its setup contract.

**Rollout.** Keep correctness, toolchain and language changes separately
reversible. Version cache formats when meaning changes. Maintain a short
record with revision pair, environment, command, results, remaining gaps
and decision. Roll back a failing change independently, invalidate affected
artifacts and repeat its reproducer. For new public syntax, record the
chosen semantics and examples before removing experimental alternatives.

## Coverage of the design review

Each [review number](design-review-2026-12-25.md) appears once below under
its primary milestone. Supporting tests travel with the relevant change.
The table includes decisions to preserve existing behavior.

| Review IDs | Primary owner in this plan |
|---|---|
| 1–7, 9 | M1 names, transformations, cache and assertion behavior |
| 8 | M8 numeric boundary policy |
| 10, 14–16, 28–31 | M3 ownership, invalidation, foreign and worker contracts, lifetime inspection and transform analysis |
| 11–13, 17 | M2 typed facts and shared REPL semantics |
| 18–22, 26–27 | M8 coverage, patterns, recurrence, error propagation, signatures and mutation |
| 23 | M5 generic constraints and static extension |
| 24–25 | M4 hygiene and derivation, extended by M7 |
| 32–35, 37–50 | M9 costs, library performance, tools and builds |
| 36 | M6 explicit versus automatic fusion |
| 51–54 | M0 executable behavior, generated pipelines, renaming and cache equivalence |
| 55–56 | M9 test setup and CI, coordinated with O |

Additional discussion outcomes are included in O (Odin readiness), M3
(cleanup contract), M5–M6 (protocols and collections), M7 (compile-time
execution) and M8 (clone and closures).

## Decisions for the first review

1. **First compiler change.** Use the overload leak as the first end-to-end
   acceptance case. Keep the smaller M1 fixes independent. Compare a
   protocol adapter and a declaration reader early.
2. **Semantics to settle before releasing fixes.** Confirm the zero-quota
   iterator rule and diagnostic severity for uncertain ownership. Keep
   numeric range policy a separate compatibility decision.
3. **Decisions to defer until evidence exists.** Choose the compile-time
   evaluator and closure ABI after the experiments. Review native match
   syntax before implementation.
