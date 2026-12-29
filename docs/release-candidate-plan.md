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
