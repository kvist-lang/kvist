# Programming against abstractions

**2 January 2027** · The [consolidated review](review-2027-01-01.md)
covers local `main` at `a5c3c432` and the earlier review branches.
The review is available on `origin/review/kvist-consolidated`.
[Design principles](design-principles.md) and the [experiment inventory](experiment-status.md)
describe the intended language and the current boundaries.

## Current priorities

The [first integration](review-2027-01-01.md#first-integration) covers
the silent rename, forwarded growth, positional keyword and unsaved
rename cases. The [projected text check](ownership.md#reading-a-string-from-a-returned-record)
now follows a borrow through a returned record, indexed storage and a
read-only tree traversal. The [conditional handle check](ownership.md#returning-the-same-opaque-handle)
now accepts an unchanged input across `if`, `let`, `do` and `try`.
The [invoice tests](../experiments/functional-vev/conditional-writes/README.md)
compare shared and branch-local bindings. In standard builds the write
still needs a binding inside each branch.

The [indexed Vev lookup](../experiments/functional-vev/indexed-calls/README.md)
exercises the shared decision for ordinary overloads with named results.
Bindings, `try`, default arguments, ownership and [editor inspection](tooling.md#inspect-individual-calls)
now use the same viable candidates. A group may have common result types
and still lack a unique body for lifetime analysis.

The [overloaded record readers](../experiments/functional-vev/try-lookup/README.md#overloaded-record-readers)
now work in the standard compiler. The result of a uniquely selected
member can include an opaque handle or static text. The compiler still
requires a cleanup proof for partial results. An unchanged record from
an earlier checked call can now carry that proof to the next overload.
The Vev chain reads a user, their accounts and the invoices for those
accounts in one sequence of `try` bindings.

The [external owner check](../experiments/functional-vev/external-owners/README.md)
compares the same six reads before and after closing their owners. With
the original library there are no expiry diagnostics. With five
[experimental declarations](ownership.md#experimental-external-owners),
all six expired reads produce KVO005 and all six live controls are clean.
Only the library in a temporary archive changes.

With the same declarations, both invoice writes now share a binding.
The [compiler tests](../tests/compiler_conditional_views_test.odin)
also choose between different owners. Closing either possible owner
invalidates a later read of the selected view. An independent retained
copy stays valid. A helper with even one unknown return is rejected.

A [conditional close](review-2027-01-01.md#conditional-expiry-through-helpers)
now has the same effect inline and through an imported helper. Closing
on every path produces a definite warning. An early return with the
owner still open leaves a possible expiry.

[Call inspection](tooling.md#inspect-individual-calls) now reports which
argument a result borrows from and which owner can expire. The same
[protocol call](review-2027-01-01.md#external-lifetimes-at-call-sites)
has the same lifetime through a direct implementation, a selected method
and a constrained generic function. The experiment stays opt-in.

[Constructor patterns](language.md#constructor-patterns) now preserve
pointer identity in the standard compiler. Aliases and imported types
follow the same visibility rules as direct fields. The [runtime checks](../experiments/native-match/ownership/README.md)
cover typed `nil`, a single subject evaluation and caller-owned cleanup.

The [Vev Accounts checks](review-2027-01-01.md#arguments-and-ownership-in-vev-accounts)
cover borrowed slices through ordinary overloads and callbacks that
read records. A validator called `closed-accounts` can now inspect a
draft without taking ownership of its buffers.

Next, connect [field navigation](review-2027-01-01.md#field-navigation-after-a-capture)
to the binding and type information for local values. Start with typed
parameters and constructor captures. Resolve field reads and their
reverse references across aliases and imports, including in an unsaved
buffer. Leave ambiguous receivers unresolved and keep unrelated fields
with the same spelling separate.

### Continuing application and library checks

Keep the following checks running alongside those changes.

| Work | Acceptance check |
| --- | --- |
| Library-defined transformations | A [billing library](../experiments/open-transforms/example/main.kvist) can batch paid orders across packages on a standard installation. A second library exercises failure, early stop and cleanup. |
| Shared ownership decisions | The [optional result](../experiments/collection-contracts/construction/optional/main.kvist) gets one cleanup on success and leaks nothing on failure. Check the same decision in diagnostics, inspection and output. Retained or replaced storage must stay conservative. |
| Application use | Reproduce a [configuration change](../experiments/ro-config/README.md) from a pinned application outside the compiler tree. Verify valid, unchanged and rejected edits, navigation, incremental builds and memory. |
| Integration | Qualify the [Odin distributions](odin-compatibility.md) separately. Record execution, cross-compilation and LLVM availability independently. |

Keep the documented single-output transformation contract provisional.
Require an independent application before widening it. Keep typed macros, broader
protocol syntax and general compile-time evaluation opt-in. Revisit them
when a concrete program shows what the simpler contract cannot express.
A failing program, an incorrect ownership decision or a release blocker
takes precedence over growing the catalogue of collection helpers.

### Library reuse on 1 January 2027

The [exactly-one query](packages.md#selecting-exactly-one-item) now ships
as `coll.single` through an explicit import. The same implementation
distinguishes missing, unique and ambiguous owners in
[Vev](../experiments/functional-vev/README.md#trying-the-same-query-in-vev)
and classifies the changed fields in a
[Ro Next plan](../experiments/ro-config/README.md#is-the-display-order-the-only-change).
Both comparisons use private copies of pinned application sources.

The [clock and sensor columns](../experiments/collection-contracts/indexed/README.md)
opt in to `Reducible`. The columns use `coll.reduce-by-index`, which binds
the source once and uses the existing count and index operations.
`coll.single` stops after the second row even if more are available.
The [generic scan](../experiments/collection-contracts/indexed/README.md#why-a-source-macro)
also works with a separately supplied bound. Kvist resolves the receiver
and item while Odin binds the independent accumulator type.

The compiler tracks which result slot can carry a borrowed item.
Returning the status alone is independent of the selected view.
The [ownership guide](ownership.md#selecting-a-borrowed-item) explains
the limits of the check. A separate [edit replay](../experiments/functional-vev/transactions/README.md#evaluate-a-grouped-edit-once)
checks that one macro expansion can serve both `try` and a direct
multi-result binding while evaluating the subject once.

With standard Kvist `871bdaf5`, Vev `9cf195b9` passed seven entity tests
before and after the change. Ro Next `f6ef5a3b` passed 22 tests in each
version and produced identical output and exit codes for all five plans.
Vev `36bc6f14` passed 95 API tests in each build. The 18 report tests
also passed with both workarounds removed, in debug and optimized
builds with memory tracking. The existing `KVO008` warnings remain.

At `0a2f2548`, the standard compiler passed the
[keyed comparisons](#next-decision) and the
[transaction-local name check](../experiments/functional-vev/transactions/README.md#reusing-a-transaction-local-name).
The isolated installation passed ten keyed and seven indexed tests with
memory tracking. The same installed compiler ran the documented gate
example and the sibling initializer regression.

### Review evidence

At `1a52d1cd`, the [library verifier](../experiments/open-transforms/verify.py)
passed in standard and expanded builds. A library author can now supply
state and cleanup through [two provisional macros](transforms.md#write-a-stateful-library-step).
Keep the single-output boundary until an application demonstrates a need
for more. The [bookmark control](../experiments/functional-vev/summaries/README.md)
no longer leaks 320 bytes on each of the two index implementations. Vev
`908c1a34` passed 23 tests in both debug and optimized builds. The
ownership property suite passed all 750 checks. The [offline Ro run](../experiments/ro-config/README.md)
passed 17 upstream tests and four preview tests on `f6ef5a3b`. Two
existing ownership warnings remain in the archived application.

At `76e112f2`, an inline `reduce` callback can return the current
accumulator and continue reading. A Vev query supplied two small cases.
On `1a52d1cd`, the generated callback returned one value where Odin
expected two. Using an `if` result worked around it. Both a slice and
`v.facts` now accept the early return. The four local query tests passed
with either spelling on a copy of Vev `b0eaea39`. The query itself was a
local trial. The [tracked regression](../examples/coverage/packages/transform-exit-tests.kvist)
covers skip, stop and cleanup without that checkout.

Local `main` advanced from `118eeacb` to `bba8a185` and then to
`19633733` by fast-forward. The latter includes both review points and
two verifier corrections. The ownership example now overwrites allocated
storage. The incremental check expects the caller to be checked again
when its borrow analysis depends on an edited procedure. All 131 examples
and the static extension verifier passed. Release qualification still
depends on [native Odin results](odin-compatibility.md#results-on-31-december-2026).

## What success looks like

A library author implements a small operation in ordinary Kvist. A
programmer can then use familiar core functions on a new domain type,
including from another package. The compiler selects a concrete
implementation. The programmer can still explain evaluation order,
allocations, early exit and who owns each result.

Keep native layout, field access, explicit signatures, visible mutation,
Odin interoperability and immutable Data. Keep eager calls eager.
A saved transformation is reusable. Reduction composes traversal and
early exit. Direct size, indexing, lookup and iteration can use more
specific operations. No implicit lazy sequences, boxing requirement or
runtime protocol dispatch.

## Kvist and Vev develop in parallel

Vev is an independent application with its own design, repository,
compiler pin and release decisions. Both projects are active at the
same time. They should help each other in both directions.

* Vev supplies real domain operations, awkward counterexamples and
  measurements. Record the smallest reproducer, expected behavior,
  actual diagnostic and any workaround. Keep application policy in Vev.
* Kvist supplies reusable contracts, ordinary library code, diagnostics
  and regression tests. Check a second source outside Vev. A generally
  useful feature should not depend on Vev names, layout or imports.
* Test immutable copies of committed revisions. Record **both** revisions,
  compiler switches, suites, memory tracking and failures. Keep testing
  the previous pin while the other project moves. Share a candidate
  revision and the exact test command before either project changes
  its pin. Never edit a live application checkout as part of a compiler
  comparison.
* Keep two baselines. Vev `2dce405c` exercises existing ownership and Data
  boundaries. Vev `e4309951` exercises the functional package, which pins
  Kvist `ee112298`. Its nine Reducible and five Counted registrations and
  its integer Lookup are evidence of demand. At Kvist `3ce877cd`, the
  `tests`, `sets/tests` and `lookup` suites pass 16 tracked tests with
  extensions alone. Standard builds stop at the `kvist:coll` import.
  Track newer entity views separately so later changes cannot move this
  baseline. A trial in Vev is evidence of use, not a production rollout.

## Priorities

The following shares from 30 December guide effort over several milestones. They are not quotas
for individual changes. Use application evidence throughout.

| Work | Share | Next outcome |
| --- | ---: | --- |
| A. Static protocols and generics | 30% | A user-defined source works with ordinary core consumers in an installed standard compiler. |
| B. Core library in Kvist | 25% | Reuse the same contracts for more domain types and move reusable algorithms into the library. |
| C. Compiler and ownership | 15% | Share decisions across checking, lowering and tools. Fix demonstrated errors and leaks. |
| D. Language completion | 15% | Qualify one coherent capability at a time, starting with native constructor patterns. |
| E. Everyday tools | 10% | Give editors and agents reliable structured feedback from the same source buffer. |
| F. Distribution | 5% | Make upgrades safe, verify the actual CI toolchains and align the public introduction. |

### A. Open the collection contracts in stages

1. Let a named, statically selected adapter supply the existing
   `Reducible` contract without an iterator. Keep `defiter` available.
   Demonstrate an ordered merge and an unrelated source. Exercise
   `reduce`, `find`, `some`, `transduce` and `into`. Check zero demand,
   exact stopping, empty input, memory tracking and generated Odin.
2. Qualify `Counted` and `Indexed` independently. A size method alone
   promises neither an index nor a traversal. Test direct access and
   disagreement between capabilities. Keep adapter imports explicit.
3. Qualify a concrete associated value in a named result with a presence
   flag. Check generic callers, fallback, overload selection and imported
   edits. Add multiple constraints where actual clients need them.
4. For [borrowed text](../experiments/core-foundations/lookup/README.md#borrowed-text-in-an-associated-slot),
   prove the source per exit and per result through the selected call.
   Static text, a borrowed field, a fresh copy and an unknown origin
   require different evidence. Keep Vev's concrete overload available
   while that remains unresolved.

Retain negative checks for unqualified contracts and keep the broader
extension switch available for comparison. Do not switch on the whole
experimental language to make an application pass.

### B. Grow the library by reuse

First try the existing [core vocabulary](packages.md#core-collections)
on new sources. Then check lookup and update, construction, keyed
reduction, partitioning, composition, predicates, ordering and resource
scopes against two representations. Prefer an ordinary Kvist function
or source macro. Try an explicit import before adding automatic names.
Keep native copying and mutation costs visible. Require completion,
early termination and deterministic cleanup before opening user-defined
transformation steps.

### C–F. Parallel work

* Share typed call, binding, result and lifetime facts. Keep the independent
  cleanup verifier. Reopen the [index view case](../experiments/returned-aliases/README.md#passing-the-result-to-another-reader)
  when it blocks a reusable contract. Track definite errors, leaks and
  unique sites. Reducing a warning count is insufficient evidence.
* Qualify native `match`, macro hygiene, typed macros for generation and
  ordinary bounded `comptime` for values, then escaping closures and
  resource contracts. Keep `build-call` and derivation as comparison
  controls. Preserve explicit clone and Odin value semantics.
* Prioritize structured diagnostics, type at a position and formatting.
  Then address lint, editor integration, project metadata and reproducible
  dependencies. [Agent trials](../benchmarks/agent_changes/README.md)
  should measure full sessions, retries, correctness and readability with
  frozen tools. Source token counts alone cannot rank languages.
* Protect unrelated files on installation and upgrade. Test Odin together
  with the LLVM library actually distributed on each CI platform. Keep
  cross-compilation distinct from native runs. Align the README, guides
  and website with verified standard behavior. Keep review history compact.
  Integration, toolchain changes and publication are separate decisions.

## How to steer each milestone

Start with a program and the expected behavior. Ask which library
implementation can already express it, which general guarantee is missing,
which second use benefits and which special handling can be retired.
Test standard and experimental builds side by side.

At each milestone record what a programmer can now do, what still needs
a switch, what changed in real applications, and the next highest-value
decision. If successive fixes only explain one more special case, save a
small reproducer and return to this plan. A correctness regression stays
urgent. Review these priorities after a complete application capability
lands or when new evidence changes their order.

## First milestone

**30 December 2026 · standard compiler and isolated installation.**
The first three stages of A now have working programs. A programmer can
supply one reducing procedure and use core consumers, provide direct
indexing or size independently, and bind a lookup value type from a
named result. A one-argument method may also expose its receiver or
one record field. The [protocol guide](protocols.md#collection-contracts)
defines the limits, including the lifetime of opaque handles.

| Evidence | Outcome |
| --- | --- |
| [Compressed signal, header and clock](../experiments/collection-contracts/README.md) | A saved transformation runs twice with fresh state. Zero demand skips the reducer. The scalar run allocates nothing through the context allocator. |
| [Lookup](../experiments/core-foundations/lookup/README.md) | Empty counters and product tables select different result types. Five tracked tests pass in debug and optimized builds. Flat and package builds follow edits and reject a managed result. |
| [Functional Vev](../experiments/functional-vev/README.md) | Standard Kvist now passes the 16 tests at `e4309951` and all 172 tracked tests in 29 suites at `9cf195b9` (Kvist pin `3ce877cd`). Nine suites report the same conservative KVO008 at `durable/pages/read.kvist:52:43`. |
| Previous Vev control at `2dce405c` | The original contact check passes and the ownership report matches the previous candidate byte for byte, including 498 warnings. |
| [Upgrade tests](../scripts/test_install_upgrade.sh) | The installer tracks shipped files, preserves unrelated packages and stops on conflicts. A differing legacy installation without an inventory needs a fresh destination. |

The first result for B is [a reusable query](../experiments/collection-contracts/README.md#asking-for-exactly-one-item).
Vev needs to distinguish a missing owner from an ambiguous link. A
single generic Kvist procedure answers this for arrays, compressed
readings and database neighbors. An isolated application variant
passes all seven entity tests with the same warning. Generated Odin
calls the concrete neighbor reducer. The original Vev sources and pin
remain unchanged. The trial adds no compiler primitive or automatic
core name.

### Next decision

The [keyed comparison](packages.md#reducing-by-key) now covers the
same library in three application settings. It supports an explicit
`kvist:coll` import. Keep ownership with the caller and the action on
read failure in the application.

* [Vev tasks](../experiments/functional-vev/summaries/README.md#preview-a-shared-prerequisite)
  use one step for a stream and a proposed link. A second dependent
  stops the scan after both IDs have been recorded.
* [Ro Next](../experiments/ro-config/keyed/README.md) reuses one index
  across profiles. With 64 matches this cut allocations from 3,904 to
  1,893. With one early hit it raised allocations from 121 to 190.
  Check the workload before choosing an index.
* [Vev invoices](../experiments/functional-vev/invoices/README.md)
  stop at the same invalid item with either fold. Keep the original
  `keep` pipeline there. It expresses skipping directly and the two
  implementations allocate the same amount on this fixture.

### Borrowed text on 1 January 2027

Standard Kvist at `57b38f6e` accepts a [text result with a presence flag](protocols.md#returning-text-from-a-lookup)
when each exit identifies static or borrowed storage. The [reader comparison](../experiments/core-foundations/lookup/text/README.md)
changes the selected field without changing the signature. Cached callers
follow the field through generic wrappers. The status alone borrows no text.

* [Vev](../experiments/functional-vev/borrowed/README.md) at `d4464453`
  reads an invoice email and an amount with one generic function. The
  three tracked tests passed in debug and optimized builds.
  Only the rendered message needs to survive closing the database.
  A lookup through the database handle still uses a concrete overload.
* [Ro Next](../experiments/ro-config/keyed/README.md) at `f6ef5a3b`
  keeps actor IDs alive until the index is destroyed. A variant that
  returned the index after releasing its source compiled at `189f0acd`.
  Kvist now rejects that return while accepting a static key and a
  caller-owned input. Both export implementations passed 17 tracked
  tests each and agreed on all nine cases in two builds.

### Storing and replacing values on 1 January 2027

Standard Kvist at `e5d907ad` follows borrowed text into
[stored values](ownership.md#storing-and-replacing-text-values).
The [Ro controls](../experiments/ro-config/keyed/README.md#ids-as-map-values)
at `f6ef5a3b` use the same projection for two policies. One keeps the
latest ID and depends on its owner. The other reads the ID and stores a
literal. Switching only the update body changes the diagnostic even
when a package has been cached.

The [Vev comparison](../experiments/functional-vev/borrowed/README.md#keep-the-latest-address-per-account)
at `d4464453` applies three invoice updates to two accounts. The borrowed
table needs no allocations after reservation. A second table makes three
copies, releases the displaced one and keeps two addresses after close.
Both debug and optimized runs finish with zero live bytes. Vev's pin
and the concrete database lookup remain unchanged.

Forcing the next clone to fail with a one-byte arena leaves both
entries unchanged. The caller can still read and release them after
closing the database. The policy stays in Kvist. The compiler never
infers a release from a map assignment.

### Independent text indexes on 1 January 2027

[Ro Next](../experiments/ro-config/keyed/README.md#keep-the-last-ids-after-releasing-the-rows)
needs the last actor ID per eligibility group after releasing the decoded
rows. Vev needs the last delivery address per account after closing the
database. Both can supply a projection to the same
[ordinary Kvist library](packages.md#independent-text-indexes).
The projection chooses the key and the text. The library owns the
copy, replacement and cleanup sequence. Applications decide whether
to publish a result after a source error.

Use `build` for a fresh result or `copy-into!` when earlier writes should
stand after allocation failure. Both reduce the source once. The
[contract tests](../experiments/collection-contracts/text-index/README.md)
cover a reduction-only source, empty strings, replacement from the old
value itself, failed insertion, failed growth and release of a partial
build. Keep the import explicit and the key restriction visible.
There is no evidence here for implicit cleanup on native map writes.

A separate [Vev edit](../experiments/functional-vev/transactions/README.md#keep-the-originating-database-on-grouped-edits)
at `5c0858bd` showed why passing a wrapper through a direct call matters.
Selecting only its numeric ID loses the database binding. Storage
analysis now follows a unique by-value `:using` projection. This leaves
procedure value compatibility and runtime dispatch unchanged.

### Refresh after a complete read on 1 January 2027

The [streamed roster](../experiments/collection-contracts/refresh/README.md)
and [Ro actor preview](../experiments/ro-config/keyed/README.md#publish-a-complete-actor-preview)
both use `idx.refresh!`. An allocation failure stops the build.
Otherwise a predicate receives the original source once before the
table changes. Failure releases only the candidate. A successful
refresh releases the previous table, including entries that disappeared.

Keep `Reducible` unchanged. A file reader knows whether it exhausted
its input, saw an error or stopped at a caller's request. It exposes
that report after closing the file. Ro can validate its decoded rows
again. These applications have different completion checks and share
the same replacement operation. Both need exclusive access and room
for the old and new indexes during a refresh.

### Protocol adapters generated by a library

Vev `4c4371ea` uses four [typed readers](../experiments/callable/README.md#generate-typed-readers)
in its checked ledger. A single imported macro can now declare a type,
a constant and its `Callable` registration. The standard compiler
resolves referred protocols in the template and checks each registration
at the public adapter that emits it. Inline bodies and grouped adoptions
retain the existing limits.

### Typed queries across package boundaries on 1 January 2027

The [standard reader macro](protocols.md#exporting-a-typed-query) is
enough to declare stateless callable attributes. Each application
exports a saved `comp` and offers both a bounded preview and a full
summary. The client can also choose its own terminal. The compiler
infers all named results when a callback supplies a generic result
type, including the value slot of `coll.some`. A mismatched source
is reported at the client's imported query reference.

| Consumer | What the query preserves |
| --- | --- |
| [Checked Vev ledger](../experiments/callable/ledger/README.md) at `4c4371ea` | A stored zero consumes one place in the preview. Two unpaid invoices total 70. The new snapshot gives 110 and the old one still gives 70. |
| [Ro plan review](../experiments/ro-config/queries/README.md) at `f6ef5a3b` | The first unchanged action contributes zero fields. A blocked action consumes no place on the page. A direct scan agrees at limits 0, 1, 2 and 5. |

Both measured reductions allocate zero bytes through the context
allocator after the input has been prepared. These measurements exclude
building the database and decoding the plan. The query packages retain
their own policies for missing evidence, blocked changes and payment
status. Keep the shared vocabulary to readers, saved transformations
and existing reductions.

### Readers bound to a database value

In an archive of Vev `a859f430`, the invoice report could use
`(comp (keep bills) (map b.due))` directly after binding `bills`
to the current database. The same reader worked with `coll.some`
for both a missing invoice and a later hit. All 54 invoice tests
passed in debug and optimized builds with memory tracking. The known
file handle warning in `durable/pages/read.kvist` remains.

The [standalone lookup](../experiments/callable/activity.kvist)
exercises the same capture with a slice. The compiler uses the
existing typed function path and its lifetime checks. Saving a
transform preserves the receiver chosen at the binding site.

**Next decision.** Compare whole application workflows on a standard
installation. Start with the checked invoice report and configuration
review. Measure the client code and adapters needed for each operation,
preserve results and diagnostics across an edit, and identify which
workarounds can be removed before widening the language.

## Second milestone

**30 December 2026 · building on `7f83ddaf`.** One saved transform
can now use unary scalar methods with more than one input type.
The [billing experiment](../experiments/functional-vev/fields/README.md)
is a consumer of the Vev package at `9c8d8b90`. It exercises two
independent ways to select behavior.

* An attribute is the receiver of `read-at`. It determines the type of
  the result. The entity identifies the snapshot. Presence stays
  separate from an integer zero or a boolean false.
* A projected record or draft is the receiver of `eligible?` and
  `days`. The same saved filter and mapper select two pairs of concrete
  procedures. Changes to an imported implementation are visible in
  generated code and `lifetimes --calls`, even after a same-size edit
  with an unchanged timestamp.

The [Callable trial](../experiments/callable/README.md) registers one
concrete reader per attribute type. Direct calls keep the status, and a
constant can supply a matching static callback. The plain projection
above still materializes an array. Keep direct reads as the baseline
for comparing storage costs and the lifetime of returned text.

### Library decisions

* Use `(or-else (read-at attr entity) fallback)` for a direct optional
  read. Its fallback runs only on a miss. A [static reader parameter](../experiments/core-foundations/lookup-methods/README.md)
  lets a library accept independent methods and ordinary procedures
  when the concrete signature is known. Its arguments are eager. The
  comparison helper stays outside the automatic core vocabulary.
* [Keyed reduction](../experiments/collection-contracts/keyed/README.md)
  worked with an ordinary entry procedure and `Reducible`. Itemized and
  compressed representations agreed with a handwritten loop, including
  the charge at the stop point. Keep the native map fast path. A new
  protocol would need a source whose natural traversal cannot use this
  representation economically.
* [Optional reads](ownership.md#optional-results-and-defaults) exposed
  lost owners on misses and escaping views. The compiler checks known
  named results and restricts generic static fallback readers to plain
  results. Bind resource-bearing results explicitly. A shared
  [conditional DB binding](../experiments/functional-vev/README.md#open-question-about-conditional-writes)
  requires both branches to return the same unchanged input.

### Real application check

Vev subsequently committed its [invoice application](../experiments/functional-vev/README.md#invoice-application-and-migration-reports)
at `d4464453`, pinned to the previous standard Kvist candidate. Its 13
tests and multi-process checks passed unchanged and with the new direct
record field access. The small migration report reproducer also works.
Returning the full report through the reduction still needs path-specific
evidence. Keep that case alongside the application rather than expanding
the compiler to recognize one more source spelling.

### Next application milestone

Compare a borrowed invoice projection that is consumed while its
snapshot is alive with a copied message used after the snapshot closes.
Start with direct readers and explicit copying. Use a second ordinary
Kvist source outside Vev. Require accurate diagnostics for returning a
view of local storage, for dropping an owner on a miss and for taking
either side of a conditional. Measure copies and cleanup on both
paths before allowing text in an associated slot. If an ordinary
library function expresses the operation safely, keep it in Kvist.

The next review should compare the two complete workflows, including
their costs and errors. Additional convenience syntax, protocols and
automatic core names can wait for evidence from those programs.

## Third milestone

**30 December 2026.** The candidate after `5398c314` lets scalar
protocol methods read records containing borrowed text. An application
can process whole rows while the snapshot lives and copy just the text
that must survive it. At this milestone, generic associated results still required
plain values.

### Application evidence

| Workload | Observation |
| --- | --- |
| [Station labels](../experiments/collection-contracts/text/README.md) | A hit, an empty hit and a miss allocate nothing while borrowing. A retained label costs one copy. After both source strings are released, seven bytes survive on a hit and four on a miss. Releasing the copy leaves zero. |
| [Invoices](../experiments/functional-vev/borrowed/README.md) at Vev `d4464453` | Three fields share addresses with stored facts. The invoice read and the missing message allocate nothing. After an explicit render and `v.close` only the message remains. Deleting it leaves zero live bytes. |
| Scalar methods on `books.Row` | The saved `(comp (filter available?) (map days))` and `count-if` read four rows with zero allocations. Three valid rows total 28 days including a zero-day term. Generated Odin calls the selected procedures directly. |
| [Full applications](../experiments/functional-vev/borrowed/README.md#remove-the-temporary-row-projection) at Vev `d81decd5` | Removing `Requested` and `(map request)` preserves 15 tracked tests in both builds and the invoice process checks. The unmodified release board passes both command and interactive checks. |

Vev reported the blocked predicate while this work was in progress.
The earlier compiler rejected `books.Row` because a nested recipient
contains strings. The predicate returns only a boolean. The mapper
returns an integer. Qualifying this input for scalar methods removes
the projection from the client while keeping the ordinary plain-value
check for associated results. No new syntax or automatic core names
were needed.

### What the compiler can establish

* [Named readers](../tests/compiler_optional_text_test.odin) distinguish
  literals, an unchanged argument, a direct string field and a clone.
  A literal alternative makes an input a possible source. A nonempty
  literal and a clone on different paths cannot share one destructor.
  The zero string can still accompany a fresh result.
* The audit follows both sides of `or-else` and can flag a later read
  after either owner is released. Destructuring and `try` use the
  same per-result information. A fresh fallback, a temporary owned
  reader argument or a potentially owned first slot can lose an
  allocation. Give the owner a separate binding and cleanup.
* Vev's opaque handle still has an application-defined lifetime. The
  recorded allocation counts measure these particular in-memory runs.
  They cannot prove that a string is safe after closing an arbitrary
  database. A borrow of a field can also be conservatively attributed
  to the enclosing record by the earlier scope-exit check.

### Package feedback from Vev

A Vev attribute macro generates `rank` and `rank-at` together. At
`5398c314` the public constant appeared private or missing. Calling just
the function left an unqualified `rank` in Odin. The compiler now
collects generated `def` and `def-` in the same expansion as `defn`,
respects visibility and preserves the colon of typed bindings during
the second pass. The [example](macros.md#exporting-generated-functions)
prints `7 15`. The [package checks](../tests/compiler_generated_members_test.odin)
also cover a private initializer, two packages generating the same
name, a shadowing parameter and field selection in sibling definitions.
A second Vev example, `(def sort-id rank.id)`, now emits
`a__sort_id :: a__rank.id`. Vev independently reported 17 passing
tests with an attribute expanding to a constant, two private functions
and a public overload. This addresses compilation. Editor discovery of
generated constants is a separate question.

At `7d682747`, a related example reported
`keep transform expects a known function with 1 parameters: x`.
Passing the member as `(keep read-x)` gave 3. Vev used
`(keep b.read-payment-days)` for the same reason.

```clojure
(defn read-x [n: int] -> [v: int ok: bool] (return n true))
(defn addr-x [b: bool] -> bool b)
(def x (overload read-x addr-x))
(transduce (keep x) + 0 ([]int [1 2]))
```

## Fourth milestone

**30 December 2026 · building on `7d682747`.** The example above now
returns 3. The same attribute can appear at a direct read, a write
location and a transformation. It stays an ordinary overload.

### One public name for a read and a slot

```clojure
(def- stored-days (keep b.payment-days))
(def- companies (comp (keep a.company) (take 1)))

(transduce stored-days + 0 rows)
(transduce stored-days add-term 0 rows)
```

* `keep` uses the item type reaching the step. `keep-indexed` adds the
  integer index. The [compiler checks](../tests/compiler_keep_overload_test.odin)
  cover ambiguous inputs, an invalid result pair, private members,
  shadowing and changes to cleanup when the selected body changes.
  The same choice drives emission, borrowing checks and call inspection.
* In a pair binding such as `[[name known] (a.company row)]`, a reducer
  can capture `name` and `known` when the applicable concrete declarations
  agree on the result types. Previously Odin reported
  `Undeclared name: name`. This is type information only.
* The [invoice comparison](../experiments/functional-vev/attributes/README.md)
  uses Vev `9cbef5a4`, which pins Kvist `7d682747`. Make the generated
  readers private and replace the explicit callbacks. Seven calls in
  the two clients give byte-identical generated test code. Both clients
  pass 20 tests in debug and optimized builds. Two stored values sum
  to 30 including zero. The first stored company aliases the snapshot.
  The measured reductions allocate nothing.

Vev advanced to `8fe427a7` during the comparison. The same two clients
now pass 24 tests each and still emit identical code. Vev's unmodified
`check.sh test` on that archive runs 185 tests in 30 functional suites
and 23 invoice tests in both debug and optimized builds. It also checks
the release board, journal, reservations, crew and invoice applications.
The audit continues to report the file handle at
`durable/pages/read.kvist:52`. The older `2dce405c` ownership report
remains byte-identical to the previous candidate.

### Which input supplies the bytes

The [import test](../experiments/collection-contracts/text/README.md#change-only-the-reader)
edits only the reader body. Selecting inputs `a a b b a` after the
caller deletes `a` produces `1 1 0 0 1` KVO005 warnings in all eight
runs. Direct, generic, statically passed and struct-keyed readers each
run with flat and packaged output. File size and timestamp stay fixed.

1. For a static parameter with an explicit string and boolean result,
   follow the body of the selected named procedure through forwarding.
   A fallback can supply a different owner. Both matter. Reject a
   known owned or mixed result discarded on a miss. Keep temporary
   owned inputs and fallbacks in separate bindings. One regression
   previously emitted an eager clone followed by a deferred delete
   before the caller could use the returned text.
2. A `Title` can select the text reader while a `Cost` selects an
   integer. The text reader borrows from a different argument. One
   positional argument must distinguish the concrete struct types
   without promotion. The [tests](../tests/compiler_optional_text_test.odin)
   cover a local key, a constructor, destructuring, `try`, `or-else`,
   a wrapper and a separate fallback. Matching result types by
   themselves cannot establish an owner.
3. This still leaves runtime callbacks, opaque database handles and
   arbitrary associated results outside the guarantee. The later
   [associated string check](../experiments/core-foundations/lookup/README.md#borrowed-text-in-an-associated-slot)
   permits proven views. Keep snapshots alive through the last read and
   clone only what needs to survive them.

### Constructor patterns in a private compiler

The [trial](../experiments/native-match/typed/README.md#matching-an-expression)
uses the first constructor to find the union declaration. An inferred
local preserves the type of the actual expression. Odin checks their
identity at compile time. A payload alone or a different union with the
same payload types fails. The planner stays in Kvist. Data patterns
retain their previous meaning.

```clojure
(match (observed result visits)
  (Decision :send (b.InvoiceRecipient :days 0)) 0
  (Decision :hold .UnknownAccount) -1
  (Decision :send (b.InvoiceRecipient :days n)) n
  (Decision :hold _) -2
  _ -3)
```

The [invoice comparison](../experiments/functional-vev/attributes/decisions.kvist)
wraps two existing payloads in a local union. Six decisions match the
ordinary `case` result with one evaluation each. The trial passes 21
tracked tests per build on the first snapshot and 25 on the second. Here `case` is concise. In the separate
retry example, nested field constraints and captures remove several
intermediate tests. Keep both examples in the syntax review.

### Next decision after the invoice trial

1. **Decide the native pattern boundary.** Keep ordinary `case` for
   branching on a tag. For nested patterns use the constructor trial
   as the starting point. Retain a final `_` for the empty union and
   reserve Data's existing patterns. Before enabling it in standard
   Kvist, settle private payload access and show one source-level
   diagnostic for a wrong subject type. Today the type check runs in
   Odin and a scalar subject can produce a second error.
2. **Keep the text proof ahead of the protocol surface.** Compare one
   ordinary struct-keyed reader with an experimental associated reader
   on the same borrowed inputs. Require agreement on the owner through
   a constrained wrapper, a named call, a miss, `try` and a cached
   adapter edit. Keep unknown and mixed origins rejected. Use the
   ordinary API while it satisfies Vev.
3. **Ask what the next application removed.** Check Vev's own navigation
   and invoice code against a pinned compiler. Count the public helpers
   it can remove and any remaining workarounds. Add core operations
   only when another domain shares the need.

## Fifth milestone

**30 December 2026 · building on `85912456`.** Native constructor
patterns now work in the standard compiler and REPL. The first
constructor selects a union declaration. A plain `case` remains a
short way to branch on payload types. Use a nested pattern when the
branch also depends on fields.

```clojure
(match event
  (Event :arrived (Parcel :express true :city city)) city
  (Event :arrived _) "sorting"
  (Event :delayed 0) "today"
  (Event :delayed _) "later"
  _ "unknown")
```

The [parcel example](../examples/language/match.kvist) emits a single
Odin type switch. The [planner](../src/kvist/core/internal/native_match.kvist)
is written in Kvist. The compiler embeds it and loads its private
macro table on demand. It can inspect declarations in the scope of
the call. User macros gain no public reflection API.

### What changed since the trial

* A subject runs once. Kvist checks its nominal type after expansion.
  Ordinary aliases, including re-exports, work. A bare payload and a
  different union with identical payloads fail at the match site.
  When only Odin knows the type, a compile-time guard keeps an invalid
  switch out of the specialization and reports a single error.
* Access follows the declaring package. A final `_` handles omitted
  variants and the empty union. Naming a private payload through an
  imported variant or a public alias remains an error. A public record
  can still ignore one of its fields without inspecting its private type.
  The [guide](language.md#constructor-patterns) describes the supported
  field tests and the bound on combined boolean coverage.
* The [comparison](../experiments/native-match/README.md) runs the
  reference macro and standard `match` against the same `case` results.
  Each passes 15 diagnostic probes and 108 reachability decisions
  over 12 inputs. The REPL uses types defined in the submission and
  earlier in the session. An invalid arm leaves the next query usable.
* [Nine memory tests](../experiments/native-match/ownership/README.md)
  cover a fresh build, a client edit with cached imports and optimized
  code. A new local union containing an inline record with a Data field
  previously lost two allocations for `(Packet :row (Row data))`.
  The union now releases that fresh payload. A separately bound record
  keeps its own cleanup. A captured Data result retains one reference
  through the end of its temporary subject's scope. This does not turn
  every native union into a managed type.

### Reader evidence and the limit of the proof

The [standard reader tests](../tests/compiler_optional_text_test.odin)
now cover fully supplied named arguments on ordinary overloads. A
label can occupy different positions in different members. The audit
follows the selected argument and `lifetimes --calls` reports both the
Odin group and the borrow source.

The original [reader comparison](../experiments/core-foundations/lookup/text/README.md)
uses the same input values in an ordinary overload and a constrained
protocol call. With direct string inputs the two paths agree through
a wrapper, a named wrapper call, `try`, a fallback and five builds
with a changing adapter body. Flat and packaged compilation each give
`12 12 2 2 12` KVO005 warnings. The two persistent warnings are reads
after deleting the fallback's owner. The safe reads allocate nothing.

In the private trial, a reader returning `key.text` from `(Caption s)`
lost a warning at a later read after `(delete s)`. The direct reader
preserved it. The [standard implementation](#borrowed-text-on-1-january-2027)
now carries the selected field through specialization. The regression
also checks that releasing a sibling field leaves this read valid.

### What Vev removed

Vev `bbe07a66` adopted Kvist `85912456`. Its attribute macro now makes
the generated scalar readers private. Two explicit helper names
disappeared from the invoice consumer. The public attributes work in
both saved and inline transformations. The reader implementations
remain private functions. There is no new Vev-specific operation in core.

Vev `2eccc472` adds reference transfers and approval checks. The
[comparison](../experiments/functional-vev/attributes/README.md)
reconstructs the earlier public readers in an archive. Restoring the
shipping field macro and catalog gives identical generated client code
at nine direct calls. Both variants pass 31 tracked tests per build.
Adding the local union comparison gives 32. The two earlier Vev
snapshots also pass with native patterns in the standard compiler.

The unchanged `2eccc472` archive passes 189 tests in 30 functional
suites and 30 invoice tests in each of the debug and optimized builds.
The release board and invoice process checks pass. The audit continues
to report the file handle at `durable/pages/read.kvist:52`. The older
`2dce405c` report is byte-identical to the preceding Kvist candidate.

### After native match

1. Preserve the field path as well as the input slot in a constrained
   reader. Use two fields with independent owners and swap them in an
   imported adapter without changing its signature. Require agreement
   between the audit, local lifetime reports and generated cleanup.
2. Check real Vev transfer decisions before proposing any larger pattern
   grammar. Keep ordinary predicates for guards and dot access for
   struct reads. A status field alone need not become a union.
3. Check editor navigation through pattern bindings and generated
   declarations. A user should be able to find the capture and the
   field declaration without reading the expansion. Keep internal
   planner operations private.

## Sixth milestone

**30 December 2026 · building on `423c28e0`.** The three checks from the
fifth milestone are complete. Vev also supplied two smaller examples
from a new application capability, building a view during recovery.

### What a library can ask the compiler to infer

One static function introduces a generic parameter. A second can use
the same parameter. A missing initial value can use `:default (zero A)`
when `A` follows from the first callback. The compiler specializes the
default at the call site and binds shared types before declaring the
forwarded procedures in Odin. The [language guide](language.md#calls)
and [execution test](../tests/compiler_static_forwarding_test.odin)
show both forms.

Vev `6a2e9e8f` pins Kvist `423c28e0` and supplies the initial value
explicitly. The [recovery comparison](../experiments/functional-vev/recovery/README.md)
removes eight empty `Log` constructions in an archive. Three calls go
through another generic function. Two nonempty prefixes stay explicit.
The invoice view also needs an explicit account selector. Both versions
pass 17 session and 33 invoice tests per build with memory tracking in
debug and optimized mode.

### Where the bytes live

The [standard reader](ownership.md#reading-a-text-field) follows a
selected field through aliases, named arguments and wrappers that
reconstruct the record with fields in a different order. A second field
can supply the fallback. If the record is bound, it can own both
allocations. An inline record passed to a proven reader lends existing
strings and leaves cleanup with the caller. This fixes a two-allocation
leak in `(pick (Caption left right))`. Constructing a fresh string inside
that temporary now gives a diagnostic at the allocation. Bind the
record before the call.

The original [reader comparison](../experiments/core-foundations/lookup/text/README.md)
adds the concrete associated type before the same walk. Across five
edits and cache lookups, 48 field probes per mode give
`25 25 24 24 25` KVO005 diagnostics at the expected reads. The other
28 KVO003 diagnostics in each build belong to bound records whose
initializers are deliberately deleted after transfer. Safe programs
run separately with tracking. The adapter still needs a common field
on every projected path. The experiment cannot prove the lifetime of
an arbitrary external handle. Keep a concrete function or overload
at that boundary. The projected field check now runs in standard Kvist.

### Does match help a real decision?

Vev `2eccc472` uses a preview flag and receipt text for two commands.
The [Request comparison](../experiments/functional-vev/requests/README.md)
gives both commands one decision and removes a parameter from each
signature. A private constant constructs the preview once. An empty
union and an empty approval both fail closed. The CLI grows by 11 code
lines. Keep the ordered checks inside the lower-level transfer operation.
One marker record is insufficient reason to change union syntax.

In [editor queries](tooling.md#symbols), the field and binding in
`:city city` now have separate identities. Each arm owns its captures.
Use the cursor position to navigate through a renamed import, a type
alias or a generated declaration. The source index never needs to
run a user macro to find the pattern. Ordinary dot access still needs
receiver type information.

### Verification

Standard and expanded builds each passed 1,596 compiler tests and 33
CLI tests. The December Odin build passed the 215 focused tests, 33
CLI tests and the nREPL checks. The position queries passed 28 CLI
integration tests and 13 Emacs tests. The five text memory tests
passed in debug and optimized mode.

On the unchanged Vev `2eccc472` archive, 30 functional suites passed
189 tests per build, followed by 30 invoice tests per build and the
application checks. The conservative KVO008 at `durable/pages/read.kvist:52`
remains. The older `2dce405c` ownership report is byte-identical to the
previous Kvist candidate.

### After the recovery comparison

1. **Test a shared library contract on two real sources.** Compare
   recovery with an independent file or row reader. Exercise a named
   transformation, zero demand, early stop, failure after partial
   progress and cleanup of an explicit seed. Identify what ordinary
   Kvist and the current reduction contracts already express before
   proposing a new core operation. In Vev, the writer still requires
   validation through the end of the journal even when a consumer stops.
2. **Keep field tracking available to tools.** Connect a concrete
   receiver type to a dot access in an unsaved buffer. Preserve the
   current source-only path for lexical bindings and constructor labels.
   Test shadowing and a changed import before adding broader inference.
3. **Keep the public lifetime boundary narrow.** Revisit associated
   text when an independent client needs it. Require a check for a
   changed descriptor, a call through an opaque alias and storage that
   expires before the result. Avoid adding a lifetime syntax to solve
   a single database example.

## Seventh milestone

**30 December 2026 · building on `b7948193`.** The shared library
contract from the previous milestone fits in an ordinary Kvist function.
Keep the focus on independently useful libraries written in Kvist. Use
the compiler when application code exposes a specific limitation.

### Two readers, one loop

A source already knows how to open a resource, parse an item and
record an error. [`coll.reduce-cursor`](protocols.md#reading-from-a-cursor)
takes the reducing step, seed, reader function and cursor pointer.
The reader supplies an item and a presence flag. The step supplies
the new accumulator and a stop flag. The loop returns that accumulator
before requesting another item. Its caller owns the cursor throughout.

| Decision | [Daily temperatures](../experiments/collection-contracts/rows/README.md) | [Vev journal](../experiments/functional-vev/journal/README.md) |
| --- | --- | --- |
| What can leave the reader? | A signed integer parsed before the buffer is reused | A stamp copied out of a rotating database window |
| Zero demand | Skip opening the file | Skip the consumer and validate the entire journal |
| A complete prefix | Stop parsing, close the file and check the report | Stop offering stamps and resume validation from the same cursor |
| Failure after partial progress | Discard the owned history, including the initial values | Discard all IDs and refuse to publish a writer |
| Full history | Running heating demand from a prior balance | Number of edits at each revision |

Both adapters reuse a saved transformation with existing `arr.into!`.
The [ledger](../experiments/collection-contracts/cursor/main.kvist)
also demonstrates how to resume a forward-only source. No new protocol
or syntax is required. An error can end a reduction with partial data.
The consumer still has to decide whether those data are usable.

### What belongs in core

[The same function](../examples/collections/running-balances.kvist)
can compute a final balance with `reduce` or a complete history with
`reductions`. The latter stores the seed and one result per item.
`run!` applies a void function in order and builds no collection.
Both are [ordinary core operations](packages.md#a-final-value-a-history-or-an-effect)
over `Reducible`. The only change in Odin registers their automatic
names. The reader helper stays qualified in `kvist:coll`.

Keep the native and managed cases in the same test run. Putting
`data.count` directly in the capacity overload brought Data code into
unrelated native programs. A zero capacity hint for unknown sources
and `identity` for the initial value preserve ordinary value semantics
and retain managed seeds. The native example emits no Data runtime.
Vev's sharing and projection benchmarks still select their own `run!`
procedures with one and three arguments respectively.

### A query that can stay in a library

The [ranking trial](../experiments/collection-contracts/extrema/README.md)
implements `min-by` and `max-by` in one Kvist package. It evaluates one
key per item and keeps the first item on a tie. The result shape matches
the existing array and Data packages, including a successful nil and an
empty input. A compressed signal has neither size nor random access.
The [task query](../experiments/functional-vev/journal/README.md#choosing-a-task)
scores each task by reducing a second index of direct dependents. It
works with the same library.

The [import comparison](../experiments/collection-contracts/extrema/README.md#what-does-the-import-cost)
shows why the trial stays explicit. The small package emits less Odin
when used alone and adds 76 lines when the program already imports
`kvist:arr`. A numeric score can outlive a
read. A borrowed text key needs storage that survives later calls.

### Verification of the shared loop

Standard and expanded builds each passed 1,598 compiler tests and 33
CLI tests. The December Odin build passed installation, all 217 focused
tests, 33 CLI tests and nREPL. The core, ledger, file and ranking suites
passed 47 tests in both debug and optimized mode with memory tracking.
A separate million-entry ledger check visited the input once and
matched an independent running total.

On Vev `42f40548`, all 30 unchanged functional suites passed 197 tests
per build, followed by 33 invoice tests per build and the application
checks. The only ownership warning was the known KVO008 at
`durable/pages/read.kvist:52`. The older `2dce405c` report was unchanged.
In the temporary archive the [journal and task comparison](../experiments/functional-vev/journal/README.md)
passed 22 session, 15 task and three set tests per build. The two-line
replacement in `reduce-ids` is a candidate for Vev to adopt independently.

### After the cursor comparison

1. **Test reuse in existing packages.** Compare delegation to the
   ranking algorithm with the current array and Data implementations.
   Check native-only output, empty input, tie order, retained results
   and selection by a borrowed key. Preserve the existing public names.
2. **Try bounded batches on a real reader.** Count allocations and
   source reads on the file and a second source. Decide how a short
   final batch, early exit and a failed write affect the owner. Start
   with a Kvist library and a caller-supplied buffer.
3. **Keep the tooling work focused.** The [receiver-type and lifetime
   checks](#after-the-recovery-comparison) still stand. Take them up
   when they block a library or a concrete editor operation.

## Eighth milestone

**30 December 2026 · standard library following `83aff354`.** A single
[weather example](../examples/collections/peak-readings.kvist) combines
two new library operations. A caller supplies space for three readings
and selects the peak of each group. A tie goes to the earlier reading.
Five readings produce two results. No Data runtime is emitted.

### Share the decision and keep the traversal

The [selection rule](../src/kvist/coll/rank/rank.kvist) is one Kvist
source macro. It takes the reducer as an argument. `coll.min-by` and
`coll.max-by` use the public `Reducible` contract. The array and Data
packages supply their own reducers and keep their existing signatures,
validation and cleanup. Directly importing all of `kvist:coll` from
`arr` brought unrelated code into small programs and broke existing
package and REPL tests. Keep the new names behind an explicit import.

[Comparing generated Odin](../experiments/collection-contracts/extrema/compat/README.md#comparing-generated-code)
shows a fixed cost of 727 bytes in the array examples and 1,750 bytes
in the Data examples. The extra source for selection over a count-only
program stayed the same in each package. A key computed by a closure
exposed a leaked temporary input. The compiler now applies normal
argument cleanup after specializing that callback. A generic function
can also forward different key types for the same concrete Data input.

### Keep ownership and completion explicit

[Bounded writes](packages.md#writing-bounded-batches) use a synchronous
writer, one caller-owned buffer and a separate final call. A stop after
five full groups of four took 20 offers from a million-item source
with zero allocations. A file reader can report an error after the
last full group. Inspect its status before calling `batch.finish!`.
Discard staged writes if the application requires an atomic result.
Use [explicit cleanup](data.md#reusing-a-data-buffer) for fixed arrays
of owned Data references. Dynamic Data arrays already clean their slots.

Vev `9c697dbe` adopted `coll.reduce-cursor` independently. The
[buffered comparison](../experiments/functional-vev/journal/README.md#indexing-a-buffered-journal-in-batches)
uses its unchanged stamp adapter to stage an index. Reads cross buffer
boundaries. A failed write or a file shortened after opening prevents
publication. Vev also reported that a runtime upper bound on an inline
slice of enum values failed in Odin. The [corrected expression](ownership.md#views-into-local-arrays)
evaluates its operands once and rejects escaping views. Vev independently
checked all 78 rows of its pair benchmark on `e5045d53`. All columns
except timing matched the local-binding version.

### Evidence

Both standard and expanded builds passed 1,599 compiler tests and 33
CLI tests each. The December Odin build passed installation, 219 focused
tests, 33 CLI tests and nREPL. Both debug and optimized runs passed
the batch, selection, array and Data suites with memory tracking. On
Vev `9c697dbe` the 30 unchanged suites passed 210 tests per build and
the invoice application passed 33 per build. The known KVO008 remains
at `durable/pages/read.kvist:52`. The buffered comparison passed 25
original and 28 extended session tests per build. The older `42f40548`
journal and task checks still pass. The `2dce405c` ownership report
is byte-for-byte unchanged.

### After bounded batches

1. **Decide how to resume after lookahead.** The [frost trial](../experiments/collection-contracts/runs/README.md)
   computes run lengths in constant space and agrees with `arr.partition-by`
   on 511 inputs. It consumes one item of the next run to detect a
   boundary. Try a resumable cursor on a file and an ordered application
   index. Verify that stopping and resuming loses no items before offering
   a general library operation.
2. **Compare keyed summaries.** Contrast a single pass maintaining a
   count per key with `group-by` followed by counts and with the
   [Vev task query](../experiments/functional-vev/journal/README.md#choosing-a-task).
   Measure repeated queries, memory and key lifetimes. Reuse existing
   map and reduction operations before adding a core name.
3. **Keep the library in charge.** Keep concrete adapter errors and
   cleanup visible to callers. Use these two programs to decide which
   guarantees a reusable transformation needs for completion, early
   termination and failed input. Defer new syntax and protocol methods
   until an application demonstrates a missing guarantee.

## Ninth milestone

**30 December 2026 · standard library following `5776dc4c`.**
The [frost example](../examples/collections/frost-spells.kvist) takes
one spell, then resumes the reader with the same saved rule. A run
ends when the key changes. That means reading one day ahead, including
when the consumer asks for only one run. A cursor, a state and one
key slot suffice. The example emits no dynamic array or Data runtime.

### How to choose a consumer

| Question | Library operation | What stays live |
| --- | --- | --- |
| How long did each uninterrupted spell last? | [`runs.next!`](protocols.md#resuming-at-a-change-of-key) | One pending key, the cursor and its status |
| How many readings had each key, regardless of order? | [`coll.count-by`](packages.md#counting-by-a-key) | One native map entry per distinct key and the storage behind any borrowed keys |
| Can another input add to the same totals? | `coll.count-into!` | The caller's existing map |
| Can the output of a saved transform go directly to a writer? | [`batch.transduce!`](transforms.md#sending-transformed-items-in-batches) | The writer state and a caller-sized buffer |

Each operation is written in Kvist. Keep these names qualified. They
ask the caller to choose a representation, manage a cursor or own a
buffer. The ordinary `Reducible` contract still suffices for traversal.

### What the comparisons settled

* [Pausing on files](../experiments/collection-contracts/runs/README.md#resuming-at-the-next-run)
  and [on two Vev indexes](../experiments/functional-vev/summaries/README.md)
  requires saving the first key of the next run. Each item is classified
  once. Clean end returns the last run. Failed input suppresses it.
  Neither terminal state reads again.
* On [8,192 readings](../experiments/collection-contracts/counts/README.md)
  with four keys, ten passes used 370 allocations for grouping, ten
  for fresh count tables and one for a reused table. In Vev a single
  narrow query favored direct lookup. Repeated broad queries favored
  counting once on the same snapshot, at 37,120 bytes of peak storage.
  Keep both plans available. One lookup and a full scan have different
  costs even if their results agree.
* A [saved transformation on journal stamps](../experiments/functional-vev/journal/transformed.kvist)
  can stop before the last frame. A corrupt frame beyond the quota
  still prevents publishing the final group. A consumer deciding
  to stop, an input finishing successfully and a writer committing
  are three separate events. Keep completion explicit.

### A saved rule can replace a source adapter

The [third Vev plan](../experiments/functional-vev/summaries/README.md)
replaces a dedicated source type, a reducer and a registration with
`(comp (filter requirement?) (map target))`. An [ordinary Kvist macro](../src/kvist/coll/tally/tally.kvist)
supplies the typed reducer to `transduce`. Both counting plans matched
the direct results and used the same eight allocations. A second use
on a [weather file](../experiments/collection-contracts/rows/counts.kvist)
checks the accepted count separately from the number of distinct keys.
Keep this consumer local while its relationship to `frequencies` and
the ownership of keys remain open.

### Compiler findings from the applications

Vev `5954b496` pinned `5776dc4c` and adopted `kvist:batch` in its session
tests. Follow-up reports led to three small reproductions. A top-level
slice containing an earlier runtime rule needs package storage.
Discarding all plain results in `[_ _]` must evaluate the call once.
A public enum alias must expose its members across package boundaries.
The candidate covers typed and inferred slices, discarded owned results
and private or misspelled enum members.

Two more cases came from library code. A writer inside a reducer can
capture a local from the enclosing function. A returned Data literal
such as `[v]` retains its members, so the original binding still needs
cleanup. The latter also affects named return slots and sets.

**Lifetime gap at this milestone.** A native map owns its buckets.
A borrowed string key still needs its original bytes. At this point
the ownership audit accepted a [map returned from a temporary](../experiments/collection-contracts/counts/README.md#who-owns-the-keys)
whose keys would dangle. The [return check](ownership.md#returning-a-count-map)
now covers the count and array examples. Keep the owner visible through
the last use or choose managed keys.

### Verification of the ninth milestone

Standard and expanded builds each passed 1,601 compiler tests and
33 CLI tests. December Odin passed the isolated installation, 222
focused tests, 33 CLI tests and nREPL. The [batch demand check](../experiments/collection-contracts/batches/transforms.kvist)
covers 26,880 cases. The file, batch, count and run suites passed 50
tests with memory tracking in both debug and optimized builds.
The same suites also passed with the experimental switches enabled.

Vev `5954b496` passed all 216 functional tests and 41 invoice tests
per build. The journal comparison passed 28 original and 29 extended
session tests per build. The [three task queries](../experiments/functional-vev/summaries/README.md)
matched on both snapshots. Vev development revision `a1ffb3c7` passed
123 durability tests per build and the recovery checks with 77 process
stops and eight damaged tails. These suites overlap. The only ownership
warning in these two application checks remains KVO008 at
`durable/pages/read.kvist:52`. The older `2dce405c` comparison still
produced the same ownership report.

### After resumable runs

1. **Make borrowed map keys visible.** Start with a function returning
   counts over temporary Data, then the same function taking a live
   caller-owned source. Track the key's owner through a projection,
   a reducer and a returned map. Distinguish copied numbers, static
   strings and borrowed text. Verify both diagnostics and `lifetimes`
   before widening the public counting API.
2. **Consolidate counting.** Compare the tally trial with
   `frequencies` and `coll.count-into!`. Test a single library reducer
   on untransformed items and projected keys, including duplicate keys,
   map reuse, zero demand and a failed reader. Keep the three measured
   Vev plans as checks on work and storage. Prefer an existing name
   if the ownership and output contracts agree.
3. **Keep general transformation steps experimental.** A bounded writer
   can already be the final consumer. Test a buffered step *between*
   a projection and a second consumer against the same cancellation,
   reader failure and cleanup cases. Decide whether one ordinary Kvist
   interface can replace any of the private descriptors. Preserve
   existing `def`, `comp` and `transduce` syntax.

## Tenth milestone

**30 December 2026 · following `d8593740`.** Native `frequencies`,
`coll.count-by` and `coll.count-into!` now share the [same Kvist
reducer](../src/kvist/coll/tally/tally.kvist). Data frequencies keep
their structural equality and managed keys. The experimental
`tally.into!` accepts a saved rule and counts the outputs it receives.
That count can exceed the number of keys. Keep its name qualified while
the explicit output type and return contract differ from `count-into!`.

### What the shared loop buys us

On [8,192 readings](../experiments/collection-contracts/counts/README.md),
ten passes over four keys took 370 allocations with grouping, ten with
fresh count maps and one with reuse. With 1,024 keys the corresponding
counts were 10,330, 90 and nine. Adding a saved transformation to the
reused table preserved the allocation count and peak storage in both
cases. The measurement now invokes the macro inside `when` in a loop.
Odin 2026-09 lost the range variable of a procedure literal in an
`if` header. The [regression](../tests/compiler_transforms_test.odin)
checks that staging the entire condition preserves short circuiting.

A native map can own its buckets while borrowing text from its input.
[Returning a count map](ownership.md#returning-a-count-map) now reports
the expiring owner for recognized Data projections. The caller can keep
a source alive through the final lookup or choose independent Data keys.
Use `lifetimes --calls` to see which argument supplies the bytes. The
check covers simple calls, wrappers and local bindings. Updates to an
existing map and arbitrary projection bodies still need review.

### A buffer between two consumers

The [group adapter](../experiments/collection-contracts/pipeline/README.md)
uses one Kvist source macro and `coll.Reducible`. An upstream rule fills
the buffer. The downstream consumer sees one independent summary per
group. A downstream stop cancels further offers. A successful source
check permits a short final group. A failed check withholds that group,
and the application decides whether to keep earlier results.

This worked on a million readings with three integer slots and no
allocations during reduction. It also worked on [Vev task pages](../experiments/functional-vev/summaries/README.md#a-page-between-two-transforms).
Keep the adapter in the experiment. It requires two rules and explicit
status handling. General steps inside one `comp` still need a contract
for completion, errors and storage shared across calls.

### Application checks

At Kvist `38f66041`, the [Vev journal comparison](../experiments/functional-vev/journal/overloads.py)
ran against an archive of `bb3e0f9b`. Both the original calls and
the overloaded variant passed 39 session and 44 invoice tests each
in debug and optimized builds with memory tracking. Session client
Odin matched after normalizing the two selected names and package
paths. The existing KVO008 at `durable/pages/read.kvist:52` remains.
An unambiguous positional call can now use its selected member's
default arguments and ownership contract. Named arguments and local
overload groups retain their earlier rules.

Vev `908c1a34` passed 13 task and six summary tests in each build with
no warnings. All 198 measurements agreed on the query results. The
direct plan allocated nothing. Both counting plans used eight allocations
and peaked at 37,120 bytes. The application checkout and pin are unchanged.

### Verification of the tenth milestone

Kvist `38f66041` passed 1,605 compiler and 33 CLI tests in each of
the standard and five-switch builds on macOS arm64 with Odin 2026-09.
The 60 tests across counts, pipelines, rows, batches and runs passed
with memory tracking in debug and optimized mode in both configurations.
The [reader edit check](../experiments/collection-contracts/counts/verify.py)
rejected the borrowing variant on two successive builds and reused
the original cache entry when the static reader returned. The CLI
reference suite passed 28 tests and Emacs passed 13.

With the expanded test list at `66d9b953`, the December Homebrew
Odin 2026-12a and LLVM 22.1.8 passed isolated installation and upgrade,
226 focused compiler tests, 33 CLI tests, the tracked suites, nREPL
and both REPL configurations. The experimental compiler and generated
packages also cross-compiled to Linux amd64, arm64 and i386, Windows
amd64 and Darwin amd64. Those targets received object and type checks.

A separate property run found a conservative KVO005 when returning a
nested record that contains three cloned strings. Kvist `d8593740`
reports the same warning with identical generated Odin. The
[ownership correction](#verification-after-the-ownership-correction)
landed separately from the collection work.

### After shared counting

Try one update policy on a single lookup and a stream of repeated keys.
Require a presence flag for a stored zero, preserve the final update on
early stop and compare two independent sources. Use a Vev query needing
more than a count. Keep the choice between a new result and a caller-owned
mutable table visible. Revisit the public interface after comparing
these programs with existing map and Data operations.

## Eleventh milestone

**30 December 2026 · library trial on the compiler from `b0d8a317`.**
A policy receives the previous value, a presence flag, the key and
an incoming value. It returns the new value and a stop flag. The
[trial](../experiments/collection-contracts/keyed/README.md) uses two
ordinary Kvist functions. `update-entry!` handles a single event.
`by-key!` forwards events from a `Reducible` to the same operation.
The caller supplies the destination map. An update that requests a
stop is visible before control returns to the caller.

* A toll bill and a compressed stream can share one account per gate.
  Two adjustments followed by one visit reach a spending limit without
  reading the remaining 999 visits. A reserved three-entry price table
  handled 30,000 visits without further allocations.
* The same pricing policy works with [immutable snapshots](../experiments/collection-contracts/keyed/snapshots.kvist).
  It distinguishes a free gate from an unknown gate. The Data wrapper
  uses `contains?`, `get` and `data.assoc` so the previous price list
  remains available.
* A [Vev scan](../experiments/functional-vev/summaries/README.md#preview-a-shared-prerequisite)
  records the first pair of tasks sharing a prerequisite. On a complete
  conflict-free scan the caller can preview a proposed link using the
  same policy. An existing link remains harmless. A new second dependent
  identifies both tasks. A separate snapshot and reverse index check the
  result on both database representations.

All ten keyed tests passed in debug and optimized builds with memory
tracking on the standard and expanded compilers. Vev `908c1a34`
passed 13 task and seven summary tests in each configuration and both
optimization modes. The standard compiler also passed those tests on
`5954b496`. The benchmark still checks the three counting plans. It
does not time the new preview.

### Verification after the ownership correction

Kvist `b4769c2c` recognizes a cloned string stored in a record and
returned with that record. The compiler matches the assignment and
store at the same constructor argument and checks the return in the
same block. The caller releases the field once. A trimmed view and a
string scheduled for deletion still produce KVO005. All 15 ownership
properties passed 50 cases each in both compiler configurations.

With Odin 2026-09 on macOS arm64 the standard and five-switch builds
each passed 1,606 compiler and 33 CLI tests. The reader edit check
passed with both compilers. The CLI reference suite passed 28 tests
and Emacs passed 13. With Odin 2026-12a and LLVM 22.1.8 the isolated
installation, 226 focused compiler tests, 33 CLI tests, 48 tracked
suites, nREPL and both REPL configurations passed. The five targets
listed in the [tenth milestone](#verification-of-the-tenth-milestone)
passed object and type checks again. No target binaries ran.

The ten per-key tests and the 60 collection tests from the tenth
milestone passed with memory tracking in debug and optimized builds
on both compilers. On the standard compiler Vev
`908c1a34` passed 13 task and seven summary tests in both modes.
Vev `bb3e0f9b` passed 39 session and 44 invoice tests with separate
and overloaded readers in both modes. The known KVO008 at
`durable/pages/read.kvist:52:43` remains. The generated session clients
matched after normalizing names and package paths. The older
[contact fixture](../experiments/data-integer-ranges/generated/vev/README.md)
on Vev `2dce405c` produced the same JSON report as at milestone nine,
including all 498 warnings at 373 positions.

### After per-key updates

Keep these helpers in the trial. The stop signal belongs to the
consumer. The choice of mutable table, persistent result and cleanup
belongs to the caller. The two applications share a policy shape, but
their storage requirements differ. For plain counts keep using
`coll.count-into!`. For a native map in iteration order use
`core.reduce-kv`. For a new immutable value use `data.update` or
`data.assoc` when presence matters.

Next compare construction from an existing reducible with `into` and
a small builder written in Kvist. Start with an empty result, repeated
keys and a failed input. Verify which side owns a partially built result
and whether an existing operation can express that rule. Keep the
[callback limitation](../experiments/collection-contracts/keyed/README.md#callback-boundary)
as a separate compiler question. A typed callback suffices here.

## Twelfth milestone

**31 December 2026 · construction and partial input.** Work continues on
`review/kvist-native-main` from local `main` at `118eeacb`. Replaying
the 56 changes following the equivalent tree at `9fa0d880` produced
`9ce857de`. Its files match the earlier review tip `795d839e`. The new
branch retains the local history.

### Choose the duplicate rule and the owner

The [construction trial](../experiments/collection-contracts/construction/README.md)
uses the same projection on a slice and a compressed signal. For a new
native table with the last value per key, `into` already suffices.
The local `build.put!` adds a write count and preserves unrelated entries
in an existing destination. A `take 2` in the `into` pipeline stops
after two offers even if they share a key. On two channels the fresh
table used the same live bytes and allocation count for two and 20,000
offers. The reserved table needed no further allocations.

A [weather file](../experiments/collection-contracts/construction/checked/main.kvist)
failed on the fourth row. Direct writes left three assignments in the
destination. A checked replacement retained the previous lookup and
released the provisional table. Replacing from an empty file succeeded
and cleared the old table. The same distinction matters in
[Vev](../experiments/functional-vev/summaries/README.md#refresh-bookmarks-from-the-project-index).
The first task at each priority is a useful bookmark. A direct `into`
keeps the last task instead. The first-task reducer checks the source
before replacing the index on both database representations.

For an [immutable snapshot](../experiments/collection-contracts/construction/snapshots/README.md),
`into` can materialize Data entries and then add them to a previous map.
A single `reduce` with `data.assoc` avoids that intermediate vector and
can return the original snapshot as soon as an invalid entry appears.
The failing trial stopped after three offers with 1,000 remaining.

### Compiler changes driven by callers

* A projection can declare `(map.entry $K $V)` as its result. The
  destination supplies both type arguments. Named and overloaded
  projectors reject mismatched key and value types.
* The two-argument `into` with a Data destination and a native reducible
  now diagnoses the incompatible source in Kvist. The existing Data
  overload takes sequential Data. Native arrays keep their own overload.
* [Generated bindings](packages.md#fields-of-package-bindings) acquire
  their package prefix before field validation. Vev's `a.owner-attr.key`
  resolves through two macro expansions. A private binding and an
  unknown field still fail, including after a cached import changes.

### Verification of the twelfth milestone

On macOS arm64 with Odin 2026-09, Kvist `aecd971c` passed 1,612
compiler tests, 33 CLI tests and 750 ownership checks in each of the
standard and five-switch configurations. The 12 construction tests
and 22 keyed and file tests passed with memory tracking in debug and
optimized builds on both compilers. The [separate ownership control](../experiments/collection-contracts/construction/README.md#a-separate-ownership-control)
also passed both ways with one expected KVO008. The CLI reference suite
passed 28 tests and Emacs passed 13.

Vev `908c1a34` passed 13 task and nine summary tests in both modes
on both compilers. The standard compiler repeated the run on `5954b496`.
A separate copy of the invoicing example returned 3 for the generated
owner key on cold and warm builds. All 44 invoice tests passed on both
compilers with the direct `b.terms.key` calls. The known page reader
warning remained at `durable/pages/read.kvist:53:43` in that copy.

Odin 2026-12a with LLVM 22.1.8 passed the installation check, 231 focused
compiler tests, 33 CLI tests, 51 tracked suites, both REPL configurations
and nREPL. The expanded compiler passed object and type checks for
Linux amd64, arm64 and i386, Windows amd64 and Darwin amd64. These
were cross-compilation checks. Execution was limited to macOS arm64.

### After checked construction

This was the starting point for the [shared ownership work](#current-priorities) at `bba8a185`.

Keep `build.put!` local. No new collection protocol is needed for the
three destinations above. Next establish when a reducer can safely
receive the address of a fresh map. The [optional result control](../experiments/collection-contracts/construction/optional/main.kvist)
returns a table or `nil false`. KVO008 currently requires attention at
the caller. A separate Vev test on `b1e2290b` with the bookmark reducer
from `feb65971` leaked 320 bytes when the caller omitted cleanup. An
explicit deferred delete brought the Vev variant to ten passing tests.
In the smaller control, `:defer` releases the result once on both paths.
The checked refresh keeps ownership with the caller and passes without
that warning.

Require evidence across the selected call and the reducer before
inferring automatic cleanup. A pointer retained by the callback, a
borrowed return, a replaced table and a scheduled deletion must remain
separate cases. Compare generated cleanup and tracked memory with the
working caller-owned implementation.
