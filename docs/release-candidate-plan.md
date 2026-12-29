# Towards a Kvist release candidate

29 December 2026 · Baseline `d6d7e0ee` on `review/kvist-native`

[Design principles](design-principles.md) · [Six consolidation rounds](consolidation-2026-12-29.md) ·
[Original 56 findings](findings-status.md) · [Implementation milestones](implementation-plan.md)

Kvist is a practical Lisp for native software. Keep Odin's representation,
allocators, packages and calling conventions. Use a small set of statically
chosen operations to write expressive programs with predictable costs.
Make an ordinary installation the test of what a programmer can rely on.
The next milestone is a candidate we can evaluate. Versioning and publication
remain separate decisions.

See [the latest results and next priorities](#second-candidate-work) for progress since the baseline.

## Why change the order now?

The standard compiler has explicit signatures, native types and field
access, immutable Data, exhaustive enum cases, `try`, `loop`, `recur` and
direct self-tail calls. It can fuse a transformation saved with `def` or
`let`. At the baseline, the [29 automatic operations](packages.md#core-collections) used
separate capabilities for size, indexing and reduction. Ordinary eager
calls retain their evaluation order and intermediate results. Keep direct
iteration, lookup and indexing available alongside reduction. No implicit
lazy sequences, boxing or dynamic protocol dispatch.

A library can already use [static protocols](protocols.md) with one
explicit constraint, a plain struct, one named method and a scalar result.
Associated types, several requirements, open transformation steps, native
constructor patterns, typed macros and bounded compile-time evaluation
still need qualification. Keep the [experiment inventory](experiment-status.md)
and standard guides distinct.

| Tracked source, physical lines including comments and blanks | Before P52 | P82 | After six rounds |
|---|---:|---:|---:|
| Odin under src/odin/kvist | 80,105 | 82,512 | 84,330 |
| Kvist under src/kvist | 6,672 | 6,672 | 6,797 |
| Kvist under experiments | 11,721 | 15,176 | 16,969 |

The latest six rounds brought real library code into the installation,
including composition, predicates and native map helpers. The growth in
compiler code suggests a question for every new compiler capability.
Which two library uses does it enable and which duplicate decision can
we retire? Line counts alone cannot answer that question.

The [last full run](consolidation-2026-12-29.md#verification-of-the-sixth-round)
passed 1,492 compiler and 33 CLI tests per configuration on macOS arm64.
Of 56 original findings, 10 were verified, 3 resolved by decision, 23
partial, 4 in trials and 16 open. These differ considerably in scope.

### Evidence from applications

A local text survey of 364 Kvist files in Vev, Kimen, Ro Agent Ops and
Ro Next counted roughly 7,022 direct deletes, 5,217 defers and 4,707
for loops. Vev alone had 329 direct arr.into calls. No direct reduce,
transduce or try calls appeared in that selection. This exploratory
sample includes older code and can miss aliases and threading. It tells
us where to try rewrites. It cannot establish adoption or user preference.

Running the [Vev boundary](../experiments/data-integer-ranges/generated/vev/verify.py)
at Vev `2dce405c` with the standard compiler and ownership audit passed.
There were 605 warnings at 396 source positions. Of these 470 were
explicitly conservative. The 420 KVO008 diagnostics included 217 about
field ownership across returns and mutations. KVO003 accounted for 164
(50 conservative), KVO004 for 16 and KVO002 for five. Triage by cause
and inspect the generated cleanup. A warning count is neither a defect
count nor a target to minimize by suppression.

In contrast, [returning a local array view](../benchmarks/agent_changes/borrow/start.kvist)
gave KVO005 with a successful exit from frontend-check, check and check
with audit at the baseline. A proven escape deserves a compilation error.
Never execute the invalid starter.

## Work in priority order

The percentages guide effort across overlapping work. They are approximate.

### A. Shared compiler decisions and lifetimes (30%)

Reject proven escapes from local storage. Keep uncertain origins visible
and distinguish them from errors even when warnings are disabled. Verify
a caller-backed view, an owned copy and a definite local escape together.
Follow the initializer, replacement and last use with source locations.
Share the selected declaration, parameter mapping, substitutions, ordered
result origins and evidence between lowering, cleanup, diagnostics and
tools. Preserve the independent cleanup verifier. Start with a family of
calls such as table builders with reordered named arguments. Compare cold,
warm and edited imports. Keep unknown overloads conservative.

### B. More of core in Kvist (25%)

Prefer ordinary generic functions and source macros. Exercise existing
arr.find-indexed and data.find-indexed against actual index searches
before adding another name. Check early exit, capture, missing results,
source ownership and intermediate allocations. Test any general contract
with more than one representation. Use explicit imports first when
automatic names or costs could surprise existing code.

Candidates include partial, constantly, juxt and fnil, nested lookup and
updates, merge-with, some, not-empty, comparison and sorting, partitioning,
reductions, reduce-kv and resource scopes. Let library needs drive protocol
extensions. For user-defined transformations require clear completion,
early termination and cleanup across consumers. Keep direct loops where
they express the operation best.

### C. Application evidence (20%)

Use pinned temporary copies of representative Vev, Kimen and Ro modules.
Keep the originals untouched. Compare the handwritten loop, existing
library and proposed version on the same inputs. Check absence, early
return, result order, allocations, generated Odin, diagnostics and edits.
Record cases where an abstraction loses. Promote recurring failures to
small reproducible regression tests.

Repeat the [agent exercises](../benchmarks/agent_changes/README.md) with
frozen tools and tasks. Measure time, full session usage, retries, correctness
and readability. The invoice and retry pilots counted source tokens only.
They provide no general language ranking.

### D. Finish language features (15%)

Next examine native match on an imported model, subject inference, coverage,
empty unions and private payloads. Keep native field access and Data
destructuring separate. Then qualify explicit clone semantics, typed
macros for code generation, ordinary Kvist at compile time for values,
and escaping closures with explicit lifetime rules. Keep derive and
build-call as comparison experiments. Evaluate numeric policies such as
floating-point bounds separately.

### E. Everyday tools and delivery (10%)

Prioritize formatting, type inspection and structured diagnostics shared
with the editor. Follow with selectable lint, toolchain inspection, project
manifests and reproducible dependencies. Exercise a clean installation,
external packages, cached edits and the REPL across platforms. Track
[Odin and LLVM together](odin-compatibility.md), retaining the tested pin
until a candidate passes. Align the README, guides and website with the
verified standard installation.

## Before integration

Use a clean source archive and run both standard and combined experimental
configurations with memory tracking. Run installed examples and application
checks separately. Record platform limits and outstanding warnings.
At the baseline the review branch had 45 commits beyond the locally recorded
origin/main. Review commit `9fa0d880` and local main `118eeacb` have identical
trees despite the latter's 473 commits. Preserve the detailed history and
inspect uncommitted main-checkout changes separately before integration.
Keep review commits cohesive. Publishing requires a separate decision.

## First candidate work

The implementation follows the plan above. These are changes since the
baseline. Release qualification remains open.

### What changed for a programmer

- **Local storage.** A proven escape from a local array now fails with
  [KVO005](ownership.md#views-into-local-arrays). The terminal points to
  both the return and the binding. The JSONL REPL provides the same code,
  confidence and two source ranges. Mixed origins remain audit warnings.
  An expression such as `(total (let [ops p.ops] ops[:]))` exposed an
  unsafe assumption in an old test. The generated procedure returned a
  view of its own copy. Move `total` inside the `let` to keep the array alive.
- **Replacement.** A direct deletion followed by a proven fresh allocation
  through a record pointer can keep one cleanup obligation with the caller.
  A view of the old field remains invalid. The [refresh tests](../tests/compiler_result_provenance_test.odin)
  cover explicit cleanup, automatic cleanup, forwarding, prior views,
  conditional execution, descriptor copies and interrupted replacements.
- **Named calls.** Tuple results and native map keys now share argument
  positions. For `(select-keys :keys keys :source scores)`,
  [lifetimes --calls](tooling.md#inspect-individual-calls) can identify
  `keys` as argument one. The [intersection tests](../tests/compiler_map_key_origins_test.odin)
  exercise another table builder, reordered calls, local shadowing and
  an edited imported helper. Arbitrary writes remain conservative.
- **Core.** [find-index](packages.md#core-collections) is the thirtieth
  automatic collection operation. Its [Kvist implementation](../src/kvist/coll/algorithms.kvist)
  needs only reduction and early termination. The compiler registers its
  name. Use the position directly after checking for `-1`. The sentinel
  matches `str.index-of` and the application search. Use `arr.find-indexed`
  or `data.find-indexed` when the element and flag are useful as well.

### What the applications showed

The [alert router](../experiments/core-foundations/index-search/README.md)
passed its original 13 tests. The loop, array helper and generic search
each passed 14 with the additional probe. Four searches allocated nothing
in all three variants. All retained the same 15 ownership warnings. The
original loop was shorter for this caller. The extra capability is the
same search across representations, including reduction-only sources in
the extensions trial. No production application was rewritten.

The [Vev report](../experiments/data-integer-ranges/generated/vev/README.md)
now separates conservative findings and distinct positions. The replacement
reduction went from two false transfer warnings to zero. Its implicit
cleanup variant also passed under memory tracking. The full pinned case
still uses grouped deletes, writes and additional calls. The narrow proof
does not cover that shape. Three new conservative KVO008 findings surfaced
inside scoped argument expressions. Preserve those until the compiler can
explain every return path.

### Priorities for the second candidate

1. Use the [fast result and fallback](../experiments/data-integer-ranges/generated/vev/fallback/main.kvist)
   to relate a named result slot to the field it owns on each exit. Verify
   both returns, the cleanup on a miss and a mixed-ownership control.
   Compare generated Odin and tracked allocations before changing any warning.
2. Trace the storage initializer, reassignment and last use in the local
   lifetime report. Reuse the same facts for error notes and the editor.
   Require proof across every exit before grouping replacements in Vev.
3. Test a second library family on an application edit with captured
   parameters and early termination. Keep the native loop as a baseline.
   Continue imported constructor-pattern trials and the Odin matrix in
   parallel with this work.

### Verification

On 29 December 2026, clean archives passed all 1,499 compiler tests and
33 CLI tests in each of two configurations on macOS arm64 with Odin
`dev-2026-09:a2fb372b7` and LLVM 22.1.8. Both used memory tracking and
Odin warnings as errors. The second enabled derivation, build calls,
extensions, hygiene and typed macros together.

- The [Odin matrix](../scripts/test_odin_matrix.py) passed its 116 focused
  standard compiler tests, tracked suites, cache comparison, editor range
  and REPL recovery checks, reload build and mandatory LLVM discovery.
- The [installer smoke checks](../.github/workflows/smoke.yml) passed
  locally with an optimized CLI, 67 Data tests and 16 core tests. With
  `KVIST_ROOT` unset, lookup found the installed algorithm. The invalid
  starter failed with both locations. The repaired [borrow task](../benchmarks/agent_changes/README.md)
  passed with independent results and tracked cleanup.
- All 11 native map and nine extension library tests passed. The
  [typed macro application checks](../experiments/buildtime/applications/README.md)
  also passed on isolated snapshots of Vev, Kimen and Ro Agent Ops with
  existing warnings. These use different entry points from the standard
  Vev report and alert router comparison above.

This run covers one local Odin distribution and one host. The CI pin,
other targets and publication remain unchanged.

## Second candidate work

29 December 2026 · Compared with `233d5ebe`

### Guarded returns

A fast path can transfer a result to the caller or discard it and try
again. The [ownership analysis](ownership.md#returning-an-owned-field-from-a-fast-path)
now follows the selected slot of a named result and checks that it owns
the same fields as the fallback. Reordering the results or grouping two
independent attempts under one guard preserves the proof.

The [seven Vev variants](../experiments/data-integer-ranges/generated/vev/fallback/README.md)
went from 16 KVO008 warnings to zero and pass with memory tracking.
Generated Odin transfers the array on a hit
and releases it on a miss. The caller cleans up one array either way.
Four unsafe examples still warn and generate no caller delete. Both
stale returns keep the diagnostic at the invalid use. An additional
compiler test passes the address of the local to a destructive helper
in the condition. The proof requires a boolean from the same call, so
that computed condition leaves the warning in place.

The [pinned Vev report](../experiments/data-integer-ranges/generated/vev/README.md)
is byte-for-byte unchanged from the first candidate. It still contains
608 findings, including 423 KVO008. The real producer has early exits of
its own, partial construction and pointer writes. The reduced examples
establish how to use a proven result from such a producer.

Two related cases have [regression tests](../tests/compiler_result_exits_test.odin).

- In the Ukeverk example an empty record and a record holding a borrowed
  title both need no cleanup. Cloning the title on only one path still
  raises KVO008.
- Changing an imported producer from a fresh `(make []int n)` field to a
  view of the input removes the caller's delete. The same test restores
  the first version and verifies cleanup again with a warm cache.

### Following a local through the compiler

[Local lifetime inspection](tooling.md#trace-local-storage) reads the
ownership plan for a file or unsaved buffer. The CLI and Emacs show the
same binding, initializer, reassignment, last tracked read, transfers
and cleanup obligations. The report also shows KVO005 with the storage
origin used by the error note. Checking or building still rejects a
definite local escape. Inspection continues so later procedures remain
visible.

```sh
kvist lifetimes experiments/data-integer-ranges/generated/vev/fallback/main.kvist --locals
kvist lifetimes benchmarks/agent_changes/borrow/start.kvist --locals
```

The first command shows how one binding can have both a transfer and
a delete in source order. The second pairs the escape at 4:5 with the
storage at 2:9. A last read in source order does not establish that the
same read runs on every path.

### First successful result

[Some](packages.md#core-collections) is the thirty-first automatically
available collection operation. The [Kvist implementation](../src/kvist/coll/algorithms.kvist)
uses `reduce` and `reduced`. Its callback returns `[value ok]`, just like
`keep`. It stops at the first success, even for zero, `false` or Data
`nil`. Use `find` for the element and `find-index` for its position.

In [Ro Agent Ops](../experiments/core-foundations/first-success/README.md)
the original loop, `find` and `some` passed the same 21 infrastructure
tests with 33 existing warnings. The original suite leaks under memory
tracking. Separate tracked probes borrow the first segment of a key.
All three searches allocated zero times across a hit, a miss and an
empty input. The loop was shortest for this caller. No production
application changed.

Type inference now preserves a captured string from `strings.split`
and the borrowed result of `strings.split_iterator`. Kimen exposed an
important distinction during testing. Binding `[lines err]` directly
to a split call requests the slice and its optional allocator error.
Binding `[first-line _]` to `lines` reads elements of that slice. Both
uses now work in the same procedure.

### Private pattern comparison

The [imported delivery model](../experiments/native-match/typed/imported/model/delivery.kvist)
tests an enum inside three nested records with aliases and conflicting
local names. Editing the enum with unchanged file size and timestamp
invalidates the caller and points to the affected pattern and field.
The test runs in the patched comparison compiler. Public `match`
continues to handle Data.

### Verification of the second candidate

Clean archives passed 1,508 compiler tests and 33 CLI tests each with
memory tracking and Odin warnings as errors. One used standard settings.
The other enabled derivation, build calls, extensions, hygiene and typed
macros together.

On macOS arm64 with Odin `dev-2026-09:a2fb372b7` and LLVM 22.1.8,
the [Odin matrix](../scripts/test_odin_matrix.py) passed all 125 focused
compiler tests, runtime checks and required LLVM discovery. The installed
CLI passed 67 Data and 21 core tests with memory tracking. Without
`KVIST_ROOT`, lookup located `some` and `find-index` in the installed
package. The local report and check agreed on both KVO005 positions.
All 18 reference tests and nine Emacs tests passed.

The standard compiler passed the 11 native map tests. The combined
experimental build passed the ten library tests and the typed macro
checks against isolated Kimen, Ro Agent Ops and Vev sources. The
[constructor comparison](../experiments/native-match/typed/README.md)
produced identical Event expansion and Odin in three builds, including
the private patched compiler. The new imported cases run only in that
last build. No other operating system or Odin distribution was tested.

### Next priorities

1. Reduce the producer side of Vev's `query-relation-dedupe-typed`.
   Follow the empty result, pointer writes and failed construction
   separately. Test grouped replacements only once every exit can
   account for each field. Keep borrowed and previously released controls.
2. Give the local report branch context for transfers and cleanup. Start
   with the two exits of the same binding above. Check the report against
   generated Odin and the editor after an unsaved edit.
3. Compare cleanup of temporary input buffers in the original backup
   search with a borrowed iterator. Test successful and discarded native
   projections before extending the core library further. In the private
   pattern trial, move the macro itself across the package boundary.
