# Kvist after P82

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

The [first consolidation round](#first-consolidation-round) records what
changed after this review. The measurements below retain the P82 baseline.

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
the [protocol candidate](protocol-candidate.md) as the acceptance test
for the first public subset. Both compilers can inspect the signatures
in a source file. The standard build still rejects user protocols.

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

### What comes next

1. Separate the [proposed protocol subset](protocol-candidate.md#where-to-draw-the-boundary)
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
the protocol method signature. The [protocol candidate](protocol-candidate.md#how-to-check-a-change)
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
