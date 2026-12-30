# Programming against abstractions

**Current plan · agreed 30 December 2026 · starting at `3ce877cd` on
`review/kvist-native`.** This sets the priorities after the
[ninth candidate](release-candidate-plan.md#ninth-candidate-work).
The [design principles](design-principles.md) stand. The
[experiment inventory](experiment-status.md) and the language guides
describe what users can rely on today. See the [first](#first-milestone) and
[second milestone](#second-milestone) for results and the next decision.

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

The shares guide effort over several milestones. They are not quotas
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

Prioritize library reuse. Test a second common application operation
against a native source and a Vev view. Start with lookup and update
or keyed reduction. Compare the code, allocations, stop behavior and
cleanup with the existing implementation. Keep `single` an explicit
trial until its scope for managed and borrowed values is understood.
Promote a library interface when its contract is useful outside Vev.

Borrowed text remains the next significant compiler boundary. Keep the
concrete reader in Vev until the compiler can distinguish a borrow,
static text and a fresh allocation on each exit. Wider callback
protocols, automatic iterator registration, arbitrary associated tuples
and inline adapters stay experimental. Revisit the other tracks at the
next application milestone. No Vev rollout, Odin pin or release follows
automatically from these tests.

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

This answers part of the question about callable attributes. A named
protocol method works in higher-order code. An attribute object still
needs a reader. The plain projection here materializes an array. It
does not establish zero-copy navigation or the lifetime of returned
text. Keep direct reads as the baseline.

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
  results. Bind resource-bearing results explicitly. Keep
  [conditional DB handles](../experiments/functional-vev/README.md#open-question-about-conditional-writes)
  separate until both branches have sufficient lifetime evidence.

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
