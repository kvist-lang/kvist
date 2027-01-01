# Status of the 56 design review findings

1 January 2027 · Baseline `e7013ae4` · [Review at `a5c3c432`](review-2027-01-01.md) · [Original review](design-review-2026-12-25.md) · [Consolidation plan](consolidation-2026-12-29.md#work-in-priority-order)

The numbers follow the original review. This snapshot separates the behavior
people can rely on from the work still needed to generalize it. For later
changes see the [implementation plan](implementation-plan.md). The original
discussion of [closures](design-review-2026-12-25.md#closures-and-functional-composition),
[clone semantics](design-review-2026-12-25.md#agreed-clone-semantics) and
[Odin compatibility](odin-compatibility.md) runs alongside the numbered list.

The baseline had 9 verified findings, 2 decisions, 20 partial, 4 trials
and 21 open. The [first consolidation round](consolidation-2026-12-29.md#first-consolidation-round)
verified the growth reproducer (10) and advanced storage changes (28)
and test setup (55). The third round moved explicit protocol constraints
(23) into the standard compiler. The [fourth round](consolidation-2026-12-29.md#fourth-consolidation-round)
adds executable trials for checked readers (8) and constructor patterns (19).
The [fifth round](consolidation-2026-12-29.md#fifth-consolidation-round)
extends both trials and follows conditional ownership in the standard compiler.
The [sixth round](consolidation-2026-12-29.md#sixth-consolidation-round)
resolves the remaining numeric policy decision (8). All ten initial
examples now have an implementation or an explicit decision. The two
naming fixes have broader work left.

**Current totals are 11 verified, 3 decisions, 23 partial, 3 trials and 16 open.**

- **Verified** means the standard implementation covers the stated case and has executable evidence.
- **Decision** means the existing behavior was deliberately retained.
- **Partial** means the standard implementation covers part of the requested scope.
- **Trial** means an experimental path exercises a relevant solution. Its public contract is unsettled.
- **Open** means the requested capability or fix is outstanding. A link may identify the nearest existing mechanism.

## Review on 1 January

The [parallel review](review-2027-01-01.md) checked the categories against
source, tests and selected fresh reproductions. The totals are unchanged.
The original direct growth example (10) remains verified. The
[first integration](review-2027-01-01.md#first-integration) also covers
unchanged pointer forwarding (28). The verification
notes below identify historical runs. Only the cases listed in the
[new verification record](review-2027-01-01.md#verification-and-release-decision)
and its reproductions were rerun for this review.

1. **Resolve bindings and calls once.** Start with the silent name collision (2, 12, 53) and inconsistent argument mapping (11, 14, 31).
2. **Carry storage effects across calls.** Preserve the reason for invalidation or cleanup through generic helpers, protocol methods and conditionals (13–14, 28–31).
3. **Check the same source everywhere.** Exercise edited buffers, diagnostics and cache reuse together (40, 42, 45, 49, 54). Use binding identities to evaluate macro migration (24).

## Reproductions and observations

At the baseline the first program in each of findings 1–10 was replayed with a CLI built
from the reviewed sources on macOS arm64 using Odin `dev-2026-09:a2fb372b7`.
The checks used `kvist run` for 1–8, `kvist test --track-memory` for 9 and
`kvist check --ownership-audit` for 10. The last check did not execute
the potentially invalid read. The remaining rows are a source and test
review. See the [P82 verification record](implementation-results-2026-12-25.md#verification-for-p79p82)
for the scope of the preceding full run.

| # | Finding | Status | Evidence and disposition |
|---|---|---|---|
| 1 | Generated names capture locals | Partial | The original now prints `42 1`. The [transform emitter](../src/odin/kvist/emit_transforms.odin) avoids the item collision. [Imported reducers](../tests/compiler_packaged_callback_test.odin) preserve local `let` names. A tail `let` can hide a named return. Exercise other generated temporaries under renaming (53). |
| 2 | Names collapse in Odin | Partial | The compiler rejects `user_id` at 3:11 and identifies `user-id` at 1:10. [Name tests](../tests/compiler_map_name_test.odin) cover common local binders. The [destructured local](review-2027-01-01.md#a-rename-changes-the-result) is now diagnosed at both sites. Public ABI collisions and binding identity remain separate work. |
| 3 | Early exit inside `mapcat` | Verified | Both the nested and single-loop reductions returned `1`. [Runtime tests](../examples/coverage/packages/transform-exit-tests.kvist) exercise downstream stops across the expansion and source loops. Keep the logical exit as the invariant. |
| 4 | Stale macro file inputs | Verified | Changing `template.html` gave `hello`, then `world!` warm and `world!` fresh. [Cache tests](../scripts/test_macro_cache.sh) also exercise same-size changes, deletion and the REPL. The supported macro form is [`read-file`](macros.md#compile-time-files). |
| 5 | Invalid UTF-8 in identifiers | Verified | The original `øk` and `beløp` program printed `3`. [Mapping regressions](../tests/compiler_map_name_test.odin) cover Unicode spelling. Keep collision detection as a separate check (2). |
| 6 | Extra pulls after `take` | Verified | The observed callback counts were `0, 1, 1`. [Exit tests](../examples/coverage/packages/transform-exit-tests.kvist) check effects as well as output, including quota exhaustion inside an expansion. |
| 7 | Ignored output bound | Verified | Length and capacity were both `1`. The [bounded output tests](../examples/coverage/packages/transform-exit-tests.kvist) check capacity and allocation for small quotas on large inputs. Other buffered operations need separate measurements (37). |
| 8 | Strict integer overflow | Decision | Strict mode retains its unknown-key rule and native conversions. [Checked integers](data.md#checked-integers) are available per call in the standard compiler. Both validation and decoding reject `-1` and `256` for `u8` at the original path, including nested arrays. The [reader tests](../experiments/data-integer-ranges/generated/README.md) cover both policies and the existing error constructor. |
| 9 | Message changes assertion equality | Verified | The original passed under memory tracking. [Tooling tests](../tests/compiler_tooling_test.odin) cover equality with messages, failure output and single evaluation. Retain both assertion forms. |
| 10 | Borrowed slice after array growth | Verified | [KVO005 at the stale read](ownership.md#views-across-array-growth) now covers the original `arr.slice` and `arr.push!` example. [Regression tests](../tests/compiler_borrow_growth_test.odin) cover aliases, joins, loops, rebinding and exact generic forwarding. See 28 for other ways to invalidate storage. |

## Compiler architecture

| # | Finding | Status | Evidence and disposition |
|---|---|---|---|
| 11 | Typed semantic representation | Partial | [Declarations](../src/odin/kvist/types.odin) still alias the AST and procedure bodies contain CST forms. [Lowering](../src/odin/kvist/lower.odin) resolves some protocol facts. [Call inspection](tooling.md#inspect-individual-calls) and ownership now share the exact generic return proof. [Argument mapping](../src/odin/kvist/resolved_calls.odin) now identifies the parameter and source location for positional and named arguments to a selected declaration. Extend this to structural substitutions and more result shapes. [Positional keywords](../tests/compiler_resolved_calls_test.odin) now use the same viability rules for emission and ownership. [Overload results](../tests/compiler_nominal_result_test.odin) can follow distinct argument types. |
| 12 | Stable binding identities | Partial | [Local name tracking](../src/odin/kvist/local_names.odin) records spellings, emitted names and locations. Give each binding one identity shared by captures, references, ownership and code generation even when names shadow. |
| 13 | Structural types | Partial | [Type inference](../src/odin/kvist/emit_type_inference.odin) still consumes type strings. Share package-qualified type identities and structural substitutions. Keep spelling available for diagnostics. |
| 14 | Ownership facts on expressions | Partial | [Ownership lowering](../src/odin/kvist/ownership_ir_lowering.odin) tracks supported locals, aliases and exits. [Call storage](../src/odin/kvist/call_storage.odin) shares evidence for array destruction, field cleanup and map readers. [Returned records](ownership.md#reading-a-returned-record) can retain their original owner across a proven scalar read. [Pointer cleanup](ownership.md#deleting-through-a-pointer) is shared with emission and inspection. [Direct named results](../tests/compiler_named_origins_test.odin) share allocation and borrowing facts with call reports. [Forwarded results](../tests/compiler_forwarded_origins_test.odin) keep possible sources across branches. [Generic slices and selected methods](../tests/compiler_generic_origins_test.odin) preserve possible owners. Extend the proof to more [unknown cases](ownership.md#deliberate-boundaries). A [conditional handle](review-2027-01-01.md#a-wrapper-changes-conditional-binding) currently changes eligibility when wrapped in a record. |
| 15 | Predictable recursive inference | Partial | [Result dependencies](../src/odin/kvist/emit_result_dependencies.odin) use memoization and depth limits. [Lifetime inference](../src/odin/kvist/emit_lifetime_inference.odin) has other limits. Split resource guards from cycle reasoning and test long chains and mutual recursion. |
| 16 | A shared transform representation | Partial | [Transform steps](../src/odin/kvist/emitter_state.odin) feed [reduction lowering](../src/odin/kvist/emit_reduction_transforms.odin). [Saved scalar callbacks](transforms.md#save-a-step-with-a-local-function) now share definition-time capture across the direct and reduction-only paths. Consolidate bounds, validation and exit cleanup across remaining [collection paths](collection-architecture.md). Ordinary `for` still needs iteration. |
| 17 | REPL and batch agreement | Partial | The resident path has a [semantic expression subset](../src/odin/kvist/semantic_expr.odin) and a native fallback. Extend the [matrix](../scripts/test_odin_matrix.py) with identical compiled, eval, resident and native cases including effects, cleanup and failed redefinitions. |

## Language design

| # | Finding | Status | Evidence and disposition |
|---|---|---|---|
| 18 | Exhaustive `case` | Partial | [Known Kvist enums](../experiments/exhaustive-case/README.md) support omitted defaults in standard code, including imported definitions. Specify coverage for foreign enums and union variants including nil before widening the rule. |
| 19 | Native `match` | Verified | [Constructor patterns](language.md#constructor-patterns) support nested records, aliases and private payload boundaries. [Coverage and lifetime tests](../experiments/native-match/README.md) compare the reference macro with the standard CLI and REPL. A final `_` handles the empty union. |
| 20 | Struct access and sequence bindings | Partial | [Bindings](language.md#bindings-blocks-and-local-flow) keep dot access for structs and `:keys` for Data. Flat native sequence bindings work. Resolve native rest and nested patterns, temporary lifetimes and interaction with exact-arity multiple returns separately. |
| 21 | `loop` and `recur` | Verified | [Executable cases](../experiments/recur/README.md) exercise standard tail recurrence, simultaneous updates and direct tail self-calls on a small stack. Keep the tail-position restrictions explicit. |
| 22 | `try` | Verified | [Propagation tests](../experiments/try/README.md) cover ordinary status results and cleanup on early return. Keep explicit handling where the failure contract is unknown. |
| 23 | Named generic constraints | Partial | Standard Kvist supports [explicit constraints on multiple receivers](protocols.md) with named implementations on plain structs. Scalar methods also accept records containing borrowed text. [Generic requirements](../experiments/core-foundations/requirements/README.md) exercise named static protocols and associated types. Test whether reusable type predicates still need a separate form. [Library readers](protocols.md#exporting-a-typed-query) also register implementations through a source macro and compose across packages. |
| 24 | Hygienic macro bindings | Trial | [Hygiene trials](macro-hygiene.md) explore generated names and definition scope. Standard macros can use explicit `gensym`. Check intentional capture and migration before changing defaults. The [migration control](review-2027-01-01.md#macro-lookup-can-change-a-valid-program) returns 101 or 11 depending on the scope rule. |
| 25 | Type-aware derivation | Trial | [Typed macro parameters and comptime](macros.md#typed-macro-parameters-and-comptime) support [generation in Kvist](../experiments/typed-macros/README.md) under experimental settings. Verify scope, target widths and invalidation in warm builds and the REPL before promotion. |
| 26 | Explicit signatures | Decision | [Function signatures](language.md#functions-and-calling) remain explicit. Omitting a result type declares no result. Keep this contract for callers and tooling. |
| 27 | Mutable locals | Decision | [Local mutation](language.md#places-mutation-and-value-updates) uses visible `set!` on ordinary bindings. Keep immutable Data and native mutation distinct. |

## Ownership and costs

| # | Finding | Status | Evidence and disposition |
|---|---|---|---|
| 28 | Invalidation through storage changes | Partial | [May_Relocate](../src/odin/kvist/ownership_ir.odin) tracks possible relocation by direct append, reserve or resize on a local dynamic array. Distinguish logical range changes from relocation. [Field replacement](ownership.md#replacing-an-owned-field-through-a-pointer) preserves cleanup and invalidates prior views for simple paired writes. Investigate grouped writes, foreign calls and transitive effects. [Directly forwarded pointers](../tests/compiler_storage_relocation_test.odin) now preserve KVO005 and the recorded invalidation through imported helpers. Pointer aliases and field projections remain open. |
| 29 | Public foreign ownership contracts | Open | [Exact contracts](../src/odin/kvist/ownership_contracts.odin) live in the compiler. Define a library-supplied format keyed by symbol and signature with consumption, per-result origins, cleanup, success and relocation. Detect stale signatures. |
| 30 | Worker lifetimes | Open | [Parallel tasks](parallel.md) copy captured values. A copied descriptor can still reference caller storage. Test borrowed data through `p.result`, detach, transfer and early caller exit before drawing conclusions about safety. |
| 31 | Local lifetime explanations | Partial | [`lifetimes --calls`](tooling.md#inspect-individual-calls) can read unsaved buffers. It shows possible arguments and identifies a `set!` that prevents proving a result’s origin. [Proven local escapes](ownership.md#views-into-local-arrays) now identify storage and return sites in errors. [`lifetimes --locals`](tooling.md#trace-storage-inside-an-array) traces bindings, replacements, loop origins, cleanup and visible row copies. The next gap is a shared explanation across calls with several possible owners. |
| 32 | Editor cost information | Open | [Protocol queries](tooling.md#protocol-requirements) and [Emacs integration](../emacs/kvist-mode.el) expose resolution. Add expression-level ownership, allocation, materialization and cleanup information. Label static estimates separately from measured costs. |

## Data and performance

| # | Finding | Status | Evidence and disposition |
|---|---|---|---|
| 33 | Scoped Data builders | Open | [Sequential Data](data.md#sequential-data) supports bulk construction of immutable values. Define a scoped builder with one freeze operation and test escape prevention and cleanup on abort. |
| 34 | Large Data map construction | Open | The [ordered map index](data.md#ordered-map-index) starts at 32 unique entries on node-backed maps. Duplicate checks during construction can still be quadratic. Measure a temporary index around that threshold and preserve order and last-value replacement. |
| 35 | Scalable `distinct` and `distinct-by` | Trial | The [Data path](../src/odin/kvist/emit_transforms.odin) searches earlier keys linearly. The [native keys trial](../experiments/native-keys/README.md) explores hashing for plain native keys. Measure Data separately, checking collisions, structural equality, first occurrence and early cleanup. |
| 36 | Suggest safe fusion | Open | [Explicit transformations](transforms.md#name-a-rule-once) can already be named and fused. Add suggestions only where callback order, counts, error behavior and ownership of the result are understood. Keep eager calls eager. |
| 37 | Workload-driven allocation optimization | Partial | [Benchmarks](../benchmarks/README.md) provide consumer baselines and the quota fix (7) has a measured bound. Compare peak memory and teardown for buffered pipelines, EDN, queries and HTML on representative inputs. |

## Developer tools

The [CLI command dispatch](../src/cli/kvist/main.odin) is the reference for
the availability of commands in this snapshot.

| # | Finding | Status | Evidence and disposition |
|---|---|---|---|
| 38 | `kvist fmt` | Open | Use the [reader](../src/odin/kvist/reader.odin) to preserve comments, discarded forms and layout-sensitive text. Require idempotence and a check mode. |
| 39 | `kvist lint` | Open | [Ownership warnings](tooling.md#ownership-warnings) already have codes. Add selectable lint rules with stable locations and a distinct policy for advisory findings. |
| 40 | `kvist type` | Open | [Requirements queries](tooling.md#protocol-requirements) explain specific operations. Expose the inferred type and substitutions at an arbitrary source position using shared call facts (11). |
| 41 | `kvist doctor` | Open | Turn [toolchain checks](odin-compatibility.md) into an installation report covering the selected executable, version, root, package layout, cache, LLVM and REPL. |
| 42 | Language Server Protocol | Open | [Reference queries](../src/odin/kvist/references.odin) now resolve pattern captures and constructor members from buffer positions. Share overlays and binding identities for navigation, hover, completion and diagnostics. Preserve the existing REPL protocols. |
| 43 | Macro expansion diagnostics | Partial | [Manual expansion](macros.md#inspecting-expansions) and [compiler diagnostics](../src/odin/kvist/compiler_diagnostics.odin) provide separate views. Connect call, intermediate expansions and failing expression while retaining argument spans. |
| 44 | Multiline terminal REPL | Open | The [terminal loop](../src/cli/kvist/repl.odin) accepts one line at a time. Use reader completeness for continuation and recover from mismatches, cancellation and EOF without dropping session state. |
| 45 | Machine-readable diagnostics | Open | [Source maps](tooling.md#generated-files-and-source-maps) and [diagnostic formatting](../src/odin/kvist/compiler_diagnostics.odin) supply components. KVO005 local escapes carry a code and origin in the [JSONL REPL](tooling.md). Define a shared, versioned diagnostic record for CLI, REPL and editor use. |
| 46 | Broader `kvist explain` | Open | [Explanation dispatch](../src/cli/kvist/symbol_commands.odin) handles KVO001–KVO008. Extend stable codes and actionable explanations to non-ownership failures. |
| 47 | Project manifest | Open | [Package conventions](packages.md) support directory-based projects. Specify mixed Kvist and Odin roots and build defaults while preserving standalone files. |
| 48 | Reproducible dependency versions | Open | [Application verification](../experiments/buildtime/applications/verify.py) pins comparison inputs. Define project dependency resolution, locked revisions, offline use and local overrides independently of that harness. |
| 49 | Incremental front end | Partial | [Import snapshots](../src/odin/kvist/import_snapshot.odin) and [import edit tests](../tests/compiler_import_edit_test.odin) exercise reuse. Track transitive macro and file inputs and test invalidation against fresh builds, including [symlink changes](../scripts/test_import_symlink_cache.sh). The [editor queries](tooling.md#symbols) now share one logical input path for an unsaved buffer. Multiple simultaneous edits remain outside this contract. |
| 50 | Searchable API documentation | Partial | [Symbol lookup](tooling.md#symbols) can answer queries about a known name. Generate a searchable package and API index with signatures, linked definitions and checked examples. |

## Testing and delivery

| # | Finding | Status | Evidence and disposition |
|---|---|---|---|
| 51 | Observe behavior alongside emitted code | Verified | The [executable exit suite](../examples/coverage/packages/transform-exit-tests.kvist) checks the original nested-loop behavior, effects and allocation alongside [code generation assertions](../tests/compiler_transforms_test.odin). Apply this pairing to future fixes. |
| 52 | Generate full transform pipelines | Partial | [Property tests](../tests/pbt/data_transform_properties.odin) and a [reduction-only trial](../experiments/static-extensions/reduction-only/main.kvist) cover selected combinations. Generate whole pipelines against a small interpreter and save seeds and minimized failures including pull and disposal counts. |
| 53 | Invariance under renaming | Partial | [Name regressions](../tests/compiler_map_name_test.odin) and [capture cases](../examples/coverage/packages/transform-exit-tests.kvist) exercise selected spellings. Generate scope-preserving renamings and compare behavior or both collision locations (1–2). |
| 54 | Clean and warm equivalence | Partial | [Front-end](../scripts/test_frontend_cache.sh), [macro](../scripts/test_macro_cache.sh) and [symlink](../scripts/test_import_symlink_cache.sh) suites cover edits and invalidation. [Call evidence](../experiments/call-evidence/README.md) compares two compilers across same-size import edits with preserved timestamps. Compare output, diagnostics and spans after toolchain changes and transitive imported macro edits with shared caches. |
| 55 | Test setup cost | Partial | The 36 [fixture call sites](../tests/compiler_macros_test.odin) can now share one standard CLI build per test process. Separate installations still exercise package and root discovery. Verify whole-suite scheduling, independent temporary roots and cross-platform behavior before increasing concurrency. |
| 56 | Automatic CI | Partial | [Smoke](../.github/workflows/smoke.yml) runs on pull requests and main pushes. Linux runs the same [isolated installation check](../scripts/test_install.sh) available through the [Odin matrix](odin-compatibility.md#checking-an-installation). The [full workflow](../.github/workflows/ci.yml) still requires manual dispatch. Add integration checks and scheduled generated cases, consumer runs and [Odin comparisons](../scripts/test_odin_matrix.py). |
