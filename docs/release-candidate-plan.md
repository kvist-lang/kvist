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

## Why change the order now?

The standard compiler has explicit signatures, native types and field
access, immutable Data, exhaustive enum cases, `try`, `loop`, `recur` and
direct self-tail calls. It can fuse a transformation saved with `def` or
`let`. The [29 automatic operations](packages.md#core-collections) use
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

### What to do next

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
