# Kvist after P82

For the next stage see the [release candidate plan](release-candidate-plan.md).

29 December 2026 · Reviewed tree `e7013ae4` · [Principles](design-principles.md) ·
[Original 56 findings](design-review-2026-12-25.md) · [Implementation plan](implementation-plan.md)

**A practical Lisp for native software.** Kvist is a language in its own
right. It uses Odin types, representation, allocators, packages and calling
conventions directly. The programmer should be able to explain a high-level
operation in terms of the calls, loops, copies and cleanup that actually run.

The main question has shifted. We have shown that static protocols, reusable
transformations and ordinary Kvist libraries can work together. Which parts
can people depend on in an ordinary installation? Make that set coherent,
reduce the number of special cases in the compiler and grow the library
written in Kvist. Keep the [language reference](language.md) and
[package guide](packages.md) authoritative for supported behavior.

The [first](#first-consolidation-round), [second](#second-consolidation-round),
[third](#third-consolidation-round), [fourth](#fourth-consolidation-round),
[fifth](#fifth-consolidation-round) and [sixth](#sixth-consolidation-round)
rounds record the changes since this review.
See [what comes next](#priorities-after-the-sixth-round)
for the immediate follow-ups at that point. The measurements below retain the P82 baseline.

## Evidence at the review point

Between `e14c1d6a`, immediately before P52, and `e7013ae4` after P82,
the following physical line counts changed. They include comments and blank
lines. To reproduce them, sum the lines of the tracked files of the indicated
language in each tree, including subdirectories.

| Tree | Before P52 | After P82 | Net |
|---|---:|---:|---:|
| Odin under `src/odin/kvist` | 80,105 | 82,512 | +2,407 |
| Kvist under `src/kvist` | 6,672 | 6,672 | 0 |
| Kvist under `experiments` | 11,721 | 15,176 | +3,455 |

The two `src/kvist` trees have the same Git object ID. Experiment files
include test programs and alternative designs. Their size alone says
nothing about quality or how much code belongs in the distribution.
The important observation is that the library work in P52–P82 had yet
to reach users through an installed package.

[The last verification](implementation-results-2026-12-25.md#verification-for-p79p82)
passed 1,404 compiler tests and 33 CLI tests per configuration, 731 tracked
tests across 66 suites and 125 examples. Focused application checks covered
Vev, Kimen and Ro Agent Ops with existing warnings. Those checks ran locally
on macOS arm64. Release qualification still includes other platforms,
installations, editors and external consumers.

## What works and what remains

| Area | Evidence at P82 | Remaining work |
|---|---|---|
| Language and native development | Explicit signatures, generic functions, native records and unions, dot access, visible mutation, readable Odin, explicit immutable Data | Preserve the thin boundary and avoid implicit copies. Keep persistent typed collections in independent libraries. |
| Control flow | `try`, `loop`, `recur`, direct self-tail calls and exhaustive `case` for supported Kvist enums are standard | Native constructor patterns still need a syntax decision and coverage checks. Keep Data destructuring separate from native fields. |
| Collections | [29 automatic operations](packages.md#core-collections) use independent size, indexing and reduction capabilities | Expand the vocabulary where a shared contract works across representations. Ordinary `for` still needs an iterator. |
| Transformations | An ordinary `def` or `let` can name a static transformation. Reduction-only input works with fused consumers. Eager calls stay eager. | Keep open step construction private until the library interface handles completion, early exit and ownership simply. No implicit lazy sequences. |
| Protocols | Adapters in another package, associated items, multiple requirements and static method arguments work in [trials](core-foundations.md#p79p82-choose-the-smallest-useful-contract) | Separate the smallest public contract from experimental features. Keep implementation choice visible at the call. |
| Functions | Local captures, explicit signatures and several callbacks work. Composition, predicates and partial application have executable trials. | Publish proven library code. Decide representation and lifetime of escaping closures separately. |
| Memory | Automatic cleanup of known owners, explicit borrowing, tracked Data and audit diagnostics cover useful cases | Definite invalid escapes still sometimes only warn. Check growth, replacement, nested records, foreign calls, transfers and early exits. |
| Macros | Source macros are standard. Typed parameters and bounded `comptime` share eligible ordinary procedures with runtime code in trials. | Prefer typed macros for generation and `comptime` for values. Retain `derive` and `build-call` as comparison cases while closing scope, target-width and invalidation gaps. |
| Tools | Native REPL, nREPL, Emacs, symbol queries, `requirements` and `lifetimes --calls` can explain a program | Share the underlying decisions. Prioritize formatting, type-at-point, consistent diagnostics and editor coverage. |
| Delivery | Local checks and [Odin comparisons](odin-compatibility.md) identify distribution-specific issues | Keep the tested CI pin until a candidate passes the LLVM, REPL, installer and consumer matrix. Record exact compiler and LLVM revisions. |

The [scalar comparison](implementation-results-2026-12-25.md#scalar-timing-and-verification)
measured medians of 3.077 ms for a loop, 3.090 ms for a fused transform and
3.082 ms for a library fold. The differences were within run-to-run variation
for that workload. Check buffered operations and larger payloads independently.

### How to decide where an abstraction belongs

Start with a function. In [P82](../experiments/core-foundations/lookup-methods/README.md)
a ranking and a price list each implement one lookup method. A generic
fallback policy takes only a static function whose signature relates the
receiver, key and value. It accepts either method and ordinary procedures.
In [P79](../experiments/core-foundations/lookup-keys/README.md) a stock
algorithm actually uses two operations on the same table and needs them to
agree on its item type. A protocol parameter expresses that relationship.

Put algorithms, policy, protocol definitions, common adapters, representation
choices and domain-specific generation in Kvist. Keep lexical identity,
type checking, specialization, ownership proofs, flow, macro execution,
Odin interoperation and code generation in the compiler. Each new compiler
primitive should unlock a useful class of libraries. Retire redundant paths
when the shared implementation has evidence of parity.

### Safety and agent-assisted development

The [borrow comparison](../benchmarks/agent_changes/README.md#what-the-checks-establish)
contains a return of local storage that Kvist accepts with `KVO005` and Rust
rejects. Treat proven invalid programs as candidates for errors. For
uncertainty, explain what is unknown and how to make the contract explicit.
Preserve deliberate low-level control and measure false positives in real
applications before tightening defaults. Kvist does not promise complete
static memory safety.

Use predictable spelling, explicit signatures, narrow queries and local
edits to minimize context and review effort. The existing pilots found
diagnostic problems. A reliable comparison with Rust still needs real
session usage, attempts through verification, independent human review,
equivalent behavior, build latency, allocations and native timings. Do
not infer token efficiency from source length.

## Work in priority order

### A. Consolidate the language

1. Reconcile all 56 findings with code, evidence and unfinished work.
2. Classify the experiments and compiler switches. Separate public syntax,
   internal mechanisms, comparison controls and open design decisions.
3. Specify the smallest protocol surface worth supporting. Require predictable
   import visibility, ambiguity errors, call-site diagnostics, local shadowing,
   memory checks and agreement across builds, editor queries and the REPL.
4. Make each promotion a reviewable decision. A passing trial is evidence
   for its tested scope. It does not automatically stabilize adjacent features.

### B. Deliver libraries

Start with a low-risk, ordinary Kvist function. Check bare, qualified,
explicitly referred and shadowed names, quotes, callbacks, warm builds,
source navigation, REPL edits, cleanup and installed layouts. Compare
existing applications before adding an automatic name. Keep the 29 collection
operations distinct from general function utilities.

Then evaluate composition and predicates, lookup and updates, comparison,
sorting, reductions, partitioning, formatting and resource scopes in small
families. Assess allocation, evaluation order and behavior on absence or
failure for each. Keep import-only APIs available when a name or cost would
surprise a caller. Use [the three follow-up trials](core-foundations.md#next-evidence-to-collect)
on method forwarding, failure and conditional behavior when library work
needs them.

### C. Share compiler decisions

Resume [M2](implementation-plan.md#m2--resolve-a-call-once) and
[M3](implementation-plan.md#m3--make-cleanup-a-checked-contract) alongside B.
Track a binding, selected declaration, substitutions, ordered result slots,
ownership and source evidence once per compilation. Start with one family
of calls. Compare the decisions used by checking, generated Odin, diagnostics,
REPL and editor inspection before removing duplicate inference. Keep the
independent cleanup verifier. Avoid a whole-compiler rewrite.

### D. Complete language features

Prioritize [native match](../experiments/native-match/README.md), then
[clone](design-review-2026-12-25.md#agreed-clone-semantics), consolidation
of typed macros and compile-time evaluation, sequence patterns, generic
failure contracts and finally escaping closures. Review constructor spelling,
internal references and stored callback environments before committing to
their semantics. Keep explicit signatures.

### E. Make everyday development and releases predictable

Measure Data construction and indexing, test setup and incremental frontend
costs. Address remaining name collisions, cache invalidation and diagnostics.
Develop a formatter, type inspection, selectable lint, machine-readable
errors, expansion traces and toolchain diagnostics. Exercise manifests and
locked dependencies on a mixed project. Repeat the agent comparison and
the Odin matrix. Align the README, guides and website with verified behavior.

### Integration

At the review point the locally recorded `origin/main` had 39 subsequent
commits on `review/kvist-native` and 473 on local `main`. Commit `9fa0d880`
has the same tree as `118eeacb` on local `main`. This equivalence excludes
uncommitted edits in the original checkout. Inspect those separately before
integration. Keep new batches small in the review history, verify tree
equivalence and preserve the detailed development history locally.
Publication is a separate decision.

## First consolidation round

The [findings register](findings-status.md) tracks all 56 original items.
The [experiment inventory](experiment-status.md) connects the supported
surface, remaining trials and eight compiler configuration keys. Use
the [protocol candidate](protocols.md) as the acceptance test
for the first public subset. Both compilers can inspect the signatures
in a source file. At this point the standard build still rejected user protocols.

The first shipped function from the trials is [`identity`](packages.md#identity).
Writing `(def saved (map identity))` was a useful integration test.
The compiler had treated the single-argument `map` like a type in
one context. It also required a typed wrapper for simple generic
callbacks in standard builds. The callback is now discovered, resolved
and specialized from the incoming item. The function itself is
[ordinary Kvist](../src/kvist/coll/identity.kvist).

Two ownership tests explain why a library promotion needs more than
successful compilation.

* Passing a fresh `(map twice xs)` through `(defn pass [x: $T] -> T x)`
  lost the result's cleanup. The compiler now follows
  an exact return of the sole generic parameter for native dynamic
  arrays of plain values. A local alias shares the owner, a returned
  array transfers it and a fresh array used locally retains cleanup.
  The [tracked tests](../experiments/core-foundations/automatic-identity/tests/main.kvist)
  cover named arguments, explicit cleanup and calls across procedures.
* Reading a borrowed view after `arr.push!` can access storage that moved.
  The [audit](ownership.md#views-across-array-growth) reports conservative
  KVO005 on use. The same generic argument proof preserves a slice's
  origin. Rebinding after growth is covered by the valid controls.
  No automatic copy was introduced.

The [test fixture](../tests/compiler_macros_test.odin) keeps a standard
CLI image in memory for the current test process, with a separate binary
and source layout at each test site. In a local three-test sample the
number of CLI builds fell from three to one. The tests were
`cli_test_command_runs_filtered_kvist_tests`,
`cli_test_command_compares_data_once` and
`cli_test_command_reports_testing_context`. One worker took 22.64 s
before and 10.25 s after. Three workers took 7.89 s after. These are
single runs on macOS arm64, excluding compilation of the test runner.
Use the build count as the repeatable result.

### Priorities after the first round

1. Separate the [proposed protocol subset](protocols.md#where-to-draw-the-boundary)
   from the broad extensions switch. Test both admitted and excluded
   forms before deciding whether to change the standard language.
2. Share the selected procedure, input and result origins for one
   unary call across checking, cleanup, inspection and emission.
   Use the generic forwarding and growth regressions as controls.
3. Decide [integer range policy](findings-status.md#reproductions-and-observations)
   before changing Data. Today strict decoding rejects unknown keys and
   uses native casts. `256` becomes `0` when decoded into `u8`. Compare
   a checked boundary with a coordinated change to validation and
   decoding, including nested values, signed limits and old callers.
4. Apply the installed-library checks to the next family of function
   helpers. Evaluate composition and predicates first. Keep new automatic
   names, implicit allocation and escaping closures separate decisions.

### Verification of the first round

The standard and five-flag configurations each passed 1,414 optimized
compiler tests, 33 CLI tests, 18 reference tests and eight Emacs tests
on macOS arm64 with Odin `dev-2026-09:a2fb372b7`. The experimental Odin
matrix passed 736 memory-tracked tests in 67 suites plus nREPL and native
REPL checks. Twelve focused tests passed in the comparison build with
`KVIST_CORE_COLLECTIONS=false`. Tooling integration and all 125 examples
passed. The compiler sources and tests stayed fixed throughout this run.

A clean installation using [install.sh](../scripts/install.sh) in a
temporary prefix passed the five identity tests under memory tracking.
From an unrelated directory with `KVIST_ROOT` unset, `lookup` pointed to
the installed library, a saved step produced `7` and the original growth
case produced KVO005 at line 6, column 14. Both editor indexes exposed
the protocol method signature. The [protocol candidate](protocols.md#how-to-check-a-change)
passed against standard, extensions-only and five-flag builds.

The application checks used isolated source snapshots of Vev, Kimen and
Ro Agent Ops with their existing warnings. The macro comparison matched
generated Odin and diagnostics for 102 programs. Static extension checks
passed. A separate [intermittent LLVM failure](odin-compatibility.md#core-integration-on-29-december-2026)
during core integration led to a host-specific compiler thread limit in
that verifier. Its cause remains open.

Core integration passed with extensions alone and with all five flags
under the new limit. The original five-flag invocation also passed on
a manual repeat. The focused lookup-key, ownership and requirement
checks passed in both configurations.

## Second consolidation round

The [protocol candidate](protocols.md) now has its own build.
It uses the existing compiler path for selection and specialization.
A library can require one operation, a model can stay independent of the
library and a program can import the adapter that connects them. The
candidate enforces an explicit requirement even in a generic wrapper.
The [switch inventory](experiment-status.md#compiler-switches) now has
nine entries. Standard source indexing still works without enabling
protocol compilation.

### What one call tells us

For `(identity xs)`, the [call report](tooling.md#inspect-individual-calls)
shows both the declaration and `result is argument 1 (xs)`. Ownership
analysis and inspection check the same procedure body and argument
mapping. Inspection uses the declaration selected during emission. This
is useful even when `xs` is a slice in one call and an owned array in
the next. A signature that returns the input type alone gives no such
guarantee. M2 remains open because separate passes still resolve calls
and compute substitutions independently.

### Application regressions

The functional experiments in Vev supplied small programs where the
source looked correct and the behavior depended on the compiler.

| Case | Change and evidence |
|---|---|
| Direct and transitive imports of the same model produced different struct types when the entry path was just `main.kvist`. | [Resolve paths from each importer](../tests/compiler_package_identity_test.odin). Both invocations print `7`. Preserve distinct symlink routes when sibling dependencies differ. |
| A new buffer sized from a deferred buffer could be rejected on return. | [Native lengths](../tests/compiler_result_dependencies_test.odin) carry no storage. Directly storing a view in the output can still make it escape. |
| Returning a length alongside another result could be rejected. | Match explicit values to declared result slots. Keep a single call that supplies several values together. |
| A deferred helper deleting a map through its address could run alongside automatic deletion. | [Prove the direct deletion](ownership.md#deleting-through-a-pointer) for the selected parameter. Keep automatic cleanup on paths that never register it and for a callback that shadows `delete`. |
| A deferred discard of a native status code could generate an invalid Odin call. | [Lower the discard as a statement](../tests/compiler_deferred_pointee_test.odin) inside the deferred block. Evaluate arguments at exit in source order. |

A later [test library regression](../examples/coverage/packages/test-package-tests.kvist)
also came from Vev. `(t.is (= nil p))` passed the untyped literal to the
generic assertion helper first. The [Kvist macro](../src/kvist/test/test.kvist)
now puts the typed operand first, as it already does for a lone numeric
literal. The tests check both orders and count calls to the operand.

### Library decisions

- [Checked integers](../experiments/data-integer-ranges/README.md) can
  be expressed in ordinary Kvist today. Preserve existing casts and the
  meaning of strict key checking until a checked conversion is designed.
  Validation and decoding need the same result and failure path.
- [Composition and predicates](../experiments/core-foundations/installed-composition/README.md)
  work from a staged installation in an extensions build. The example
  shows the same calculation with typed functions in standard Kvist.
  The macros rely on experimental signature queries. Keep the package
  import-only in trials and the meaning of ordinary transform `comp` stable.

### Priorities after the second round

1. Review the [ordering and queue examples](protocols.md#a-second-use-case-for-adapter-selection)
   before changing the default compiler. In both examples the choice of
   adapter is a visible dependency of the application. Decide whether
   this is a sufficient public contract for a first release.
2. Carry the selected target, argument mapping and result origin through
   the compiler for exact generic calls. Check emitted code, ownership
   warnings and `lifetimes --calls` against the same source locations.
3. Decide whether checked native conversions should become a supported
   paired API. Preserve target widths and report nested field paths.
4. Reduce the signature information needed for the first function helpers.
   A failed composition should name the incompatible operand and its type.
   Keep the public name and automatic referral decisions separate.

### Verification of the second round

The compiler runs used macOS arm64 and Odin `dev-2026-09:a2fb372b7`.
The standard, candidate and five-flag builds each ran 33 CLI tests.
The protocol candidate and five-flag builds each passed 1,427 optimized
compiler tests. In the standard run 1,426 passed and
`cli_repl_attach_proxies_olive_capabilities` failed. That test passed
in isolation with the same optimized binary and also in a separate
debug build. The cause is unresolved. The suite uses compile-time
guards for features outside the selected configuration.

The standard matrix passed 404 memory-tracked tests in 26 suites.
The five-flag matrix passed 743 in 68 suites. Both include native REPL
and nREPL integration. One standard run timed out on the initial nREPL
definition. The complete matrix passed on repeat with the original
timeout. Three additional builds passed 12 focused tests each with
`KVIST_CORE_COLLECTIONS=false`, alone, with the protocol switch and with
both protocol switches. The latter two builds force core collections on.

The [candidate verifier](../experiments/protocol-candidate/verify.py)
checked ordering and queue selection in flat and package builds. Core
integration, lookup keys, ownership and requirements passed with extensions
alone and with five flags. The installed composition check, clean CLI
installation, symlink and cache checks, tooling and all 125 examples
passed. Reference and Emacs checks passed in all three primary builds.
The macro comparison matched generated Odin and diagnostics for 102
programs. The Vev, Kimen and Ro Agent Ops checks retained their existing
warnings.

The independent Vev snapshot at `db5ebced` ran 72 functional tests in
14 suites and 17 storage tests in four suites, each in debug and optimized
builds. The storage checks also passed 25 file, 18 SQLite and six sidecar
process stops, including recovery from eight damaged file tails.

The subsequent `kvist:test` change touched only library source and its
example suite. All six package tests passed with memory tracking in
standard, candidate, extensions-only and five-flag builds in debug and
optimized modes. Five compiler integration tests covered the package,
assertions and context reporting. The two operand orders also passed
against `os.remove` on temporary files.

## Third consolidation round

### What now ships

The [ordering and queue examples](protocols.md) both work with one
application-wide choice per protocol and concrete type. The application
makes that choice through a direct import. A transitive dependency cannot
silently change it. The standard compiler now supports one explicit
constraint, one named method on a plain struct and a scalar result. The
separate candidate switch has been retired. The wider extensions trial
retains grouped adapters, associated types and multiple requirements.

The [composition helpers](packages.md#composing-functions) live in
[Kvist source](../src/kvist/core/functions.kvist). Import them explicitly.
In `(f.comp twice add-one)` the first call is `add-one`. A saved transform
still applies steps in source order. Each predicate receives the same
argument and stops as soon as the result is known. Restrict operands to
named unary procedures with scalar input and result while validating
ownership for wider signatures separately.

The compiler grants the installed helpers access to the signature of
a named procedure in a definition or simple lexical initializer. User
macros gain no general reflection operation. A type mismatch points to
the incompatible operand using its original source name. The
[installed comparison](../experiments/core-foundations/installed-composition/README.md)
compares explicit procedures and composed ones across packages, cache
edits, lookup and a failed redefinition in the REPL.

### One decision for a forwarded result

The [lowered call table](../src/odin/kvist/resolved_calls.odin) records
the declaration and argument position for a direct unary generic function
whose entire body returns the parameter. The index uses node identity
within one lowering. Two calls created from the same macro span can
therefore refer to different arguments. Named calls remember the value
slot after the keyword. The live emitter checks lexical shadowing and
resolves calls created later by rewrites or interactive evaluation.

The [regression](../tests/compiler_resolved_calls_test.odin) checks the
generated call and its source map, a single cleanup for a fresh array,
a warning at the stale read of a forwarded view, and the corresponding
`forward` rows in `lifetimes --calls`. The type signature alone gives
no evidence that a function returns its input unchanged. Overloads and
procedures with a different body keep their own analysis.

### What Vev exposed

- Imported field selectors such as `xs[0].block` keep their spelling even
  when the package declares a private procedure named `block`.
- A final native `panic` terminates a branch. A local function named
  `panic` can still return a value.
- A conditional can supply several [plain results](language.md#multiple-return-values)
  to one `let` pattern. Only the chosen branch runs. Native storage and
  managed values require bindings inside the branches.
- An enum or scalar alias can pass through deferred cleanup. Borrowed
  storage remains subject to the lifetime checks.
- A nested collection call now reports the missing adapter and the
  receiver that needs it. The entry package must still import the adapter.
- Declared constants in compact array lengths resolve in their owning
  package. A runtime `def` can alias a preceding plain value or built-in
  `Data` without repeating initialization. A re-exported struct exposes
  its constructor and the original fields through the public alias.

One application check needed all these rules at once. On Vev `3e0443a4`,
a temporary consumer of `tasks/model`, `journal/codec` and a bridge to
`durable/overlay` aliased `task.open-by-project`, constructed an `Anchor`
by field name and read a zero `Head`. Both flat and package builds
printed `1 7 3 0 10` for the rule value, two anchor fields, journal offset
and array length. The minimal integer alias test alone missed a problem
with `distinct int` fields in `Rule`. The
[regression](../tests/compiler_runtime_def_alias_test.odin) now covers that
case and rejects `distinct []int` as an independent copy.

### Borrowed fields and actual transfers

Vev's session constructor returned a path together with a status flag.
The explicit `return` had been taken as evidence that the constructor
consumed the string. This could generate `delete(session.path)` for
a caller-owned path, including an argument supplied by the operating
system. The revised [contract](ownership.md#borrowed-fields-in-multiple-results)
keeps ordinary string and slice parameters borrowed in those returns.
A clone still gives its field independent cleanup. A real delete,
consuming call or store still requires the corresponding ownership.

This required a separate caller check. After changing the callee, a
second call on the same path still produced KVO003 and some owned
temporaries had lost cleanup. The caller now keeps cleanup and checks
which result depends on that storage. The independent flag can be
returned. A returned record that would outlive a local argument is
rejected in the covered cases. Tests include a borrowed record passed
on to a consuming store.

A comparison of generated Odin caught two other cases. Returning
`(wrap (copied text))` through a borrowing wrapper left the caller
without cleanup for the copy. A direct constructor gives the receiving
field one cleanup. A trim wrapper could also return a view of a local
case conversion after its buffer was deleted. This round rejected both
escapes. The [fourth round](#application-findings) adds a cleanup contract
for a direct wrapper with a unique destination. The build-time text example returns a fresh string on
both branches so its ordinary runtime definition is also safe.

On an isolated copy of Vev `d031f2b8`, both `(slice path 0)` workarounds
were replaced with `path`. Six tracked session tests and the complete
`release-board` process check passed. The existing conservative KVO008
at `durable/pages/read.kvist:52` remains. The file handle is stored in
a reader and needs explicit lifetime management.

### Checked integers

The [range experiment](../experiments/data-integer-ranges/README.md) now
shares one target-width predicate across validation and decoding. It
reports the exact nested path, including a bad field in a later sample.
It checks shape first and reads valid input more than once. Existing
readers keep their documented native casts and strict key policy.

### What comes next

1. Extend the shared call model to one procedure with multiple results.
   Use named arguments, a fresh owner and a borrowed slot. Require the
   same source locations and result origins in code generation, lifetime
   reports and diagnostics. Keep the independent cleanup verifier.
2. Compare a checked reader with the shape-first experiment. Test a
   range failure followed by a malformed field, cleanup after partial
   work and 32-bit target widths. Choose error order before exposing
   paired validation and decoding in both open and strict modes.
3. Evaluate lookup and update helpers against real absent keys, copied
   values and borrowed storage. Use ordinary Kvist procedures where their
   signatures suffice. Review any automatic referral separately.
4. Review constructor patterns against the [native match examples](../experiments/native-match/README.md).
   Keep dot access for structs. Continue the typed macro and `comptime`
   comparison on code generation, dependencies and target widths.

### Verification of the third round

On macOS arm64 with Odin `dev-2026-09:a2fb372b7`, the standard and
five-flag builds each passed the full 1,457 compiler tests and 33 CLI
tests. Inspection of the generated text example then led to the final
trim-wrapper check. After that change, each build passed the 33 CLI
tests and a selection of 1,317 compiler tests including the new
regression. This selection omits most subprocess and REPL tests.

The final standard compiler also passed the 102 tracked ownership tests
and nine integer range tests. The two language examples printed `23`
and `6 true 18`. The application checks above were repeated with the
extensions build. The application sources were private copies.

Earlier runs in this round checked installation, source edits with cold
and warm caches, the REPL and nREPL, and typed macro consumers in Vev,
Kimen and Ro Agent Ops. The application checks cover those specific
programs and revisions. They do not establish general lifetime safety.

## Fourth consolidation round

### Following each result separately

[Direct named returns](../src/odin/kvist/direct_named_results.odin) now
share the selected procedure and source argument positions with lifetime
analysis and [call inspection](tooling.md#inspect-individual-calls).
One call can return a borrowed window, a new allocation and a status.

```clojure
(defn window-and-buffer [xs: []int limit: int pass?: bool]
  -> [window: []int scratch: []int ok: bool]
  (return xs[1:] (make []int limit) pass?))

(defn use-window [items: []int pass?: bool] -> [sum: int ok: bool]
  (let [[view scratch] (try (window-and-buffer :pass? pass? :limit 3 :xs items))]
    (return (+ view[0] (len scratch)) true)))
```

The last argument backs the first result. The caller deletes `scratch`
on either exit. It never deletes `view`. The [tracked program](../experiments/try/partials/main.kvist)
exercises both exits. The [compiler tests](../tests/compiler_named_origins_test.odin)
also place a fresh string first and a borrowed slice second. They check
the source map, KVO005 at the invalid use and the two result descriptions.
Changing only the body of an imported procedure from returning `b` to
returning `a` moves the reported origin and updates the cached diagnostic.

The shared rule requires an explicit single return with a complete,
unambiguous argument list. It recognizes ordinary strings, slices and
known allocations. Branches, generic substitutions and default arguments
still use the existing analyses. The cleanup verifier remains independent.

### Application findings

Vev exposed two distinct cases. A wrapper that puts a fresh string
directly in one field can transfer that allocation. A named string
passed to the same wrapper can still be borrowed. In the [tracked
tests](../examples/coverage/packages/ownership-transfer-tests.kvist)
the field order differs from the argument order. The caller cleans up
the right field of one pair and the left field of the other. A conditional
input can pass through a direct constructor to a consuming store. A
local binding cannot assume both branches own their storage.

A copied array of records can also be independent of a query argument.
The [dependency analysis](../src/odin/kvist/emit_result_dependencies.odin)
looks up the mapped constructor name, follows the returned fields and
examines the construction of a native buffer when tracing a view.
An unclassified result of a foreign call with multiple outputs cannot by
itself establish that one particular output borrows from an argument.
Foreign code still needs accurate lifetime contracts.
The [regressions](../tests/compiler_returned_views_test.odin) distinguish
a plain label, a copy, the input itself and a trimmed view. Explicit
`:defer` and proofs of independence still have conservative cases.

### Two ordinary Kvist procedures

[select-keys and update-vals](packages.md#selecting-keys-and-updating-values)
ship through explicit `kvist:core` imports. [Both definitions](../src/kvist/core/maps.kvist)
use native maps and ordinary Kvist signatures. A static callback can
change the value type. Selection distinguishes absence from a present
zero. Keys come from the request, so equal strings with different backing
storage have observable lifetimes. These are shallow copies.

The [inventory checks](../experiments/core-foundations/native-maps/README.md)
measure two allocations and two releases for the small two-stage example.
An independent table of plain keys and values can leave a scope that
releases the original. Single-file emission now skips unused procedures
in the installed, side-effect-free core package. Local packages named
`core` keep their own declarations. The reader accepts compact value
types such as `map[int][]byte`. Nested function types retain their arrow
when the threading macro is in scope.

### Two design trials

1. The [checked reader comparison](../experiments/data-integer-ranges/README.md)
   exercises 128 input and key-policy combinations. The
   [generated version](../experiments/data-integer-ranges/generated/README.md)
   checks integer bounds at the existing kind checks and constructs
   values only after validation succeeds. Prefer the first failure in
   traversal order. Keep key policy separate. The proposed
   `:integers :checked` option remains a design question. Ordinary readers still
   use native casts.
2. The [constructor pattern trial](../experiments/native-match/README.md)
   runs in the standard compiler through a private Kvist macro. It uses
   one native `case` and dot access. Overlapping arms respect source
   order. The empty union still needs a fallback. The macro uses a
   handwritten schema and reports errors at the call. Public `match`
   still handles Data. Native payloads now receive better escape checks
   in ordinary `case`, including aliases, shadowing and the default.

### Priorities after the fourth round

1. Carry the per-result proof through a forwarding procedure and two
   return paths. Report an uncertain origin when the alternatives
   disagree. Check local names, cleanup, warm builds and editor output.
2. Compare both integer policies in one package. Test cache invalidation
   when only the option changes, preserve existing `Decode-Error`
   constructors and decide on the public spelling before promotion.
3. Use the pattern trial to compare schema access through typed macros
   with compiler support. Require field-level locations, missing-case
   diagnostics and the same lifetime checks through both paths.
4. Test a larger native map pipeline in a real consumer. Measure
   intermediate allocations and review callback order and discoverability
   before adding any automatic referrals.

### Verification of the fourth round

On macOS arm64 with Odin `dev-2026-09:a2fb372b7`, the standard CLI
passed 104 tracked ownership tests, 10 partial-result tests, nine native
map tests, 16 range tests and two pattern tests. The pattern driver also
checked eight diagnostics and two capture lifetimes. Both isolated reader
builds passed 11 tests each. Their width probes ran on the host and
WASI wasm32 and compiled for Linux i386. The latter target was checked
without executing the program. The installed composition comparison
covered cold and warm compilation, separate packages and REPL recovery.

The [typed macro fixtures](../experiments/buildtime/applications/README.md#typed-macros)
passed against pinned copies of Vev, Kimen and Ro Agent Ops. Upstream
code still reports ownership warnings. The checks compare selected
predicates, expansions, invalid inputs and cache refreshes. In a separate
copy of Vev `d031f2b8` with both session path workarounds removed, the
extensions build passed six tracked tests and the `release-board` process
checks. The previously recorded KVO008 for the file handle remains.

Running the examples in [the package guide](packages.md#selecting-keys-and-updating-values),
[the ownership guide](ownership.md#borrowed-fields-in-multiple-results)
and this round's window example gave `2 false false`, `example example`
and `14 true`. The call report identified `items` as the third argument
and the source of `window`, with separate deletion of `scratch`.

Clean source archives passed all 1,473 compiler tests and 33 CLI tests
in each configuration, first with the standard compiler and then with
derivation, build calls, extensions, hygiene and typed macros enabled
together. Both runs used warnings as errors and memory tracking. One
older test had required lookup helpers in a program with no lookups.
The suite now checks both omission from that program and inclusion
when `get` and `contains?` are called.

## Fifth consolidation round

### One cleanup decision for each named result

The standard compiler now follows a result through early returns, both
arms of an `if` and calls to other procedures, including imported ones.
A wrapper can also unpack a tuple and return its elements in order.
The [tracked example](../experiments/try/partials/main.kvist) has a string
that always needs deletion and a view with two possible owners.

```clojure
(defn- routed [left: []int right: []int first?: bool pass?: bool] -> [copy: string view: []int ok: bool]
  (if first?
    (labeled-tail :source left :pass? pass? :spare right)
    (return (text.clone "right") right pass?)))
```

`labeled-tail` clones a label and slices `source`. Both paths give the
caller responsibility for the copy. Both inputs must stay live while
the view is in use. `try` cleans up the label on failure. The audit
reports `KVO005` if either possible owner has been deleted before a
read. [Call inspection](tooling.md#inspect-individual-calls) shows which
arguments those are, even when named arguments change order.

If a single result alternates between an allocation and a borrow,
there is no single correct destructor. The tools report this uncertainty
and `try` rejects a cleanup it cannot prove. [Regression tests](../tests/compiler_forwarded_origins_test.odin)
also change a helper behind two wrappers and compare warm diagnostics
with the new origin. See the [limits](ownership.md#which-input-backs-a-view)
on generic signatures, assignments and cycles.

### What Vev changed in the compiler

- A local `slot` in a reducer could become a qualified reference to a
  private procedure with the same name. The initializer still sees the
  outer declaration. Later bindings and the callback see the local.
  Leaving the `let` restores the outer meaning. The larger Vev build
  also exposed a collision with Odin's named results. Kvist gives a
  shadowing tail `let` its own block. `:or-return` still assigns to
  the original result slots.
- Slicing a fixed array field of a by-value parameter now points at the
  field in Kvist. A [local copy or pointer](ownership.md#views-into-local-arrays)
  makes the storage choice explicit.
- Returning `(-> catalog (select-keys suites) (update-vals active?))`
  directly releases the intermediate table for plain values and the
  same plain or string key type. A local array of string descriptors
  keeps the original string owners. The [tracked tests](../experiments/core-foundations/native-maps/README.md)
  exercise both rules.

The [Vev comparison](../experiments/core-foundations/native-maps/vev/README.md)
matched 105 ordered reports across 24 suites, 100 files and 829 edges.
Walking the manifest and testing membership allocated nothing in the
measured section. A reusable path index took one allocation and 960
peak bytes in a single loop, or two allocations and 2,112 peak bytes
through the core procedures. All three left zero live bytes. Keep the
membership loop for one report. Keep explicit imports while native
`update-vals` takes the table first and Data takes the callback first.
These measurements give no timing comparison.

### Two designs under test

- [Checked integers](../experiments/data-integer-ranges/generated/README.md).
  Prefer `:integers :checked` after the optional path on either validator
  or decoder. Keep native casts as the default and keep strictness about
  keys separate. One package can use both modes. A bad `u8` value of
  `256` fails at the same path during validation and decoding, before
  constructing the record. Seven-field `Decode-Error` constructors
  still work. A hand-built error with the same fields is indistinguishable
  from the range failure in this trial.
- [Typed constructor patterns](../experiments/native-match/typed/README.md).
  Keep the pattern planner in Kvist. A handwritten schema, the existing
  typed macro helpers and a private build with union payload inspection
  produced identical expansions and Odin for `Event`. A second union
  used the same planner. The private `error-at` moved the diagnostic
  from the call at 5:3 to the stale field at 6:42. One earlier arm can
  rule out a narrower later arm. Two complementary boolean arms still
  fail to rule out a redundant third arm. The empty union needs an
  explicit fallback.

Both experiments patch temporary copies. The standard Data readers and
public `match` syntax are unchanged.

### Priorities after the fifth round

1. Carry the same ownership facts through a concrete generic forwarding
   example and a protocol implementation. Compare the call report,
   editor, generated cleanup and audit, including a case where a binding
   is reassigned. Explain which step lost the proof.
2. Settle range error identity before making the checked option public.
   Test an imported reader with an existing consumer that formats or
   switches on `Decode-Error`. Preserve paths and old constructors.
3. Check type visibility through imports, aliases and private declarations
   in the pattern trial. Test combined coverage and specify the empty
   union before choosing public syntax.
4. Compare native and Data callback order in existing pipelines. Look
   for a second consumer that benefits from a reusable projection before
   changing automatic referrals or adding a fusion rule.

### Verification of the fifth round

On macOS arm64 with Odin `dev-2026-09:a2fb372b7`, memory tracking
covered 104 ownership tests, 35 tests across all seven `try` suites,
ten native map tests and 16 range tests. The small reducer returned `3`
both before and after a package cache hit. The local array example
printed `1` and the map example printed `2 false false`.

The [application checks](../experiments/buildtime/applications/README.md#typed-macros)
passed in pinned copies of Vev, Kimen and Ro Agent Ops. They still
report ownership warnings in the upstream programs. No new fixture
reported an ownership warning. The larger Vev snapshot caught the
named result collision after both compiler suites had passed.

The reader driver ran 12 tracked tests in each of three configurations,
four mixed tests and 28 invalid calls. The width probes ran on the
host and WASI wasm32. Linux i386 was compile-checked only. The pattern
driver checked 12 diagnostics and two capture lifetimes in each build.
Both drivers compared cold and warm builds after same-size edits with
unchanged modification times.

Clean source archives passed 1,483 compiler tests and 33 CLI tests
in each configuration, with warnings as errors and memory tracking.
The second configuration enabled derivation, build calls, extensions,
hygiene and typed macros together. The 95 focused matrix tests passed
on the same host. The [installed composition check](../experiments/core-foundations/installed-composition/README.md)
also verified evaluation order, cache refreshes and REPL recovery.
The [core driver](../experiments/core-foundations/verify.py) exercised
21 suites with memory tracking in debug and speed builds. Flat and
packaged calls agreed through changes to imported implementations,
rejected edits and restoration.

## Sixth consolidation round

### Checked integers in the standard compiler

Use a literal `:integers :checked` at a Data boundary where the value
must fit its native type. This resolves [finding 8](findings-status.md#reproductions-and-observations).
It preserves all previous arities, including a lone `:integers` as the
optional path. The key policy stays independent of integer conversion.

```clojure
(import data "kvist:data")
(defstruct Msg [n: u8])

(defn main []
  (let [input: Data {:n 256}
        [msg _ native?] (data.decode-strict Msg input)
        [issue valid?] (data.validate Msg input :integers :checked)
        text (data.format-decode-error issue) :defer]
    (println native? msg.n valid? text)))
```

The default conversion succeeds with zero. Validation with the checked
option fails at `[:n]`. [All four readers](data.md#checked-integers)
share the traversal that decides which error to report. Bounds use the
target width. The compiler emits the selected checks with no runtime
policy argument.

The existing seven fields describe a range error completely.
`data.integer-range-error?` checks both kinds, the original integer,
the named target's range and the other error flags. Equivalent records
compare the same way, including records constructed by an application.
A [Vev consumer](../experiments/data-integer-ranges/generated/README.md#datalog-boundary)
preserves its original contact boundary and reports
`at [:contacts 0 :score]: 256 outside u8` through an imported reader.

The predicate is ordinary Kvist. Writing it exposed a package bug.
A package procedure named `int` remains a valid callback. When a local
generic procedure explicitly expects `$T: typeid`, its scalar type
argument `int` now stays a type. The [regression](../tests/compiler_packaged_callback_test.odin)
checks both positions in one expression.

### Ownership through abstractions

- The [generic example](ownership.md#which-input-backs-a-view) forwards
  a fresh string and a borrowed `[]T` through a second procedure that
  calls the element type `U`. The caller owns one copy. The same
  argument mapping works for reordered named arguments. The standard
  compiler also follows a branch chosen by a protocol predicate.
- A `set!` on the returned descriptor invalidates the original proof.
  The [audit](../tests/compiler_generic_origins_test.odin) considers
  compatible inputs, and the [tools](tooling.md#inspect-individual-calls)
  identify the binding. `try` refuses to guess which destructor to run.
  This can overestimate the set of owners when other inputs have the
  same representation.
- In the [extensions trial](../experiments/core-foundations/native-results/README.md),
  the selected protocol implementation supplies the origin of a slice.
  Changing only its body changes the call report, editor details and
  cleanup through two generic wrappers. Named results on a protocol
  method still require extensions. The standard protocol boundary stays
  at one method returning a scalar.
- Native table keys keep their backing storage. Kvist can now follow
  string keys through [simple table-building loops](../src/odin/kvist/emit_map_key_origins.odin)
  and single-expression forwarding calls with positional arguments.
  `select-keys` inserts the requested keys. A pipeline returning plain
  flags may therefore release the original table while the caller keeps
  those request strings alive. Unproven writes and borrowed output
  values keep the conservative escape checks.

### What two applications tell us about core

[Vev](../experiments/core-foundations/native-maps/vev/README.md) needs
one ordered report. [Ro Next](../experiments/core-foundations/native-maps/profiles/README.md)
can ask about the same actor for many profiles. The index variant keeps
the original export order. With 16 distinct IDs, actor visits fell from
136 to 16 and allocations from 265 to 148. Peak memory grew from 6,440
to 7,400 bytes. For one early hit the scan took one visit and the index
took three. These are counts on pinned inputs, with no timing claim.

Keep explicit imports and the current calling conventions. Thread
a native table first with `(update-vals table f)` and a managed map
last with `(data.update-vals f table)`. Order-sensitive code should
walk the request list. Native map iteration order is unspecified.
Build an index explicitly when repeated queries justify its cost.

### Constructor patterns remain a private design

The [Kvist planner](../experiments/native-match/typed/README.md#coverage-and-recommendation)
can prove that complementary boolean arms cover a later pattern.
It tries at most four splits per path and retains the arm when the proof
runs out. An unknown enum discriminant can still reach a wildcard.
An empty union reaches the required final `_`.

The private typed build follows declaration identity across imported
aliases and rejects private payloads. It still needs an explicit union
type, a single named type per member and a decision on whether a
fallback can hide a private payload. Public `match` continues to handle
Data.

### Priorities after the sixth round

1. Give a local lifetime explanation the source locations of the
   initializer, reassignment and last use. Use those facts to narrow
   the possible inputs for a simple reassignment. Keep the generated
   cleanup and editor report in agreement through cached builds.
2. Check which part of native key tracking generalizes to a second
   table-building function with named arguments. Share call resolution
   across proof consumers before widening the accepted loop shapes.
3. Test imported pattern macros on a larger model. Resolve the subject
   type, improve diagnostic spellings and decide whether an unmentioned
   private payload may reach the fallback without revealing its type.
4. Keep numeric policy changes explicit. Compare target bounds for
   floating-point conversions separately before deciding on any API.

### Verification of the sixth round

On macOS arm64 with Odin `dev-2026-09:a2fb372b7`, the standard compiler
passed 104 ownership tests, 36 tests across the seven `try` suites,
ten native map tests and 16 range tests with memory tracking. The
[generated readers](../experiments/data-integer-ranges/generated/README.md)
passed 12 native, 12 checked and six mixed tests. The driver rejected
28 malformed calls and compared cached imports with fresh compilation.
Width checks ran on the host and WASI wasm32. Linux i386 was checked
without execution.

The [static protocol comparison](../experiments/protocol-candidate/verify.py)
passed in standard and extensions builds. The extensions build also
passed the native slice comparison with memory tracking in debug and
optimized builds. The [pattern driver](../experiments/native-match/typed/README.md)
checked 108 reachability decisions, 15 diagnostics and two capture
lifetimes per build. All three produced identical expansions and Odin
for `Event`.

The [typed macro application checks](../experiments/buildtime/applications/README.md#typed-macros)
passed on pinned copies of Vev, Kimen and Ro Agent Ops. Ro Next passed
17 original tests and two additional tests in each variant. Existing
application ownership warnings remain. The comparisons run in temporary
copies and leave the application repositories unchanged.

The three guide programs printed `true 0 false at [:n]: 256 outside u8`,
`at [:input :samples 0 :level]: 256 outside u8` and `items 7 true`.

Clean source archives passed all 1,492 compiler tests and 33 CLI tests
in each of two configurations, with memory tracking and warnings as
errors. The standard build also passed all 104 focused matrix tests.
The wider build enabled derivation, build calls, extensions, hygiene
and typed macros together.
