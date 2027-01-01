# Towards a Kvist release candidate

Current direction and coordination with Vev are in the [abstractions plan](abstractions-plan.md).

29 December 2026 · Baseline `d6d7e0ee` on `review/kvist-native`

[Design principles](design-principles.md) · [Six consolidation rounds](consolidation-2026-12-29.md) ·
[Original 56 findings](findings-status.md) · [Implementation milestones](implementation-plan.md)

Kvist is a practical Lisp for native software. Keep Odin's representation,
allocators, packages and calling conventions. Use a small set of statically
chosen operations to write expressive programs with predictable costs.
Make an ordinary installation the test of what a programmer can rely on.
The next milestone is a candidate we can evaluate. Versioning and publication
remain separate decisions.

See [the latest results](#ninth-candidate-work) and the
[readiness review](#readiness-review-after-seven-candidates) for progress since the baseline.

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

### Priorities for the third candidate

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

## Third candidate work

30 December 2026 · Compared with `7e5aa159`

### Ownership at both ends of an attempted operation

An empty result can own memory. The [Vev producer](../experiments/data-integer-ranges/generated/vev/producer/main.kvist)
allocates two fields even when the status is false. Skipping the attempt
returns that empty value. Failing after a partial fill also leaves a
second value to release. Success transfers the filled value.

The previous compiler reported three KVO008 warnings at the final
callers. Removing the explicit release of the partial result exposed a
second problem. The lifetime report identified two necessary cleanups,
but the generated procedure performed neither. Memory tracking found
both leaked allocations.

The return analysis now verifies all exits, including stores through
a pointer to the partial record. It enables the cleanup plan for that
exact binding. The [tracked comparison](../experiments/data-integer-ranges/generated/vev/README.md#check-the-producer-and-grouped-replacements)
checks explicit and automatic cleanup, generated code and both guarded
paths. A separate three-field replacement went from seven warnings to
zero. It allows a different write order when all deleted fields receive
independent fresh buffers before control can leave the block.

The original Vev contact boundary still produces the same 608 warnings
at 399 positions, 473 conservative. Its report matches the previous
candidate byte for byte. The full producer uses a nested destructor and
the full reset transfers a local buffer. Keep both outside the new proof.

### Reading a branch in the editor

[Local lifetimes](tooling.md#trace-local-storage) keep the same nine
columns. In the final column a transfer can end with `[hit? at 15:11 true]`
and a delete with `[hit? at 15:11 false]`. A join retains only shared
conditions. Emacs displays the branches from the current buffer even
when the condition or the binding has moved since the last save.

Vev's directory import and direct file inspection exposed a difference
in package context. Without a package entry point the file lacks the
`arr` import from a sibling and reports an owned argument at 940:62.
Adding a package entry point to the temporary copy made the original
source inspectable. The report showed 1,209 events, 840 with branch
context. All five fields deleted on line 701 transfer on line 703 on
the opposite branch. This verifies the explicit operations in Vev.
It does not establish that Kvist can infer its entire destructor.

A separate identifier regression now compiles `(defn- foreign [] -> int 3)`
using the existing Odin keyword escape. The Kvist name stays `foreign`.

The [three-file alias case](../tests/compiler_package_identity_test.odin)
exposed a restriction in branch inference. The API returned `m.Stamp`
and re-exported it as `Revision`. The check for matching branches
followed enum aliases only. It now follows ordinary aliases in either
order and still diagnoses a distinct type. The example runs with both
the original type and the re-exported constructor.

A second Vev reduction named a slice mutator `release`. Its only
statement was `(set! items[0] 0)`. The ownership graph recorded a
delete and reported KVO003 on the next read. A visible one-argument
helper that only writes individual elements of a scalar slice can now
disprove the name heuristic. A real delete combined with `:defer`
still fails before code generation. Forwarding calls and opaque bodies
remain conservative.

### Native projections and private patterns

The [Ro backup search](../experiments/core-foundations/first-success/README.md)
exposed a leak in `(get (strings.split s ":") 0)`. For `"a:b"` the old
compiler left 32 bytes per call. The new compiler copies the selected
descriptor and releases the temporary array. The returned text still
borrows the input. Returning a view into a temporary clone is rejected.

Across a hit, miss and empty input, the loop, `find` and `some` each
allocated and freed three arrays with the original parser. With a
borrowed split iterator, all three allocated zero times. These counts
measure the parser choice. Each version of the application passed 21
tests with 33 existing warnings. The full application suite still has
separate leaks. Only the isolated allocation probes ran under tracking.

For [rejected native results](ownership.md#rejected-native-results),
`some`, `keep` and `keep-indexed` can now release proven fresh dynamic
arrays of plain elements. Successful owned values remain the caller's
responsibility. The tests share one specialization between callbacks
that allocate, borrow or do both on different exits.

The [private constructor trial](../experiments/native-match/typed/README.md)
moved the planner into a separate macro package. It follows real field
declarations from the caller, resolves private helpers in the planner
and rejects fabricated access to other packages' private declarations.
Changing a private helper with the same file size and timestamp refreshes
the caller. The trial remains confined to a patched compiler. Public
`match` still handles Data.

### Verification of the third candidate

Clean archives of the standard compiler and a build with derivation,
build calls, extensions, hygiene and typed macros enabled together
each passed 1,519 compiler tests and 33 CLI tests with memory tracking
and Odin warnings as errors.

The [Odin matrix](../scripts/test_odin_matrix.py) passed 136 focused
compiler tests, LLVM discovery and its runtime checks. This used macOS
arm64, Odin `dev-2026-09:a2fb372b7` and LLVM 22.1.8. Other toolchains
and operating systems were not tested.

The optimized installation passed 67 Data and 24 core tests with
memory tracking. The keyword, alias, distinct and slice-mutation
examples also ran against that installation and both clean builds.
All 18 reference and ten Emacs tests passed. The standard build passed
11 native map tests and the combined build passed ten extension library
tests. The typed macro checks passed on staged Vev, Kimen and Ro Agent
Ops sources with existing warnings. The private pattern trial generated
identical Odin for the local and imported macro. No application checkout
or system installation was modified.

### Priorities for the fourth candidate

1. Follow the populated local buffer through the real Vev column
   conversion. Prove the move and invalidate old views before extending
   grouped replacement. Separately check destruction of nested typed
   columns on a failed append. Compare the original report by location
   and keep counterexamples for accepted and borrowed storage.
2. Make package context visible in inspection. Compare the real
   directory import, direct file and unsaved buffer before deciding
   whether tooling needs an explicit package entry point. Reuse the
   same per-parameter evidence for cleanup, diagnostics and inspection.
   Start with one helper that clears elements and consumes a different
   parameter.
3. Test the same allocating and borrowing projections through saved
   transformations and early termination. Keep ownership of successful
   elements explicit. In the separate constructor trial, check subject
   inference through a re-exported alias, and whether a wildcard can
   safely ignore a private payload.

## Fourth candidate work

30 December 2026 · Compared with `ee112298`

### Moving a column into an existing record

Vev converts a column by building an array, populating it with a loop,
then replacing the old fields as a group. The compiler now recognizes
the move of that one local. It checks the allocation, the fill, the
destination and the absence of later uses. A borrowed, captured, shared,
deferred or previously released buffer does not qualify. Reading the old
view after replacement still produces a diagnostic.

The [reduced conversion](../experiments/data-integer-ranges/generated/vev/replacement/moved/main.kvist)
went from 14 warnings and 64 leaked bytes to zero of each. The separate
[nested test](../experiments/data-integer-ranges/generated/vev/producer/nested/main.kvist)
checks the explicit destructor after a failed append, on success and
when construction is skipped. The compiler still needs that destructor
to release each inner array before its container.

Tracking the reader of the old column also exposed a compiler crash.
The list of declarations consulted during emission could outlive the
temporary allocator used by an individual proof. The compiler now keeps
those names alive until it copies them to the package cache.

### Which argument is consumed?

The [mixed helper](../experiments/data-integer-ranges/generated/vev/mixed/main.kvist)
writes an element of one buffer and deletes another. Positional calls
previously lost the first buffer's automatic cleanup. The old compiler
leaked two 16-byte arrays across the three calls. Only the fully named
call preserved the first buffer's cleanup. All three pass under tracking
with the new compiler.

All three call styles now select the actual parameter before using a
cleanup name as evidence. The compiler reports the second buffer as
deleted and releases the first at the caller. Tests check the emitted
cleanup, the local report, an edit to the imported function body and
passing the same buffer to both parameters. This proof covers direct
writes to elements of scalar slices and dynamic arrays.

### Inspecting an imported directory

```sh
kvist package-context src/vev/query_resident_rule_memo.kvist
kvist lifetimes src/vev/query_resident_rule_memo.kvist --locals --directory
```

The first command explains why checking the file directly misses the
`kvist:arr` import in `core.kvist`. The second uses the directory's
package context. It requires all Kvist files there to declare the same
package. The [Vev driver](../experiments/data-integer-ranges/generated/vev/verify.py)
can now verify the five deletes and five transfers on the original
files without writing an entry point. Inserting two lines in an unsaved
buffer moved the binding, the guard and both sets of operations by two
lines. All 1,209 events kept the original source path.

[Emacs](tooling.md#inspect-package-context) shows package context with
`C-c g p`. Use `M-x kvist-directory-inspection-mode` for that buffer.
The flag also works with `requirements`. Compilation, lookup and the
call report keep their existing file selection.

### Saved transformations and borrowed callback inputs

A saved `(def positive-rows (keep project-row))` previously leaked
eight bytes on a rejected allocation before `(take 1)`. Both inline
and saved [native projections](transforms.md#native-buffers-returned-by-keep)
now release rejected fresh buffers. The tests also cover downstream
rejection, scalar reduction, early termination and iterator disposal.

The caller owns successful buffers delivered to a collection or a
transformed loop. A scalar reducer borrows its input. Deleting it
through a local alias previously passed validation and could cause a
double delete. The compiler now rejects direct and sequential `let`
aliases that are consumed. Pointer aliases, mixed ownership and
non-scalar mappings that may retain a view still need explicit care.

### Private constructor trial

The [patched compiler](../experiments/native-match/typed/README.md#inferring-a-declared-subject-in-the-private-compiler)
can infer a direct parameter's type through a re-exported union alias.
The Kvist planner only inspects variants explicitly named by the
caller. A final wildcard can therefore handle a private payload without
revealing it. A wildcard-only match still evaluates the subject once.
The trial rejects a shadowed subject and explicit access to a private
payload. The public language and Data `match` are unchanged.

### What changed in the application report

The [pinned Vev comparison](../experiments/data-integer-ranges/generated/vev/README.md#after-transferring-a-populated-column)
uses the same source and contact boundary as the previous candidate.
Matching each location, message, category and conservative flag found
48 removed warnings and no additions. All changes were at three
locations each in `query_input.kvist` and `query_relation.kvist`.

| Diagnostic | Previous | Current |
|---|---:|---:|
| KVO002 unreleased local | 5 | 5 |
| KVO003 use after transfer | 164 | 128 |
| KVO004 overwritten before cleanup | 16 | 16 |
| KVO008 automatic cleanup unproven | 423 | 411 |
| Total | 608 | 560 |
| Conservative subset | 473 | 437 |
| Distinct source positions | 399 | 393 |

One remaining KVO002 at `query_input.kvist:268:22` merits attention.
A [loop reduction](../experiments/data-integer-ranges/generated/vev/README.md#a-remaining-warning-about-the-final-work-array)
leaked the last work array with both zero and two iterations. Deleting
the final array after copying its elements fixed both cases. Retain this
diagnostic. The original application was neither changed nor measured
for this specific leak.

### Verification of the fourth candidate

Clean standard and combined experimental builds each passed 1,528
compiler tests and 33 CLI tests with memory tracking and Odin warnings
as errors. The combined build enabled derivation, build calls,
extensions, hygiene and typed macros together.

The [Odin matrix](../scripts/test_odin_matrix.py) passed 145 focused
compiler tests, the runtime checks and LLVM discovery. This covered one
macOS arm64 host with Odin `dev-2026-09:a2fb372b7` and LLVM 22.1.8.
The optimized installation passed 67 Data and 24 core tests plus the
mixed buffer test. Package selection and the directory lifetime report
also worked there. All 20 reference and 11 Emacs tests passed.

Both builds passed the 22 tracked transform exit tests. The combined
build passed 33 reduction-only and ten extension library tests. The
standard build passed 11 native map tests. Isolated Vev, Kimen and Ro
Agent Ops application checks passed with existing warnings. The patched
pattern trial passed both local and imported subject tests and the
three builds agreed on Event expansion and generated Odin.

### Priorities for the fifth candidate

1. Investigate the 40 remaining KVO003 warnings on `after` at just
   three sites in Vev's `transaction_validate.kvist` (178, 831 and
   987). A connection stores the database and the transaction report
   also refers to it. Distinguish a borrowed snapshot from a second
   owner. Check the replacement and listener lifetimes before changing
   the compiler or suggesting an application edit.
2. Trace repeated assignments in the local report. Show which
   allocation survives the final iteration and where a reported
   transfer went. Compare the five outstanding KVO002 sites and the
   empty arrays overwritten in `pull.kvist` with tracked reductions.
   Preserve the difference between inspecting a file and its directory.
3. Follow a projected row through a non-scalar mapping. Compare a
   borrowed slice, a structure that retains a view and a fresh copy,
   including early exit. Keep the public collection API stable until
   callers can tell which results they own. In the separate constructor
   trial, test lexical shadowing before extending subject inference.

## Fifth candidate work

30 December 2026 · Comparison with `8e1e8668` and pinned Vev `2dce405c`

### What the application actually owns

The [transaction experiment](../experiments/data-integer-ranges/generated/vev/snapshot/README.md)
reproduces all 40 KVO003 warnings on `after`. The connection holds the
new database. The live report refers to it. In the temporary copy,
installing the value first and reading it through `conn^.db` removed
exactly the 40 warnings. Resetting a populated connection still leaked
nine allocations. Moving the old DB directly into the report instead
of cloning it removed those leaks on the same-data test. The second
change left the diagnostic report identical.

The lifetime of a report depends on what it contains. A later report
can release the containers a previous report still references. A
queued listener has independent containers. In the [unrelated data
test](../experiments/data-integer-ranges/generated/vev/snapshot/README.md#reset-to-unrelated-data)
the listener and the connection shared payloads with the input, including
a vector and a string inside that vector. The test compared live addresses
before cleanup. A deep copy of the log allowed the original input to be
fully released before reading the new state. That cost and the handling
of overlapping histories belong in the application contract. A compiler
exemption for storing and then returning the same value would also
silence the test where both parties claim ownership.

The [tuple experiment](../experiments/data-integer-ranges/generated/vev/binding/README.md)
found a second layer of ownership in `bind-input-pattern`. Across five
tests the original leaked seven allocations. Freeing only the final
`current` descriptor cleared KVO002 and left four leaks. Releasing the
old candidates' items inside the loop with `delete-bindings-shallow`
cleared those four. The final rows still own the arrays they take from
the last iteration. These are controlled edits to temporary archives.
The Vev checkout is unchanged.

### Following a local through a loop

[Local inspection](tooling.md) now traces possible origins through
back edges and reports a destination when the source identifies one.
In Vev, `current` starts at 268:30 or comes from 271:39 through the
assignment at 277:36. The transfer of `next-current` points to
`current` at 277:28. KVO002 appears on the binding and KVO004 at the
write. Both come from the same cleanup plan as the compiler warnings.
The CLI keeps its nine columns. Emacs can inspect an unsaved edit with
the directory package in scope.

A new [storage fact](ownership.md#reassigning-a-dynamic-array)
distinguishes a fresh zero-capacity descriptor from a buffer with
reserved space. It leaves liveness and scheduled cleanup intact.
The compiler also recognizes deferred helpers that unconditionally
delete a selected array parameter after an element loop. A cache check
switched the released parameter of an imported helper without changing
file length or modification time. The warning followed the other
argument on both cold and warm runs.

| Vev contact report | Previous | Current |
| --- | ---: | ---: |
| KVO002 unreleased local | 5 | 1 |
| KVO003 use after transfer | 128 | 128 |
| KVO004 overwritten before cleanup | 16 | 2 |
| KVO008 automatic cleanup unproven | 411 | 411 |
| Total | 560 | 542 |
| Conservative subset | 437 | 439 |
| Distinct positions | 393 | 375 |

Comparing each location, code, message and confidence found 18 removals
and two changes to conservative KVO004 at `pull.kvist:230` and `:233`.
Separate `when` conditions make the earlier write uncertain. The sole
remaining KVO002 points to the tuple code above. See the [four
reassignment tests](../experiments/data-integer-ranges/generated/vev/README.md#reassignment-and-live-reports).

### Borrowed rows and independent copies

[Saved transformations](transforms.md#mapping-a-temporary-row) now carry
the owner through a borrowed slice or a record with one slice and plain
fields. A proven independent copy can replace it. The pipeline frees the
previous buffer and any rejected copy. The caller takes the copies that
reach the collection. A loop can read a borrowed view during the
iteration. Collecting the view after its temporary owner would disappear
produces a diagnostic. The first two new tests leaked nine and eleven
allocations respectively at the baseline. They now pass with tracking,
including early exit. Mixed returns and opaque calls still need explicit
lifetime management.

The [private constructor trial](../experiments/native-match/typed/README.md#inferring-a-declared-subject-in-the-private-compiler)
can follow an annotated parameter into nested simple bindings. It checks
the source call and declines inference across shadowing, another function,
a loop or a local alias. Both local and imported planners pass. This
adds no public form or dispatch mechanism.

### Verification of the fifth candidate

The standard and combined experimental builds each passed 1,534
compiler tests and 33 CLI tests with warnings as errors and memory
tracking. Each also passed 25 tracked transform exit tests and the four
array cases. The combined build enabled derivation, build calls,
extensions, hygiene and typed macros. Its reduction-only and extension
library runs passed 33 and ten tests respectively.

The [Odin matrix](../scripts/test_odin_matrix.py) passed 151 focused
compiler tests, native runtime checks and LLVM discovery on macOS arm64
with Odin `dev-2026-09:a2fb372b7` and LLVM 22.1.8. The ownership property
suite passed 750 checks across 15 properties with no discards.
The optimized installation passed 67 Data tests, 24 core tests, the
mixed buffer case and four reassignment tests. It printed both origins
of the work array and the transfer destination. All 21 CLI reference
tests and 12 Emacs tests passed.

The isolated Vev, Kimen and Ro Agent Ops checks passed with existing
warnings. The binding and snapshot comparisons also verified the
expected failures in the original application code. All three pattern
builds agreed on the Event expansion and generated Odin.

### Priorities for the sixth candidate

1. Use the five binding cases to test whether the compiler can distinguish
   the array, each row's own buffer and borrowed payloads. Start with an
   inspection that shows what a shallow delete leaves behind. Check
   nested tuples and collection patterns before trying to automate any
   element cleanup. An element moved into the result must survive.
2. Investigate the 44 KVO008 warnings at `db_read_source_query.kvist`
   lines 686 and 870. Both calls return a relation, statistics and a
   flag. Compare the fallback and successful exits. Determine which
   fields can really require cleanup and how many distinct decisions
   the programmer must make. Keep a report per field available for tools.
3. Exercise saved transforms whose final reducer keeps a view in its
   accumulator. Compare a caller-owned input, a temporary projection and
   an explicit copy through direct iteration and a static reduction
   adapter. Keep the rules shared across consumers. In the private
   pattern trial, test a parameter's identity across generated bindings
   before admitting more subject expressions.

A change to Vev's reset or listener contract needs an application-level
decision on whether payloads move, remain borrowed or are copied. Keep
the isolated comparisons available while that decision is open.

## Sixth candidate work

30 December 2026 · Compared with `b51c71b3` on `review/kvist-native`

### What a shallow delete leaves behind

[`kvist lifetimes --locals`](tooling.md#trace-storage-inside-an-array)
can now show how a copied row shares storage with its source. In Vev's
binding loop the answer depends on which iteration you're looking at.
Replacing an old candidate loses its item buffer unless the loop releases
it. Copying a surviving row into the output leaves the output using that
buffer. Deleting the outer array is enough at that point.

The new `element-storage` rows preserve the nine TSV columns. The first
implementation follows direct loops, whole rows appended to another
array and visible cleanup helpers. It reports shared storage and the
effects of a shallow delete. A shared address alone cannot tell Kvist
who must free it. No recursive cleanup was added.

The [binding experiment](../experiments/data-integer-ranges/generated/vev/binding/README.md)
checks the report before and after edits to an archive of Vev
`2dce405c`. Five original cases went from seven leaks to four to zero.
Seven more cases cover nested tuples and collections.

| Change to the archive, cumulative | Leaks in the seven cases |
| --- | ---: |
| Original application | 21 |
| Release the final array | 16 |
| Release the item buffers of superseded rows | 3 |
| Visit sets in the shallow container cleanup | 0 |

The last three allocations were two set buffers and a vector inside a
set. A caller-owned string inside the vector remained readable after
cleanup. The only warning that disappeared in either run was KVO002
at `query_input.kvist:268:22`. The application changes are confined to
the experiment. Check who owns nested containers at other Vev call
sites before applying the same cleanup there.

### Why a music query looked like a destructor

Both calls at `db_read_source_query.kvist` lines 686 and 870 produced
warnings about the 22 fields of the input query. A projection further
down the call chain had `release` in its name, referring to a music
release. Kvist inferred cleanup from the name. The compiler now checks
for visible, read-only uses of a by-value record, including measurements,
indexing, iteration and a call through a visible predicate. A delete,
an address escape, a shadowed operation or an opaque call can block
that proof.

The [two-exit example](../experiments/data-integer-ranges/generated/vev/relation/README.md)
lost four allocations when automatic cleanup was needed. It now passes
memory tracking with and without an explicit defer. Vev already had
the right defer. Its direct import produced byte-identical Odin and
went from 539 to 495 warnings.

For the full application contact, the count went from 542 to 498 at
373 positions, with 395 conservative warnings. Comparing location,
category, message and confidence showed exactly 44 KVO008 removals
and no other changes. Each remaining field is still available separately.

### Reducing a view or keeping a copy

A saved transform can pass a view into a reducer. When the reducer
returns its accumulator unchanged or keeps an independent copy, Kvist
can release the temporary projection. When it keeps the view itself,
Kvist rejects the escape from temporary storage, including through
`reduced`. A view into caller-owned storage still depends on that
storage. The same analysis covers ordinary iteration, `defiter` and
a static `Reducible` adapter. The regression cases exposed eight leaks
on the ordinary and iterator paths and one on the reduction-only path
in the previous compiler. All nine are gone.

A [scalar reducer parameter](transforms.md#passing-a-reducer-as-an-argument)
now works directly in `transduce`. A local `choose` that returns the
first element correctly yields 4 even if a package procedure called
`choose` would return the initial 9. Kvist captures the parameter once.
The callback can require an indirect call. Selection of the source and
transform remains static. An opaque callback signature cannot establish
whether the callback retains a buffer.

The [private pattern trial](../experiments/native-match/typed/README.md)
asks for the subject type in the caller's scope before introducing a
fresh binding. Generated parameters with matching and unrelated names
both work with an explicit type. Both are rejected when inference would
need to guess the identity of a generated binding. The three builds
still agree on the Event expansion and generated Odin.

### Verification of the sixth candidate

The standard and combined experimental builds each passed 1,541 compiler
tests and 33 CLI tests with warnings as errors and memory tracking.
Both ran the guide example and 28 tracked transform tests. The
experimental build also passed 35 reduction-only and ten extension
library tests. The optimized installation passed 67 Data, 24 core,
one mixed buffer and four reassignment tests, and printed the new
storage observations. All 23 CLI reference and 12 Emacs tests passed.

The [Odin matrix](../scripts/test_odin_matrix.py) passed 158 focused
compiler tests, runtime checks and LLVM discovery on macOS arm64 with
Odin `dev-2026-09:a2fb372b7` and LLVM 22.1.8. All 750 ownership checks
across 15 properties passed without discards. Vev, Kimen and Ro Agent
Ops passed the isolated checks with existing warnings. The separate
snapshot comparison still distinguishes 40 warnings about the order
of owners from nine leaks on reset. The listener and reset contracts
remain application decisions.

### Priorities for the seventh candidate

1. Follow the 21 KVO008 at `index_storage.kvist:2824:34`. Check what
   `shared-write-state-from-shared-snapshot-metadata` takes from the
   snapshot. Compare the failure path that deletes it with the success
   path that stores it in `Shared-Conn`. Test a real transfer alongside
   any new proof of borrowing.
2. Compare `bind-input-pattern` and `db-read-source-bind-input-pattern-owned`.
   Their signatures agree, but the second can make independent copies of
   nested payloads. Show the evidence for a copy or a borrow in the
   lifetime report wherever the procedure body establishes it.
3. Exercise ordinary function parameters in saved mapping and filtering
   steps with the same shadowing and evaluation checks as reducers.
   Start with scalar inputs. Preserve static source selection and keep
   borrowed results dependent on a visible body or an explicit contract.

## Seventh candidate work

30 December 2026 · Compared with `7a14237a` on `review/kvist-native`

### What the three investigations established

**Conditional destruction.** Vev's snapshot metadata reader borrows the
input. The caller deletes it on failure and stores it on success.
The 21 field warnings belong to the failure branch. Seven records
have three buffers each. Their destructors release storage only when
a manual reference count reaches zero. A compiler cannot infer the
reference-counting contract from an integer comparison.

KVO008 now points to the [cleanup condition](ownership.md#when-cleanup-depends-on-a-condition)
when the body supplies evidence. This note can cross package files.
It explains one path. The cleanup plan still suppresses an unsafe
second delete, while the value analysis keeps the possibility that
the storage survived. A retained handle can therefore remain usable.
The [three runtime cases](../experiments/data-integer-ranges/generated/vev/reference-count/README.md)
cover failure, successful transfer and a shared page.

This investigation also exposed a silent leak. Suppose `dispose`
deletes the dynamic array `p.xs` in a record passed by value.

```clojure
(defn maybe [stop: bool p: Page]
  (when stop (return))
  (dispose p))
```

The old compiler inferred unconditional consumption through the
forwarder. A caller that creates a page and just calls `maybe` leaks
one allocation when `stop` is true. The compiler now reports KVO008
at the call with a note at `stop`. The program still has to decide
who releases the page. Disposing on both exits passed memory tracking.
[Controls](../tests/compiler_aggregate_handoff_test.odin) distinguish
a direct field destructor from a procedure that stores the record
in another collection. This refinement covers an untouched record
passed to a visible final call that directly deletes fields.

**Copies and loans.** [Two Vev builders](../experiments/data-integer-ranges/generated/vev/binding/README.md#compare-the-two-builders)
have the same signature. Both allocate an item array. One appends
whole rows and shares their payloads. The other rebuilds the nested
array in the vector, map and set branches and returns its input in
the fallback. `kvist lifetimes --locals` can now show this difference
at a call or append. A change of body with an unchanged signature
updates the report, including in an unsaved buffer. These observations
do not add automatic destruction.

**Reusable transforms.** Ordinary scalar function parameters now work
directly with `map`, `filter`, `remove`, `take-while` and `drop-while`.
A [saved local transform](transforms.md#save-a-step-with-a-local-function)
captures the chosen function at definition. Reusing it with empty
and nonempty inputs evaluates the factory once. Later shadowing
preserves the captured value. The tests include a change from `int`
to `i64`, early exit, generated name collisions, direct loops, `defiter`
and static reduction adapters. The ordinary callback may be indirect.
Borrowed buffers still need visible lifetime evidence.

### Moving more work into Kvist

[`merge-with` and `reduce-kv`](packages.md#combining-and-folding-native-maps)
are ordinary generic procedures in [kvist.core](../src/kvist/core/maps.kvist),
available through an explicit import. They use the callback-first
order of their Data counterparts. A collision calls the combiner
once and stores the left key. A zero value is present. The native
fold needs no entries array. Its scalar measurement recorded zero
allocations. Map iteration order remains unspecified.

The useful test of the abstraction was a pipeline that folds a
temporary merge. The previous compiler rejected the owned argument.
Kvist now checks the selected consumer's body for direct iteration
by value before releasing the table. This reuses the analysis of
record readers. An opaque call, write, address escape or borrowed
result keeps the explicit binding requirement. A same-size edit
to the imported consumer invalidates the proof.

### Application evidence

The [full Vev report](../experiments/data-integer-ranges/generated/vev/README.md#reading-the-seventh-candidate-report)
still has 498 warnings at 373 positions. All categories, source sites
and messages match. Twelve KVO003 changed from definite to conservative.
Sixty KVO008 now identify ten distinct conditions. The direct import
keeps 495 warnings and byte-identical generated Odin. The two snapshot
conditions account for three and eighteen fields respectively.

Both binding drivers verified the original storage paths and the
temporary application fixes. Five cases went from seven leaks to zero
and seven nested cases from 21 to zero. The snapshot comparison still
separates 40 ownership warnings from nine allocations lost on reset.
These application edits exist only in isolated archives.

The [Ro Next comparison](../experiments/core-foundations/native-maps/profiles/README.md)
passed the original 17 tests and four projection cases. On the
16-profile input, indexing reduced visits from 136 to 16 but raised
peak bytes from 6,440 to 7,400. Finding just the first profile took
one visit with a scan and three with the index. Keep the scan for a
single query. The Kimen, Ro Agent Ops and Vev checks passed with
existing warnings, including the same-size cached edit.

### Verification of the seventh candidate

Both clean archives passed 1,551 compiler and 33 CLI tests each with
Odin warnings as errors and memory tracking. The second configuration
enabled derivation, build calls, extensions, hygiene and typed macros.
Both passed 32 transform exit tests and printed 7 and 14 for the two
new guide examples. The combined build passed 36 reduction-only cases
and ten extension library cases. The three private pattern builds
agreed on expansion and emitted Odin. All 750 ownership checks passed
across 15 properties with zero discards.

The [Odin matrix](odin-compatibility.md#checking-an-installation)
passed 168 focused tests, runtime suites, REPL, nREPL, reload and
required LLVM discovery on macOS arm64 with Homebrew Odin
`dev-2026-09:a2fb372b7` and LLVM 22.1.8. The reference suite passed
23 Python and 12 Emacs tests. A clean optimized installation passed
67 Data, 24 core, 32 transform, 18 native map, four reassignment and
one mixed-buffer test. It resolved library definitions inside the
installation and rejected a local view with its source location.
Linux smoke now invokes the same script.

The compiler and generated objects passed header and type checks for
Linux amd64 and arm64, Windows amd64 and macOS amd64 and arm64. Only
macOS arm64 ran the native tests here. CI, the August pin and the
other Odin distributions were not rerun in this comparison.

## Readiness review after seven candidates

The three investigations above have reached their acceptance checks.
The standard surface is ready for application review. Keep the public
release decision open. In particular, a clean build does not prove that
Kvist can manage arbitrary resource protocols. Manual reference counts,
shared descriptors and listener ownership still require application
contracts. The experimental features remain separate.

From `d6d7e0ee` to this tree, tracked Odin under `src/odin/kvist`
grew from 84,330 to 86,942 physical lines. Kvist under `src/kvist`
grew from 6,797 to 6,849. Of the 2,612 additional Odin lines, 859
belong to the four files for local lifetime reports. These counts
include tests embedded in source, comments and blanks where present.
The two new map operations took 26 lines of Kvist. Integrating a
temporary table exposed a compiler decision about the consumer.
That distinction points to the next architectural work.

### Decisions for the next milestone

1. **Share the evidence for a call.** Start with the existing
   [resolved calls](../src/odin/kvist/resolved_calls.odin), parameter
   mapping and ownership facts. Today the tools recognize builder
   bodies, cleanup inspects parameter use, and temporary handling
   separately selects a consumer. Have one query record the selected
   declaration, argument slot, affected storage path, condition and
   source location. Preserve an unknown result for incomplete evidence.
   First replace two existing decisions on the same family of calls.
   Keep the independent cleanup verifier. Require unchanged emitted
   Odin and matching CLI, editor and cache results before generalizing.
2. **Validate on a small set of distinct ownership decisions.** Keep the
   borrowed and rebuilt Vev rows, one temporary map fold, a conditional
   destructor and a transfer into a collection as controls. At
   `edn_text.kvist:2912` the same string is appended to two arrays and
   only the ownership list deletes it. At `query_dispatch.kvist:443`
   the owner of the empty database crosses a query call. Reproduce
   both independently and test an actual invalid transfer alongside
   each. The 498 warnings include 90 definite KVO003 at 33 positions
   and one definite KVO002. Forty of those KVO003 already come from
   three transaction sites. Triage by behavior before changing severity.
3. **Qualify the standard installation on the supported toolchains.**
   Repeat the native installation, REPL and application checks with the
   CI pin and candidate toolchain. Keep cross-compiled objects separate
   from native results. Inspect main's local changes and review the
   compact history before integration. Publishing and an Odin pin change
   still need separate decisions.

Defer additional automatic names, broader runtime callback contracts
and promotion of the private pattern syntax until these checks have a
stable baseline. Keep the generic procedures available today through
explicit imports. No application migration depends on choosing a new
language form.

## Eighth candidate work

30 December 2026 · Compared with `6e2d76d7`

### A shared decision at the call site

Consider a call that passes a buffer by name, after another argument.
The compiler needs the position of the value in the source for a
diagnostic and the position of the parameter in the declaration for
its ownership contract. Those positions can differ.

[Resolved arguments](../src/odin/kvist/resolved_calls.odin) map each
value to its selected declaration and parameter, retaining the source
span. A keyword label has no parameter of its own. When a callback or
overload has no known target, the source position survives and the
contract stays unknown. The mapping lives only for the current form
and specialization.

[Storage analysis](../src/odin/kvist/call_storage.odin) uses this mapping
to ask what happens to an argument or one of its fields. Array cleanup
and local inspection now use the same evidence for a destructor.
Conditional field deletion carries the guard back to the caller.
A temporary map can be released after a fold when the consumer is
known to read it. Taking ownership alone does not establish deletion.
The separate cleanup verifier still checks the generated decisions.
This covers specific call families. Builder recognition and general
alias analysis remain separate.

[`lifetimes --calls`](tooling.md#inspect-individual-calls) now accepts
the same directory and unsaved source options as `--locals`. The
[comparison with the previous compiler](../experiments/call-evidence/README.md)
checks generated Odin, source maps, diagnostics and lifetime reports.
It also edits an imported body without changing file size or timestamp,
then checks that the result changes from 9 to 10.

### Two Vev ownership decisions

The [reproductions](../experiments/data-integer-ranges/generated/vev/call-ownership/README.md)
use Vev `2dce405c`. The direct import has 495 warnings. The contact
fixture has 498. Compare each variant with its own baseline.

* At `edn_text.kvist:2912` two arrays refer to the same string. Only
  one list frees it. The one-array variant removes three KVO003 warnings
  and passes the same four application tests. A reduced test exercises
  both storage paths under memory tracking.
* At `query_dispatch.kvist:443`, `source-db-lookup` can return the input
  database on either exit. Replacing those returns with empty records
  removes exactly 13 KVO008 and six conservative KVO003 warnings. This
  changes query semantics and is a compile-only control. The separate
  warning at line 444 follows the array stored in `empty.datoms`.
  Changing which handle is used for cleanup isolates that warning.

Both examples have a negative control that uses storage after release.
Both produce definite KVO003 and are never executed. All variants run
in temporary copies. The upstream applications are unchanged.

### Verification and integration

* Standard builds and builds with all five experimental switches each
  passed 1,553 compiler tests and 33 CLI tests with memory tracking.
  All 750 checks of 15 ownership properties passed, as did 24 CLI
  reference tests and 12 Emacs tests.
* The [direct Vev import](../experiments/data-integer-ranges/generated/vev/relation/verify.py)
  produced identical Odin (4,470,361 bytes) and identical diagnostics
  on cold and warm builds with both compilers. The contact report still
  contains 498 warnings at 373 positions, 407 conservative. The
  [nested storage test](../experiments/data-integer-ranges/generated/vev/binding/README.md)
  reproduced 21, 16, three and finally zero leaks in successive copies.
  All seven corrected cases passed. These are tests of application edits.
* The [Odin recheck](odin-compatibility.md#recheck-after-sharing-call-analysis)
  covers isolated installations, Ro Agent Ops, Kimen, Vev and five
  cross-compilation targets. The August archive still lacks support
  for the mandatory incremental LLVM test. The Homebrew 2026-12a build
  passed it.
* Local main at `118eeacb` still has the tree of review commit `9fa0d880`.
  All ten modified documentation files and the two untracked sources
  (`docs/design-principles.md` and `examples/collections/paid-total.kvist`)
  match their exact contents at `d57bc523`. Keep the working files
  intact. Recheck them before any integration. This comparison excludes
  local build products and investigation files.

### What to tackle next

Follow a returned alias through the immediate caller. Start with the
small DB lookup. Prove when both branches merely read the returned
record, then test a caller that stores it, one that deletes an index
through it and one that returns it again. Check named arguments and
both exits. A later use after a real release must still be diagnosed.
An unresolved call must still be conservative. Only then measure the
effect on the 19 Vev warnings. Their disappearance in a modified query
does not by itself justify suppressing them.

Keep collection transfers separate. A string appended to two arrays
needs evidence about which array releases its elements. Solving a
returned record alias alone cannot answer that question.

## Ninth candidate work

30 December 2026 · Compared with `01def979`

### The cost of treating a read as a transfer

The [two lookup paths](../experiments/returned-aliases/README.md)
return the same DB on a hit and a miss. An immediate caller reads one
integer, directly or through a profile. With explicit deletion the
previous compiler warned three times. With automatic cleanup it omitted
both deletes. The direct path leaked silently. The profile path had
KVO008. Memory tracking showed two leaks per exit, four in total.

[Returned record analysis](../src/odin/kvist/returned_record_reads.odin)
now checks each exit, maps the source argument to its parameter and
checks the destructured result up to the last read. This is a decision
about one call in a particular `let`. The procedure can still transfer
the record to a different caller. Parameter inference, possible and
definite field cleanup, lowering and local inspection use the same
decision. A later conditional delete keeps its own guard.

The producer must visibly return the same input in one result slot
and the other results must be scalar. The caller has to supply every
argument. Another argument can release the allocation through a third
handle, as can a statement before the last read. Unknown effects in
that interval block the proof. The [compiler tests](../tests/compiler_cleanup_arguments_test.odin)
also change the imported lookup body without changing its signature
and check both directions with a warm package cache.

The [toolchain matrix](../scripts/test_odin_matrix.py) runs the reader
with and without explicit cleanup, inspects local reports and compiles
four negative controls. Only safe cases execute. See the
[ownership guide](ownership.md#reading-a-returned-record) for the
supported forms.

### Results

* With automatic cleanup the two paths now emit one defer each. Both
  exits pass memory tracking with zero leaks and zero invalid frees.
  With explicit cleanup the three warnings disappear. The compiled
  Odin for the explicit reader and four compile-only controls is
  byte-identical to the previous compiler. The controls still produce
  four definite KVO003 warnings. The [small Vev example](../experiments/data-integer-ranges/generated/vev/call-ownership/README.md)
  loses only the four warnings for the database read.
* Both the standard build and the combined five-switch build passed
  1,556 compiler tests and 33 CLI tests. A separate sweep ran 32
  combinations in each build, varying the result position, early
  return, argument order and cleanup. Each ran both lookup exits.
  All 750 ownership property checks, 24 CLI reference tests and
  12 Emacs tests passed.
* On macOS arm64, the Homebrew Odin 2026-12a installation passed
  173 focused tests, 33 CLI tests, 470 tracked tests in 28 suites,
  the returned-record checks, nREPL and both REPL configurations.
  The toolchain pin remains unchanged.
* The Ro Agent Ops, Kimen and Vev checks passed. The full Vev direct
  import still emits the same 4,470,361 bytes of Odin and the same
  495 warnings with cold and warm caches. The contact report matches
  the previous JSON byte for byte, including 498 warnings at 373
  positions. The 19 warnings around the DB query remain.

### Next decision

The [scan example](../experiments/returned-aliases/README.md#passing-the-result-to-another-reader)
isolates the next question. A helper builds a record that borrows
the database index and owns a separate label. Passing the original DB
works. Passing the lookup result instead still warns when the caller
deletes its index. Prove the lifetime of the view across the helper
and the target of the scan destructor before widening the rule.
The real lookup also has a third source and several callers that
store or return the result. Clearing all 19 warnings is not an
acceptance criterion for a single reader.

The [associated text experiment](../experiments/core-foundations/lookup/README.md#borrowed-text-in-an-associated-slot)
checks how a type selected by a protocol can borrow bytes from a
different argument. Standard Kvist checks for static or borrowed text
on every exit of a string and boolean pair. Keep the negative controls
for opaque sources and fresh allocations in release qualification.
