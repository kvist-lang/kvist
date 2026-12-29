# First Kvist implementation results

25 December 2026 · [Design review](design-review-2026-12-25.md) · [Implementation plan](implementation-plan.md)

## Collection abstractions

On 27 December 2026 the [collection plan](collection-architecture.md)
started from a source implementing only `coll.Reducible`. At `2ec779c3`
eager filtering, mapping and reduction worked, but the corresponding
transform required an iterator. The [tracked suite](../experiments/static-extensions/reduction-only/main.kvist)
now accepts all three forms. For input 1 through 3 they give 10, 10 and
[4, 6]. The scalar pipeline records zero allocations. A 1,000-case
comparison checks both returned values and source pulls for combinations
of input length, drop and take.

The [emitter](../src/odin/kvist/emit_reduction_transforms.odin) keeps
mutable state and cleanup in the caller. A typed callback updates that
state and returns a stop bit. For a zero quota the consumer evaluates
the argument expressions and skips the reduction. The [verifier](../experiments/static-extensions/verify.py)
checks the direct adapter call and removes and restores adapters on a
warm cache and in the REPL. An unrelated protocol sharing the same
operation cannot install the fallback.

The direct and callback paths share the pipeline body. The [exit tests](../examples/coverage/packages/transform-exit-tests.kvist)
cover quotas at several depths, aborting an expansion, disposal and
retention of fresh Data elements in native arrays. A separate development
comparison exercised 160 cases across four direct consumers. Tracked
tests also exposed missing cleanup of returned generic `into` arrays
and of managed items selected from generic named results. Both now
have regressions in the standard suite.

[First, second and last](../src/kvist/coll/algorithms.kvist) add three
automatic operations to the previous 19. A [custom reducer](../experiments/static-extensions/stdlib/main.kvist)
offering 100 items recorded 1, 2 and 100 visits. The presence flag
distinguishes an absent item from zero or Data nil.

The [library experiment](../experiments/library-transducers/README.md)
implements filter, take, partition-all and a driver in ordinary Kvist.
The scalar control and the built-in transform each pulled five items,
returned 9 and allocated nothing. Grouping allocated one buffer and left
zero bytes live. Testing two buffers revealed a [callback identity problem](odin-compatibility.md#forwarding-constant-procedures)
that also affected `not-any?` and `not-every?` with different predicates
of the same type. The compiler now distinguishes those calls. The
experiment still requires explicit state, wiring and completion order.

### Scalar timing and verification

The [scalar comparison](../experiments/library-transducers/README.md#repeating-the-scalar-comparison)
ran on an Apple M1 Pro, macOS 15.5 arm64, with Homebrew Odin
`dev-2026-09:a2fb372b7`, LLVM 22.1.8 and `-o:speed`. Five executions
each rotated the order for 18 rounds. We excluded the first three rounds
of each execution and measured after the compiler tests had finished.
Each implementation summed the first million matches. All checksums
and pull counts agreed, with 3,444,442 to 3,444,448 input items per round.

| Implementation | Median, 75 samples | Middle 50% |
|---|---:|---:|
| Handwritten loop | 3.077 ms | 3.061–3.160 ms |
| Fused transform | 3.090 ms | 3.063–3.158 ms |
| Library fold | 3.082 ms | 3.063–3.172 ms |

Inspection with `otool -tvV` showed no `bl` or `blr` instructions inside
the timed regions between the clock reads. The medians were closer than
the run-to-run variation. This supports keeping the driver and these
steps in Kvist for this workload. It says little about buffered pipelines,
larger payloads, other targets or unoptimized builds.

Both the standard compiler and the compiler with all five experiments
enabled passed 1,293 compiler tests and 33 CLI tests each. The final
native matrix ran 437 tracked tests across 32 suites, nREPL and the
mandatory LLVM check. Separate cold and warm runs and optimized package
tests passed for 28 reduction-only tests, 12 library tests and nine core
tests. The static extension verifier exercised adapter edits in the REPL.
The typed macro comparison produced identical Odin and diagnostics for
all 100 example programs. Vev, Kimen and Ro Agent Ops passed their
focused application checks with the existing 604, 13 and 24 warnings
respectively.

We also checked the generated test packages and inspected the benchmark
object headers for Linux amd64 and arm64, Windows amd64 and macOS amd64
and arm64. Only macOS arm64 was executed.

## Reusable transforms and library composition

On 27 December 2026 the [binding verifier](../experiments/transform-bindings/verify.py)
compared the same slice reduction written inline, with `def` and with
`deftransform`. All three produced byte-identical Odin. At `10f7f7d0`
the ordinary definition had failed runtime type inference. The new
[example](../examples/collections/reusable-transforms.kvist) uses one
billing rule for revenue (195) and a payment history (100 and 45).

The [tracked tests](../experiments/transform-bindings/main.kvist) count
one quota call for two uses of a local binding and two calls for the
existing per-use declaration. Rebinding a scalar or managed value leaves
the captured value intact. A copied pointer observes later changes to its
target. The scalar pipeline binds once and runs twice without allocating.
The [push tests](../experiments/transform-bindings/push/main.kvist) check
demand and early termination on a source implementing only `Reducible`.

[Compiler tests](../tests/compiler_transform_bindings_test.odin) cover
forward aliases, names in editor queries and replacement in the REPL.
A package can export a transform and keep its helpers private. Changing
an imported limit without changing file size or modification time,
hiding the export and restoring it all agree with a fresh build.
The static extension suite exposed a missing index initialization when
a package emitted a field access as its first expression. The emitter
now initializes the index on lookup.

A [Kvist composer](../experiments/library-transducers/xf/compose.kvist)
now generates the calls between library steps. The [comparison](../experiments/library-transducers/auto.kvist)
covers 2,250 configurations with one buffer and 450 with two, on both
native slices and a reduction-only source. It also checks lifecycle
events, failures and zero demand. Two integer buffers require two allocations
and leave zero bytes live. Groups borrow their storage until the sink returns.

[Managed groups](../experiments/library-transducers/managed.kvist) retain
individual Data items across two buffers and release them after delivery
or failure. A separate [scratch source](../experiments/library-transducers/scratch.kvist)
invalidates its view after every call. An explicit copy preserves the
original rows, including the partial final group.

The first managed run leaked 456 bytes in three subtotals. A smaller
case, `(let [result: int (let [row (wrap n)] (read-row row))] result)`,
leaked 152 bytes. The emitter flattened the inner bindings and skipped
cleanup of `row`. [Scoped emission](../src/odin/kvist/emit_ownership.odin)
now lets plain results leave by value while destroying local owners.
The [regression](../examples/coverage/packages/ownership-data-edge-tests.kvist)
covers inferred and explicit result types with an outer name in scope.

The [four-way scalar comparison](../experiments/library-transducers/README.md)
on an M1 Pro with Odin dev-2026-09 and `-o:speed` gave median times of
3.159 ms for a loop, 3.166 ms for the built-in transform, 3.158 ms for
the handwritten library fold and 3.167 ms for the generated composition.
The spread between runs exceeded the differences between medians.
The result applies to this scalar workload. At that revision the generated
declaration fixed its input and sink and needed a typed wrapper for export.

### Verification of reusable transforms

Both the standard compiler and a build with all five experiments enabled
passed 1,301 compiler tests and 33 CLI tests apiece. The native matrix
ran 467 tracked tests across 34 suites plus the nREPL and LLVM checks.
A [handwritten loop](../experiments/transform-bindings/main.kvist)
agreed with all four consumers on 3,360 combinations of source size,
threshold, drop and take. The 17 binding tests, three push-only tests
and 21 library tests also passed as optimized Odin test packages.

In one live REPL session a two-item limit gave 6, replacing the limit
with one gave 2 and refining the replacement with a second doubling
gave 4. The package verifier checked warm edits and adapter replacement.
All 101 example programs produced identical Odin and diagnostics with
typed macros off and on. Focused Vev, Kimen and Ro Agent Ops tests
passed with the same existing warnings as the previous run.

### Library steps across packages

On 27 December 2026 the compiler learned to resolve [generated functions](macros.md#exporting-generated-functions)
in the invoking package after nested source macro expansion. The
[export check](../experiments/library-transducers/verify_exports.py)
uses two packages with the same private helper name. After an edit with
the same file size and timestamp, a sibling transform returned 7 instead
of 6. Making the function private invalidated warm and clean builds alike.
Both qualified and referred calls work, including in live sessions.

The first version qualified a generated private procedure but left
`coll.reducible-from` pointing to the old name. The compiler now resolves
the registration and its implementation together. The [adapter check](../experiments/static-extensions/verify.py)
requires direct and captured calls to use the same package procedure.

The [Kvist recipes](../experiments/library-transducers/README.md#compose-once-and-reuse)
export their generated procedures directly. Another package chooses
independent accumulation and collection sinks. Tests compare the
unbuffered rule with built-in transforms for 384 combinations and repeat
the 2,250 single-buffer and 450 two-buffer cases. The [borrow checks](ownership.md#scratch-storage-in-a-reduction)
reject saving a recognized scratch slice in a field, an output collection
or the result. Copying the elements before the source overwrites them
preserves the original row. The analysis covers a limited set of sources
and forwarding patterns.

A [consumer-driven experiment](../experiments/open-transforms/README.md)
lets a Kvist macro supply a step to an ordinary named composition.
Collecting the billing rule yielded `[145, 50]`, folding yielded 195 and
limiting it to one result yielded 145. Changing the grouping width to one
gave `[100, 45, 50]`. Renaming the step after building the compiler needed
no change in Odin. The flag remains necessary for the private descriptor.

Tests vary limits before, between and after two buffers in 7,560 cases.
They also cover zero demand, an empty source, a stop during completion,
nested Data groups and stopping inside `mapcat`. One optimized Odin build
reported a zero-argument signature for a later local procedure taking
two arguments. Emitting the callees first passed twelve successive
optimized builds of the lifecycle suite.

The [allocation probe](../experiments/open-transforms/measure/main.kvist)
read 63 values and returned 1,024 on all four paths. Direct reduction,
scalar subtotals and groups of four stored by value allocated nothing.
Eight owned Data groups used 17 allocations. All four returned with zero
bytes live. This comparison measures allocations for a scalar result.
Larger fixed blocks can cost more to copy. The experiment does not settle
the representation for groups of arbitrary runtime width.

The standard compiler and the build with all five experiments enabled
each passed 1,309 compiler tests and 33 CLI tests. The private-access test
freed only the message after a diagnostic gained an owned source path.
The test now releases the whole error and checks the path. All nine
focused tests passed again in both builds with no memory warnings.

The native matrix passed 481 tracked tests across 35 suites, along with
the nREPL and LLVM checks. An earlier attempt aborted inside LLVM while
building a test CLI. Two subsequent runs passed. Both library experiments
also passed optimized Odin tests and the ownership audit. The static
extension verifier passed, including REPL changes and adapter edits.
All 101 examples agreed with typed macros off and on. Focused Vev,
Kimen and Ro Agent Ops checks passed with existing application warnings.

### Selection, runtime groups and checked reduction

On 27 December 2026 [four eager operations](packages.md#prefixes-and-suffixes)
brought the automatic collection API to 26. On a reduction-only source,
`(->> xs (drop skip) (take size))` traverses the whole input to build
the suffix. The composed rule stops after the requested page and reads
nothing when its size is zero. Both approaches agreed on values and
the [selection tests](../experiments/static-extensions/reduction-only/selection.kvist)
confirmed the expected reads for 2,700 cases. The REPL retained a named
transform when a later request brought in the eager overloads.

The [window trial](../experiments/open-transforms/views.md) compared
3,078 configurations of runtime widths and limits against retained Data.
A local function with the same name as the checked projection exposed a
binding bug. An inline transform selected the package function even
though the local function returned 777. The compiler now recognizes
the shadowing binding and diagnoses unsupported use as a named callback.
A rule bound before the shadowing still uses its original projection.

The [stream trial](../experiments/open-transforms/emissions.kvist)
exercised 13,005 combinations of input length, reverse block size and
two limits. A stage can stop after a separator or midway through the
last partial block. The sink never observes a later offer after stopping.
A producer that ends input leaves downstream buffers free to complete.

The [checked trial](../experiments/open-transforms/failure.md) found a
counterexample to using ordinary items for errors. On `[0 -5 1]`, dropping
the first output swallowed the negative reading. A separate status now
bypasses selection. A matching error conversion is required at the consumer.
The original and checked versions each ran 5,616 configurations of two
stages. The channel also handled a failure during the last burst, released
unused Data and returned a typed error to `try`. An unbound `reduced` in a
named function now gives a Kvist diagnostic pointing to the inline reducer
form.

In the [eight-way allocation comparison](../experiments/open-transforms/README.md#choosing-a-group-representation),
all plans returned 1,024 after 63 reads. The direct, running sum, fixed
block, interpose and checked reductions allocated nothing. Runtime windows
and reversed blocks each allocated once. The Data version allocated 17
times. All had zero live bytes at return. The optimized verifier uses
the [same checker setting as kvist test](odin-compatibility.md#checking-generated-test-procedures).

The first full run exposed two regressions. Loading eager operations
inside `deftransform` let the eager `distinct` macro accept an argument
that should have been rejected. The four new overloads also lacked help
text in the REPL. Transform declarations now suppress automatic referrals
while retaining the package prefix for explicit imports. The [regression
cases](../tests/compiler_package_resolution_test.odin) cover nested
compositions with and without eager calls elsewhere in the file.
The overloads now document the returned range and stop condition.

The final standard and five-flag builds each passed 1,317 compiler tests
and 33 CLI tests. The native matrix passed 509 tracked tests in 35 suites,
including 32 open transform tests, plus nREPL and LLVM checks. The example
script checked 125 files. The typed macro comparison gave identical Odin
and diagnostics for all 102 example programs. The static extension verifier
and focused Vev, Kimen and Ro Agent Ops checks passed with the existing
application warnings. One [intermittent linker failure](odin-compatibility.md#checking-generated-test-procedures)
did not recur in ten additional builds.

### Sampling, checked delivery and independent groups

On 27 December 2026 P36 brought [core](packages.md#sampling-and-adjacent-items)
to 29 automatic collection operations. The new eager algorithms are
[written in Kvist](../src/kvist/coll/algorithms.kvist). `dedupe` compares
adjacent items and `interpose` retains the separator each time it saves a
Data item. Escape checks trace both the separator and the source.
`take-nth` also works inside a reusable transform. The [push test](../experiments/transform-bindings/push/stride.kvist)
checks its results and source reads in 3,600 cases. For positive quota
`q` and stride `n`, a long enough input needs exactly `1 + (q - 1) * n`
items. Either argument at or below zero prevents the first read.

P37 and P38 separate [typed configuration](../experiments/open-transforms/config.md)
from run state and allow [iterators](../experiments/open-transforms/iterator.md)
to feed the same rule as native arrays and reduction-only sources.
Built-in steps still use direct iterator loops. Each iterator opens once
and disposes after stage cleanup, including when no item is requested.

P39 uses one error path for single offers, borrowed windows and multiple
emissions. A downstream stop wins over a late error from the producer.
The [combined trial](../experiments/open-transforms/combined.kvist)
expands readings, decodes them, samples every third tick and projects
complete pairs. Across 624 cases the sum, fresh array and append operation
agreed on the first error, the results and how far to read. The append
operation kept its committed prefix when the fresh array was discarded.

In the [eleven-way measurement](../experiments/open-transforms/README.md#choosing-a-group-representation)
every plan returned 1,024 after 63 reads with no live bytes at return.
Sampling and checked decoding both allocated zero times. A checked
window allocated once for its reusable buffer.

P40 tests [owned groups](../experiments/owned-groups/README.md) in a
Kvist package with no additional compiler support. The trial checks 462
combinations of width and size, including a discarded group of retained
Data. At P40 the caller had to clean up both levels of the native result
explicitly and bind an owned intermediate before grouping.

The standard and five-flag builds each passed 1,325 compiler tests and
33 CLI tests. The matrix passed 534 tracked tests in 36 suites, nREPL and LLVM
checks. The 48 open transform tests also passed ten consecutive cold
builds after [limiting Odin compiler threads on Darwin arm64](odin-compatibility.md#checking-generated-test-procedures).
The example check covered 125 files. All 102 comparison programs gave
identical generated code and diagnostics. The static extension verifier
and focused Vev, Kimen and Ro Agent Ops tests passed with existing warnings.

### Checked writers and owned group results

On 28 December 2026 P41–P45 tested how far the same rule could travel
across packages without changing the public language.

**Standard compiler.** A [record macro](../experiments/try/imports/records.kvist)
can bind a destination once, reduce until it sees an error and pass
that status straight to `try`. Taking the address of a local or field
in an immediate expression still updates the original storage. An
imported `io.Error` keeps its qualifier alongside a local `Error`.
The [Odin importer](../src/odin/kvist/emit_calls.odin) follows simple
package-local aliases such as `Reader :: Stream` for constructor and
field lookup. Tests cover alias chains across files and cycles.

**Checked delivery.** The [writer tests](../experiments/open-transforms/writer.md)
compare the accepted bytes, status, pull count and cursor disposal in
2,366 cases. A rejected Data page is released even during final delivery.
Two independent error enums select direct calls through an overload.
The selected handler may take the accumulator as well as the error.
A missing or ambiguous conversion is a compile error.

**Ownership.** In the [grouping trial](../experiments/owned-groups/README.md)
the producer specifies cleanup. Returning the entire result transfers
the obligation. A caller can map over a temporary grouping of managed
values and keep the resulting integers. The compiler rejects a row
that escapes on its own. The [cache check](../experiments/owned-groups/verify.py)
changes only the selected destructor in a dependency while preserving
file length and modification time. The cached consumer used the old
destructor until the package fingerprint included the effective cleanup
of each result slot. Warm and cold builds now agree. The
[`lifetimes` report](../experiments/owned-groups/README.md#inspect-the-cleanup)
uses that same analysis to identify the cleanup procedure, its definition
and the return slot it applies to.

**Streams.** The [unpack program](../experiments/open-transforms/telemetry.md)
reuses the rule from a native slice on a buffered stream. Seven process
tests check exact stdout, stderr and exit status. A further comparison
with an independent decoder agreed on 372 inputs, including records
around the 4 KiB and 8 KiB boundaries. A simulated reader tests empty
reads, data accompanied by EOF or a read error, and a write failure
before the next pull.

All [thirteen measured reductions](../experiments/open-transforms/README.md#choosing-a-group-representation)
returned 1,024 after 63 pulls with zero live bytes. Both the overloaded
error path and the fixed 32-byte destination required zero dynamic
allocations for this input. The [library review](collection-architecture.md#review-the-library-contract)
keeps the 29 automatic collection operations unchanged. Inner buffer
ownership still depends on the library's implementation.

**Verification.** The standard and five-flag builds each passed 1,338
compiler tests and 33 CLI tests on macOS arm64 with Odin
`dev-2026-09:a2fb372b7`. The native matrix passed 558 tracked tests across
36 suites, including 64 open transform tests, ten owned group tests and
two import tests for `try`. The nREPL and LLVM checks passed. The example
check covered 125 files. All 102 programs in the typed macro comparison
produced identical Odin and diagnostics. Static extension checks and
focused tests in Vev, Kimen and Ro Agent Ops passed with existing
application warnings.

### Record delivery and the source of a borrow

On 28 December 2026 P46–P50 tested another library against the
[collection contract](collection-architecture.md#review-the-library-contract).
The [decoder](../experiments/framed-stream/decoder.md) lends a complete
record to an immediate consumer. A [writer](../experiments/framed-stream/sink.md)
in standard Kvist retries the unaccepted suffix. The application counts
every byte accepted and only records completed without error.

| Comparison | Cases | Observation |
|---|---:|---|
| Corruption, limits and quotas | 7,344 | The reference scanner agreed with a slice, reduction-only source and cursor. |
| Length, chunk width and retries | 3,840 | The writer received the exact suffix after each partial write. |
| Input and destination limits | 891 | Push and cursor inputs stopped on the same byte. Each opened cursor was disposed once. |
| Command against an independent decoder | 637 | Output, standard error and exit status agreed. |
| Eager groups, projected windows and direct folds | 1,040 | Row scores and requested item counts agreed. |

The [optimized comparison](../experiments/framed-stream/measure.md)
scored 4,096 complete records with 10,240 source reads, checksum 481,280
and zero heap allocations for both the library pipeline and a handwritten
loop. Both reported truncation after 4,095 complete records with the last
byte missing. The library copies payloads into a fixed buffer. These
measurements say nothing about elapsed time. [Independent grouping](../experiments/owned-groups/compare.kvist)
required a buffer per row plus an outer array. A direct fold allocated
one buffer in each of five runs over 1,024 items. Both released all
storage before returning to the caller.

**Compiler findings.** A function returning a view of its second input
could previously attach the borrow to its first input. The audit and
[`lifetimes --calls`](tooling.md#inspect-individual-calls) now follow the
return paths. The [regressions](../tests/compiler_borrow_sources_test.odin)
cover bounds computed from another argument, named calls, multiple
results and a private helper changing the owner in a cached package.
An imported writer that started saving its payload was rejected on warm
and cold builds even with the original file length and timestamp.
[Substitution tests](../tests/compiler_view_consumers_test.odin) check
that local declarations and callback aliases cannot reuse the proof
for a different function.

**Public surface.** Standard Kvist supports qualified enum values in
inferred branches and [plain result bindings in early reductions](transforms.md#outputs).
The writer uses ordinary functions. The decoder and reusable views still
require the extensions flag. No automatic collection name was added.

### Eager expansion and distinct keys

P51 [compares two qualified operations](../experiments/core-expansion/README.md)
with named transforms. The standard tests cover borrowed native segments,
empty expansions, retained Data, structural keys and early stop. A
Kvist library using only `Reducible` expands a borrowed slice and selects
representatives by native key. On each of 65 input lengths both operations
requested one item per input. A quota inside the expansion of the third
item prevented a fourth request.

The compiler previously treated `[]$U` as a concrete type when validating
a protocol callback. It now checks the slice and lets inference bind
its element type. The [tests](../tests/compiler_protocol_overload_test.odin)
cover fields, names, overloaded callbacks and rejected scalar and fixed
array results. Imported projection and key edits produced the expected
results with and without the package cache. The [remaining gaps](collection-architecture.md#grow-the-common-library)
keep both names out of the automatic set.

**Verification for P46–P51.** On macOS arm64 with Odin
`dev-2026-09:a2fb372b7`, the standard and five-flag builds each passed
1,352 compiler tests at `-o:speed` and 33 CLI tests. The native matrix
passed 585 tracked tests in 41 suites, plus nREPL and LLVM discovery.
All 125 examples passed, including checks of spelling and byte positions
in `lifetimes --calls`. The typed macro comparison found identical Odin
and diagnostics for 102 programs. The static extension verifier and the
focused Vev, Kimen and Ro Agent Ops checks passed. Existing application
warnings remain. The [stream](../experiments/framed-stream/verify.py) and
[collection](../experiments/core-expansion/verify.py) verifiers passed
with tracked debug and optimized builds.

## Core foundations

**28 December 2026.** The [plan](core-foundations.md) connects five
areas of a small native core. The [executable round](../experiments/core-foundations/README.md)
keeps function and protocol experiments opt-in. Standard transforms
gain direct forwarding of statically typed unary parameters.

**P52.** The [functions package](../experiments/core-foundations/functions/functions.kvist)
implements `fun.comp`, `fun.every-pred`, `fun.some-fn` and `fun.complement`.
A private query looks up a concrete unary signature during expansion.
An immutable top-level function literal now has a procedure declaration
in extension builds. For `(def together (fun.comp twice add))`,
`(together 2)` gives 6. A named rule works as a direct call, an eager
callback, a transform callback and an input to another rule. The
predicate tests logged `123` for argument evaluation and the first two
checks of a failed conjunction. The equivalent successful disjunction
logged `12`. Neither reached the third predicate.

A local `twice` multiplying by ten exposed an unsafe lookup in the first
prototype. A global function of the same name was selected and the call
gave 6 where 30 was expected. The trial now rejects a query outside a
top-level function initializer. The signature query uses original and
already expanded declarations from this generation only. In the REPL
a replacement changed 6 to 5, a rejected edit left 5 usable, and the
retained function transformed three inputs to a sum of 15. Imported
rules followed equal-size body and signature edits with restored
timestamps. A temporary owned string between functions still requires
a binding and cleanup. No runtime environment is inferred.

**P53.** [Comparable](../experiments/core-foundations/ordering/README.md)
binds `$Self` once. A later `Self` parameter checks the same receiver
type. The external adapter compares each field without subtracting.
`ordered?`, `ordered-pair` and `later` share the operation. Tests cover
integer extremes, transitivity, ties between distinct records, missing
and competing adapters and wrong argument types. Odin performs the
final check when Kvist cannot establish an expression's type. The
compiler cannot prove the algebraic laws of an adapter.

**P54.** [Printable](../experiments/core-foundations/printing/README.md)
uses the same adapter for a stream and a fixed destination. A 100-case
matrix compared the accepted prefix and error with the direct writer.
The implementation returns a struct with `written` and `err`. At P54, a named
multi-result protocol signature produced `invalid defstruct field type
metadata`. [P60](#composition-and-callbacks) adds a checked alternative.
The caller still owns the writer, including flush and close decisions.

**P55.** [Static forwarding](transforms.md#forward-a-function-into-a-step)
removes the literal around `f` in `(mapcat f)`. The source signature
determines which types are valid even when a specialization also passes
captured values. A generic wrapper expects a borrowed slice. Forwarding
a known allocation through ten helpers leaked two slices totaling 24
bytes when the search stopped after eight calls. The check now visits
each forwarded parameter, including branches through recursive calls.
The [regression tests](../tests/compiler_static_transform_callbacks_test.odin)
require an error at the caller. A direct allocating `mapcat` still
releases its temporary when `take` stops in the middle of a slice.
Foreign ownership remains the caller's responsibility. At P55, capturing
in both the filter and projection required a local transform.
[P58](#composition-and-callbacks) removes that restriction.

**P56.** The [report](../experiments/core-foundations/releases/releases.kvist)
chooses the largest eligible version and writes it to the supplied
destination. The flat and package builds both wrote `1.3.5`. The emitted
Odin contains a direct nested call for compatibility, one reduction and
concrete calls to both adapters. The native writer remains a procedure
pointer. Reporting on an existing slice into caller-backed storage used
zero allocations through the measured context allocator. The optional
page flattening step allocates its output. Empty selection, a closed
stream after three bytes and successful output are tested separately.

**Verification for P52–P56.** On macOS arm64 with Odin
`dev-2026-09:a2fb372b7`, the standard and five-flag builds each passed
1,360 compiler tests at `-o:speed` and 33 CLI tests. The experimental
matrix passed 604 tracked tests across 45 suites, nREPL and LLVM
discovery. All 125 examples passed. The comparison of 102 programs
with and without typed macros produced identical Odin and diagnostics.
Focused Vev, Kimen and Ro Agent Ops checks passed with existing warnings.
The [integration verifier](../experiments/core-foundations/verify.py)
passed with the extension flag alone and with all five flags. It checks
the declaration selected for an imported function, both composition
orders, package invalidation and REPL recovery. The ordering, printing
and expansion verifiers also passed in tracked debug and optimized builds.

## Composition and callbacks

On 28 December 2026 we tested the next [core contracts](core-foundations.md#second-implementation-round)
together. Multiple captured callbacks work in the standard build. The
composition library, native transform keys and named protocol results
still require the extensions build. No new name became automatic.

**P57.** With `comp` explicitly referred from the
[function library](../experiments/core-foundations/functions/functions.kvist),
`(def score (comp twice add))` calls `add` first and gives 6 on input
2. The transform `(comp (map twice) (map add))` doubles first and
gives 5 for the same item. The [rules](../experiments/core-foundations/rules/rules.kvist)
also compose two named transforms. The procedures and transforms can
both be bare names, so the macro asks about declarations in scope.
Local bindings and an explicit declaration in the package take priority.
`mapcat` selects a transform with one argument and an eager operation
with two. At P57, the procedure case required a top-level
`def` or `def-`. [P63](#local-rules-and-result-ownership) adds lexical use.

A cached macro expansion must remember which transform head it selected.
Marking every bound call as a transform broke an ordinary call to
`record` inside an existing transform. The compiler now records that
decision separately in import snapshots. A REPL test defines a local
procedure named `comp` after saving a rule and a transform. The new
call gives 42 while the saved rule gives 5 and the transform still sums
to 15. A rejected redefinition preserves the last working rule.

**P58.** [Two captured callbacks](../experiments/core-expansion/README.md#capturing-two-local-values)
can share a value or capture different locals. Filtering 0 through 3
above 1 and adding 10 to each survivor gives 25. Each callback keeps
its own capture list and compile-time identity, including when the
signatures match and both functions pass through another helper.
This applies to fully supplied positional calls where the callbacks
cannot escape. Thread launch still accepts one capturing worker.

**P59.** [Native keys](../experiments/native-keys/README.md) use one
map per traversal. The consumer copies a plain key, retains a Data
key and rejects a borrowed string, slice or pointer, including inside
a record. The eager library calls keep their existing lifetime contract.
The tests check 5,775 combinations of demand and input, repeated uses
of a named transform and snapshots of a reused window.

**P60.** [Named results](../experiments/core-foundations/results/README.md)
let a value protocol return `[written: int err: io.Error]`. The same
printer also works with the P54 result record. Both preserve progress
when a writer accepts bytes and reports failure in the same call.
In a prototype, one direct Data result leaked 152 bytes and an owned
slice leaked 24 bytes on both direct and generic paths. P60 rejected both
signatures at the result slot. [P65](#local-rules-and-result-ownership)
supplies the missing facts for Data in a multi-result contract.

**P61.** The [executable examples](../experiments/core-foundations/README.md#p61-stream-a-release-manifest)
read pages once, filter releases, normalize versions and keep the
first occurrence of each displayed version up to a quota. The example
writes `1.2.0` and `1.3.0` on separate lines. A single map tracks
versions without materializing the flattened pages. Across 70 write
widths and cutoffs the caller sees the exact accepted prefix and the
number of complete lines, including a newline accepted on a failing
call. No subsequent write occurs and no tracked storage remains live.
The adapter is statically selected. The underlying Odin writer still
uses a procedure pointer.

**P62.** The [identity trial](../experiments/core-foundations/README.md#p62-use-a-generic-function-as-a-step)
started with a mismatch. A direct generic call worked, while
`(map fun.identity)` on integers gave `transform callback expects $T
but pipeline has int`. The extension compiler now binds an unconstrained
`$T -> T` from the current plain or Data item. Odin specializes the
plain call. Kvist uses the same concrete Data procedure for direct
calls and all three transform uses in the test. A generic doubling
function with the same signature still runs. The manifest uses
`(distinct-by identity)` in place of its dedicated key procedure.

**Verification for P57–P62.** On macOS arm64 with Odin
`dev-2026-09:a2fb372b7`, both the standard and five-flag builds
passed 1,372 compiler tests at `-o:speed` and 33 CLI tests. The
experimental matrix passed 630 tracked tests in 50 suites, nREPL
and LLVM discovery. All 125 examples passed. The typed macro comparison
produced identical diagnostics and Odin for 102 programs. Focused Vev,
Kimen and Ro Agent Ops checks passed with existing warnings.

The [integration verifier](../experiments/core-foundations/verify.py)
ran with extensions alone and with all five flags. A change from
`(+ x x)` to `(- x x)` in a generic callback kept the file size and
timestamp. The client in a separate package changed its sum from 10
to 0 on warm and uncached builds. The expansion, native key, ordering,
printing and named result verifiers passed with the extensions flag.

## Local rules and result ownership

The third [core library trial](core-foundations.md#third-implementation-round)
on 28 December 2026 uses an inbox to check how a local function, a
generic callback and two managed return slots work together. All new
names still come from explicit imports.

**P63.** A [local rule](../experiments/core-foundations/local/README.md)
can be passed to a static parameter and used directly. A first attempt
made `(let [twice (comp twice add)] ...)` recursive in Odin. The compiler
now gives each closed local procedure a fresh name. A saved transform
retains that identity if a later binding has the same spelling.
An equal-size edit to a dependency changed the sum from 18 to 27 and
back. Interactive expressions see declarations that were imported
or retained in a previous successful submission. A rejected edit left
the last working rule available. The new local marker is stored in
package snapshots, with artifact version 17.

**P64.** The [function macros](../experiments/core-foundations/combinators/README.md)
are written in Kvist. `juxt` evaluates its argument once, then each
projection from left to right. The trace `1234` agreed with handwritten
multiple returns of types `int`, `bool` and `f64`. `partial` fixes one
or more leading literals and leaves one input. `constantly` evaluates
its input once even when the body ignores it. At this stage both required literal
bound values. [P69](#p69-local-scalar-captures) extends local bindings.

**P65.** A direct protocol call looked up result ownership under the
method name even though the emitted code called a particular adapter.
[Independent Data slots](../experiments/core-foundations/results/README.md#p65-carry-a-reference-in-each-data-slot)
now follow the chosen declaration through binding, cleanup and discard.
Four guarded discards had leaked 608 bytes. They now release the ignored
reference before control leaves the block. A same-size import edit from
`Data` to `[]u8` fails at the slot and restoring `Data` restores the call.
A lone named Data result leaked 152 bytes in the prototype. Native slices
could leak 24 bytes per call. P65 rejected both cases.
[P70](#p70p72-function-boundaries) revisits the slice case.
Extension builds also reject `:or-return` on managed Data outputs because
an explicit return could overwrite an already populated result slot.

**P66.** [Eager expansion](../experiments/core-foundations/expansion/README.md)
uses the existing `mapcat` step when the callback declares the result
shape. A reduction-only source agreed with a reference prefix and pull
count across 244 combinations. Two `make` calls returning `[]string`
had leaked 16 and 32 bytes in the standard transform. It now releases
the outer descriptor storage and leaves ownership of the bytes with
the caller. Known fresh slices with unsupported element cleanup are
rejected. The [cache test](../experiments/core-foundations/expansion/verify.py)
also ran with `copy-input` from Ro Agent Ops. Replacing its body with a
borrowed return removed two generated deletes. Restoring the allocating
body restored both deletes, with unchanged timestamp and file size.

**P67.** Before the change, `(map answer xs)` with `(def answer (constantly 42))`
failed with `expected proc(x: int) -> int callback, got proc($T) -> int`.
The [eager tests](../experiments/core-foundations/combinators/main.kvist)
now share the unary signature rule with the transform. A concrete wrapper
invokes the chosen procedure. Data inputs still require a Kvist
specialization so that reference handling is visible to the compiler.
For a three-integer slice, both `(fresh 3)` and `(identity (fresh 3))`
leaked 24 bytes without caller cleanup. Explicit `:defer` on the forwarded
result released it. Direct native ownership remains the caller's decision.

**P68.** The [inbox](../experiments/core-foundations/inbox/inbox.kvist)
collects current priorities for two projections and streams them for
a bounded count. The [tests](../experiments/core-foundations/inbox-tests/main.kvist)
verify empty, hidden and outdated envelopes, quotas and the original
payload after both operations.

### Application name check

The [symbol check](../experiments/core-foundations/check_names.py) ran
`kvist symbols` over tracked Kvist sources in three clean source sets.
The ten candidates were `identity`, `comp`, `every-pred`, `some-fn`,
`complement`, `juxt`, `partial`, `constantly`, `mapcat` and `distinct-by`.

| Application | Local revision | Files | Matching symbols |
|---|---|---:|---|
| Vev | `2dce405c` | 120 | 0 |
| Kimen | `c6d41d3` | 6 | 0 |
| Ro Agent Ops | `d786250` | 188 | 2 imports named `identity` |

In temporary copies of `native_client/meeting.kvist` and
`native_client/meeting_transport.kvist` we added an explicit `identity`
referral and a call. Odin checked both modules as libraries with
`-no-entry-point` before and after the change. The qualified calls
still selected the meeting identity package. A [portable check](../experiments/core-foundations/verify.py)
returned `8 7 2` for a qualified call, a direct call and an eager callback
in flat and packaged builds. Symbol counts alone cannot detect local
bindings or establish the behavior of an automatic import.

### Verification for P63–P68

On macOS arm64 with Odin `dev-2026-09:a2fb372b7`, the standard and
five-flag builds each passed 1,377 compiler tests at `-o:speed` and 33 CLI
tests. The experimental matrix passed 655 tracked tests in 54 suites,
nREPL and LLVM discovery. All 125 examples passed. The typed macro
comparison gave identical Odin and diagnostics for 102 programs.
Focused Vev, Kimen and Ro Agent Ops checks passed with existing warnings.

The [integration checks](../experiments/core-foundations/verify.py) and
the local, combinator, expansion and protocol result checks passed with
extensions alone and all five flags. They cover tracked debug and
optimized execution, package edits, REPL recovery and name collisions.
The separate expansion, native key, ordering, printing and transform
binding checks also passed.

## P69. Local scalar captures

On 28 December 2026 the [experimental function library](../experiments/core-foundations/functions/functions.kvist)
gained local scalar arguments for `partial` and `constantly`. The
[tests](../experiments/core-foundations/runtime/main.kvist) record `257`
before any callback runs. The first predicate fixed two bounds, 2 and 5,
and the constant saved 7. Calling each with an observable input gave
`25734`. Two unused functions still recorded `34`. A loop constructed
three constants, recorded `123` and returned 12 across six calls.

The Kvist macros produce a lexical binding and a unary function.
[Lowering](../src/odin/kvist/local_transforms.odin) assigns fresh names
to the arguments and preserves the selected callee through shadowing.
Direct calls use those locals. Eager operations, saved transforms and
static callback parameters receive the existing typed callback form.
An ignored argument goes through `discard`. No boxed function environment
or runtime lookup is needed. The local constant can use the incoming
item type in a saved transform even when its value is a literal.

The [allocation test](../experiments/core-foundations/runtime/README.md#measure-allocations)
calls the generated `score` 10,000 times over a four-element slice.
The sum was 250,000. Both debug and optimized builds made zero
allocations through the two instrumented allocators inside the measured
loop. This result covers scalar scoring with an existing input slice.

Two existing compiler bugs surfaced in the tests.

- `(let [_ (sample n)] ...)` leaked 152 bytes for a fresh one-element
  Data vector on macOS arm64. The same failure occurred in a nested
  initializer and an expression. A [single discarded binding](../examples/coverage/packages/ownership-data-edge-tests.kvist)
  now releases owned managed values while leaving borrowed locals live.
- Tracing could put a `for` loop inside an anonymous procedure in an
  Odin `if` condition. The REPL could then fail while loading an imported
  filter. [Predicate emission](../src/odin/kvist/emit_transforms.odin)
  now binds the computed condition inside the step. `drop-while` still
  stops testing after the first kept item. Named predicates retain
  their direct conditions.

The [verifier](../experiments/core-foundations/runtime/verify.py)
checks twelve source errors, including a captured function stored
inside a second function or passed to a parameter that can escape.
The return type of a direct `partial` call is available when creating
a second rule with `constantly`. Same-size edits with preserved timestamps
move the packaged result from 12 to 24 and back, with and without
caching. A REPL redefinition changes 12 to 16. A rejected edit
leaves 16 in effect. The [inbox](../experiments/core-foundations/inbox/inbox.kvist)
scores three matching items at five points each and scores ten when
the quota is two. The original urgent count stays at two.

### Verification for P69

On macOS arm64 with Odin `dev-2026-09:a2fb372b7`, the experimental
matrix passed 669 tracked tests in 55 suites, nREPL and LLVM discovery.
The runtime verifier passed with extensions alone and with all five
experimental flags. Both configurations ran all 13 runtime tests with
memory tracking in debug and optimized builds.

The standard and five-flag builds each passed 1,379 compiler tests
at `-o:speed` and 33 CLI tests. The first five-flag run reported one
failure while building the CLI for `repl_session_state_checkpoints`.
Odin received `SIGSEGV` in LLVM's SimplifyCFG pass. The isolated test
passed, then the same full test executable passed all 1,379 tests on
a second run. No source changes were needed for the retry.

The wider checks during development covered 125 examples, identical
generated Odin and diagnostics for 102 programs under both macro
implementations, and focused tests in Vev, Kimen and Ro Agent Ops.
The application checks reported existing warnings.

## P70–P72. Function boundaries

**P70.** The [native result trial](../experiments/core-foundations/native-results/README.md)
extends the P65 experiments to one plain-element slice in a named tuple.
A three-integer allocation leaked 24 bytes per call in the earlier
prototype. The compiler now follows early returns, local aliases and
the tail of the selected adapter. It uses that information when handling
a partial result on failure, returning it to another procedure or
releasing it at the last owning scope. A borrowed field stays with
the input owner. Mutable elements do not imply an owned buffer.

The [tracked tests](../experiments/core-foundations/native-results/main.kvist)
cover ignored results, nested initializers, a slice between two Data
slots and two levels of generic forwarding. The two-read test reports
three allocations, three releases and zero live bytes over three calls.
The [compiler tests](../tests/compiler_protocol_results_test.odin) also
reject mixed ownership, returning a view of local array storage, returning
a subslice of a fresh result and explicitly releasing a borrowed alias.

An adapter edit initially left a cached packaged caller with two missing
deletes and 48 live bytes. The result type had stayed `[]int`. Package
artifact version 18 includes the adapter's ownership in its interface
hash. The [verifier](../experiments/core-foundations/native-results/verify.py)
checks five states in each build mode, twice with a cache and once
without. Editing a borrowed return into an allocation changes the
observed writes from `7 8` to `3 4` and the allocation and release
counts from zero to two each. Mixed paths fail. Restoring the original
body restores the original writes and counters. Each edit preserves
the file size and timestamp.

**P71.** The [automatic identity trial](../experiments/core-foundations/automatic-identity/README.md)
originally used a separate flag and a temporary Kvist library. See the
[first consolidation round](consolidation-2026-12-29.md#first-consolidation-round)
for the installed implementation. Three original tracked tests
cover values, shadowing and quoted data. Execution and editor lookup
agree on automatic, explicitly referred and local declarations. An
operand-only dependency produced `6`, `9` and `6` over an edit and
restoration. Two meeting modules in Ro Agent Ops revision `d786250`
generated identical Odin in the control and trial. Adding a bare call
beside the package alias also passed Odin's checker in both modules.

An ordinary REPL session exposed a separate bug. After defining
`(defn first [n: int] -> int (+ n 1))`, `(first 41)` selected the
collection operation during re-expansion. Retained definitions now
shadow automatic referrals in both passes. This correction applies to
the standard compiler as well. Its automatic names are unchanged.

**P72.** The [callback trial](../experiments/core-foundations/callbacks/README.md)
checks the input and result contract once the item type is known. The
same generic function, selector or unique overload can reach an eager
consumer or a transform through a static parameter. Six tracked tests
exercise plain and managed inputs, captures and alternating functions
with the same signature. The static extension verifier also checks the
concrete `render_invoice` and `render_number` arguments in emitted Odin.

In the cross-package application the six baseline sums were
`12 9 7 7 297 12`. Editing the generic body changed the outer two
sums to zero. Editing just the integer overload changed the second
sum to 12. Replacing that overload's parameter with `f64` rejected
the integer call. Restoration recovered the six sums. The experiment
keeps file size and timestamps fixed and checks cold and cached builds.

## P73. Independent requirements on one type

The [combined example](../experiments/core-foundations/combined/README.md)
compares two values and prints the winner. The same function selects
the newest version and the preferred release under two different
ordering policies. Both the direct and forwarded calls preserve the
writer's result. `Comparable` appears in the parameter type. The compiler
discovers the second requirement, `Printable`, while specializing the
body. Missing implementations therefore produce diagnostics at different
locations. This is an open question for the public interface and editor.
The trial introduces no syntax for combining constraints.

### Verification for P70–P73

On macOS arm64 with Odin `dev-2026-09:a2fb372b7`, the standard build
and the five-flag experimental build each passed 1,385 compiler tests
at `-o:speed` and 33 CLI tests. The experimental matrix passed 699
tracked tests in 58 suites, nREPL and LLVM discovery. The first matrix
run caught a regression in `try/partials`. A parameter returned beside
a dynamic array must retain the ordinary `try` treatment of a borrowed
view. Restricting the additional input check to protocol proofs restored
all nine tests in that suite.

Both the extensions-only compiler and the five-flag compiler passed
the [core verifier](../experiments/core-foundations/verify.py) and
the native and managed result verifiers. The automatic name trial
ran separately. All 125 examples passed. Both macro implementations
produced identical Odin and diagnostics for 102 programs. Focused
application checks in Vev, Kimen and Ro Agent Ops passed with existing
warnings. The static extension checks covered adapter selection, package
edits, missing implementations and REPL redefinition.

## P74–P78. From lookup to a concrete consumer

### P74. Trace a generic call to its adapter

The [comparison and printing application](../experiments/core-foundations/combined/README.md#p74-inspect-both-requirements)
used to report just `report.forward` at the call site. `lifetimes --calls`
now includes both selected value methods. The printer row gives the path
`report.forward -> write-later -> Printable.print-to` and links to
`print-version`. The comparison path goes through `ops.later`.

An absent printer now points to `report.forward` in the application.
The note points to `out.print-to` in the imported body. There are two
ways to discover the requirement. The compiler can propagate a direct
receiver use while linking, or it can discover a nested result's type
during specialization. The [compiler tests](../tests/compiler_call_inspection_test.odin)
exercise both cases. Another test calls one recursive forwarder with
two types, then repeats the first call. Each use only reports the
implementation chosen for its own type.

The compiler retains the first emitted caller for a diagnostic.
Only inspection collects all incoming calls. It walks concrete bodies
in breadth-first order and visits each specialization once per root.
This gives a shortest path through recursive or shared wrappers.
The paths describe static selection. Execution can skip an entire branch.

In the REPL trial the submitted expression started at line 42, column 5.
The editor identified the call at column 6 and the library use at line 7,
column 4. Initially the text error used the last emitted import's path.
The regression test checks that the text shows the evaluated expression,
the note retains its library path and the next evaluation returns 42.

### P75. Bind the associated value before a lookup

The [lookup trial](../experiments/core-foundations/lookup/README.md)
uses one `(result Self)` slot beside a status. The concrete adapter
supplies its plain value type. Five tests cover empty sources, zero
values, sparse keys, `try` and overloads. Changing a counter adapter
from `int` to `i64` with the same file size and timestamp changed the
specialized result even though the counter was empty. Inventory still
returned `Product`. Switching to `Data` failed at the adapter. Restoring
`int` recovered the consumer. The verifier checks these four states
twice with the cache enabled and once without in both build modes.

A generic helper can rename its receiver and value variables. `try`
uses the caller's item binding when the concrete receiver is still
unknown. The [compiler tests](../tests/compiler_protocol_lookup_test.odin)
also exercise sibling methods, declaration order, the wrong fallback
type and conflicting item types. The key and status in this example
remain `int` and `bool`. An associated item cannot hide ownership of
a borrowed view or a managed reference.

### P76. Read into a reusable buffer

The [line command](../experiments/core-foundations/reader-consumer/README.md)
copies the first N lines of a byte stream. The same algorithm works
with a borrowed buffer reused on the next read and a fresh allocation
per pull. It only needs one buffer and a count. The writer consumes
each prefix synchronously. Seven tracked tests include partial progress,
errors, stalls and early termination. The command verifier checks 48
cases across flat and packaged binaries, including binary data, CRLF
and a UTF-8 character split across the 4 KiB boundary.

The compiler mistook `[b i buffer[:used]]` in a `for` header for a
stored vector. Across 45 width and quota combinations this skipped
74 releases and leaked 266 bytes. Iteration now checks the source,
bounds and body separately. Saving a view in a mutable field still
prevents an unsafe automatic release. With 128 stalled reads the
reused buffer required zero allocations. The fresh adapter allocated
and released 128 buffers, peaking at three live bytes and ending at zero.

A wrapper could also return the same fresh protocol result twice,
causing the consumer to release it twice. The compiler now rejects
a forwarded protocol slice beside another native slice. Ordinary pairs
of independent views remain usable.

### P77. Require printing on the value

The [entry report](../experiments/core-foundations/lookup-output/README.md)
uses `Lookup` on the source and `Printable` on its associated value.
The first prototype tried to register `int` as a printer receiver.
Extension receivers must be named structs or qualified Odin types.
The trial therefore uses versions and products. A missing entry leaves
the output untouched. For an existing product, five destination sizes
distinguish a truncated prefix from a complete write.

Changing just the product formatter changed `42/17` to `42/42`.
The version stayed `1.2.3`. Removing the version printer reported
`expected Printable receiver, got Version` at the application call
with a note at `out.render`. Restoring the import recovered both results.
Inspection shows one lookup and one printer per call, including the
specialization shared by a hit and a miss.

### P78. Derive membership in the library

The [membership package](../experiments/core-foundations/membership/README.md)
uses an ordinary generic function for the common case and a bounds
check for dense counters. A third receiver implemented only `Lookup`.
An empty key set made zero calls. A failure at the third of four keys
stopped after three lookups. Each successful lookup returned zero.

Both overload orders selected the bounds check for counters and the
lookup for inventory. Replacing the overload group with the generic
function caused both types to use lookup, including inside the loop.
Restoring the group restored the specialized call. The four states
agreed on `true false true true` with and without caching in both
build modes. This supports using library defaults where the library
owns the specialization set. External overrides remain an open question.

### Verification for P74–P78

On macOS arm64 with Odin `dev-2026-09:a2fb372b7`, the standard and
five-flag experimental builds each passed 1,396 compiler tests at
`-o:speed` and 33 CLI tests. The experimental matrix passed 717 tracked
tests in 62 suites, the nREPL checks and LLVM discovery. The
[core verifier](../experiments/core-foundations/verify.py) passed with
extensions alone and with all five experimental flags.

During one run, `odin run` received `SIGSEGV` while compiling the
comparison and printing example. The macOS crash report identified
LLVM's SROA pass. Both configurations subsequently passed that case
without changing the example or compiler. This observation does not
establish the cause of the crash.

The wider checks covered 125 examples. Both macro implementations
produced identical Odin and diagnostics for 102 programs. The
static extension verifier and focused checks in Vev, Kimen and
Ro Agent Ops passed with existing application warnings.

## P79–P82. Keys, ownership and generic interfaces

### P79. Check the key independently

The [stock example](../experiments/core-foundations/lookup-keys/README.md)
pairs an integer index with a `SKU` record. Both methods return a product
from stock. A second adapter returns an integer. The receiver fixes the
value type even when there are no entries. The key is a separate argument.

Two failures motivated compiler changes. Passing `0` to `by-sku` reached
Odin despite the `SKU` parameter. Passing the method as `$read` in a
generic function emitted an unresolved name. The compiler now checks
known scalar and record arguments, resolves the operation from the
specialized function signature and verifies every result slot. Expressions
with unknown types still rely on Odin. The same parameter can be used
inside `(try (read xs key))`. The flow analysis binds its source name
without the declaration's `$`.

The verifier exercises six wrong keys in flat and package builds with
and without caching. Each error points to the bad argument. Restoring
the caller produces `0 false 0 false -1 3 8 true 8 true`. The inspected
adapters match the procedure constants in generated Odin.

### P80. Account for live results on failure

The [cache example](../experiments/core-foundations/lookup-ownership/README.md)
returns a plain revision, retained headers, a byte slice and a status.
A stale revision can still return live headers and bytes. A direct caller
can inspect both. The generic `frame` wrapper uses `try` to discard them
on a miss. It can also reject an invalid frame after a successful read.
The same wrapper serves an adapter that borrows the original bytes and
one that copies them.

The measured region covers a hit, a stale revision and a rejected tag
for each adapter. It starts after creating the cache and headers. Three
allocations, three releases and zero live bytes account for the three
snapshots. The views require no allocation in this region. The tests
also cover empty frames and separate transfers of headers and payload.

A nested `(let [p body] p)` previously hid the borrowed origin of `body`,
allowing `delete` on the caller's buffer. Cleanup checks now follow
local aliases, branches and subslices, including transfer to an owning
parameter. A fresh allocation whose length depends on the view is still
independent. Inferring managed or borrowed results from `(result Self)`
alone remains outside the trial.

### P81. Locate requirements before specialization

The [interface experiment](../experiments/core-foundations/requirements/README.md)
runs `kvist requirements` on generic libraries with no concrete adapters.
For `forward`, `T` needs both `Comparable` and `Printable`. Following
`write-later` reaches the call to `print-to`. For `render-entry` and
`render-by`, `C` needs `Lookup` and the associated `V` needs `Printable`.
The latter path uses the first named result of a static callback.

The command reads lowered signatures and propagates known subjects
through a finite set of call edges. It retains one source location for
each variable and protocol per function. A declared requirement takes
precedence. Mutual recursion, local shadowing, two protocols with the
same short name and an unsaved buffer containing multibyte text have
regression tests. The report is conservative and does not change which
programs compile. [Tooling](tooling.md#protocol-requirements) lists the
limits and how to visit the evidence from Emacs.

The application test selects products with 21 and 34 units by index
0 and SKU 0. The two method arguments select different implementations
while both printing calls select `print-units`. Four calls also cover
a miss and a short write.

### P82. Avoid an unnecessary joint requirement

A [separate policy package](../experiments/core-foundations/lookup-methods/README.md)
takes a static procedure whose signature introduces `$C`, `$K` and `$V`.
The remaining arguments supply the receiver, key and fallback. This
allows the compiler to choose a concrete method even when the generic
function has no protocol parameters. An ordinary procedure fits the
same signature. The method argument must be positional and static.
All result slots must be plain values.

A ranking implements just `Positional` and returns a product. A price
list implements just `Catalog` and returns an integer. The program
prints `17 0 -1`. It finds SKU 17, reads a zero price, then uses the
fallback on a miss. The policy has no protocol requirement. Call
inspection identifies `ranked` and `price` in the application. The
[verifier](../experiments/core-foundations/verify.py) removes a required
capability by switching the method, supplies a wrong key and changes
the fallback type. Both output modes reject the three edits and run
the restored caller.

### Verification for P79–P82

On macOS arm64 with Odin `dev-2026-09:a2fb372b7`, the standard and
five-flag experimental builds each passed 1,404 optimized compiler
tests, 33 CLI tests, 17 reference tests and eight Emacs tests.
The experimental matrix passed 731 memory-tracked tests in 66 suites
and the nREPL checks. The standard tooling integration script and
all 125 examples passed.

The core integration verifier and the dedicated P79, P80 and P81
verifiers passed with extensions alone and with all five flags.
The P82 checks run in the core integration verifier. The macro
comparison matched generated Odin and diagnostics for 102 programs.
The static extension checks and focused tests on isolated source
snapshots of Vev, Kimen and Ro Agent Ops passed with existing
application warnings.

## Tail recurrence

On 27 December 2026 the standard compiler gained
[`loop` and direct `recur`](language.md#loop-and-recur). The
[lowering pass](../src/odin/kvist/recur.odin) stages arguments before
updating any destination. It shares evaluation order and source exits
with `try`. The [direct tail call pass](../src/odin/kvist/tail_calls.odin)
recognizes calls to the enclosing function after macro expansion. The
[compiler tests](../tests/compiler_tail_calls_test.odin) compare generated
Odin for the two spellings of Euclid's algorithm and check that calls with
pending work keep their frames.

The [three tracked suites](../experiments/recur/README.md) cover 32 tests.
A separate unoptimized run on macOS arm64 with a 512 KiB stack limit
computed the sum from 1 through 1,000,000 using a direct self call,
explicit `recur` and `loop`. All three returned `500000500000`. The native
REPL also completed a million direct self calls. Before updating the
[loop example](../examples/language/loop.kvist), a comparison with the
previous compiler found identical Odin and diagnostics for all 100
example programs. The updated example compares the two versions of
`gcd` and still prints `17` and `21`. Its generated Odin compiled
to objects with matching headers for all seven targets in the Odin matrix.
Only the native executable was run.

## Source-level failure propagation

On 27 December 2026 the standard compiler gained
[`try`](language.md#propagating-failure-with-try). The
[lowering pass](../src/odin/kvist/try_lowering.odin) runs before ownership
inference. It turns a call into a binding and an early exit in the original
function. An anonymous function gets its own exit and cleanup plan.
Guarded expression blocks use scalar temporaries to keep the exit visible
to the caller's lifetime analysis.

The [seven runtime suites](../experiments/try/README.md) cover 32 tests.
Save 43 fails with a count of 42. The original error reaches the caller,
the later saves never run and a failed load releases its partial array.
The compiler also checks independent result slots and recognizes a
zeroed output only if the body left it untouched. Ambiguous native buffer
ownership requires explicit handling. Existing guard syntax can still
forward the partial result.

A [replay of the retry task](../benchmarks/agent_changes/README.md#retry-propagation-on-27-december-2026)
used the original acceptance checks. With the same validator, `try`
reduced the source from 136 to 111 tokens. The original inline
implementation still uses only 85. This measures the source for one
task and says nothing about total session cost or speed.

## What the map experiment established

A [separate package](../examples/coverage/packages/overloadops/ops.kvist)
defines a generic slice procedure and a Data procedure under one overload
named `map`. The [caller](../examples/coverage/packages/ownership-overload-tests.kvist)
can write both calls without annotating either result.

```clojure
(let [numbers ([]int [1 2 3])
      values: Data [1 2 3]
      a (ops.map inc numbers)
      b (ops.map wrap values)]
  (t.is (= (count a) 3))
  (t.is (= (count b) 3)))
```

The native result is `[2 3 4]`. The Data result is
`[{:n 1} {:n 2} {:n 3}]`. Generated Odin uses the qualified procedure
group, one native delete for `a` and one Data release for `b`. No runtime
type switch is involved. The original overload leaked 768 bytes across
eight allocations with `data.count`. Plain `count` emitted an invalid
`len(b)`. Both paths now use the result type the compiler inferred.

The [resolver](../src/odin/kvist/emit_type_inference.odin) looks for one
positional argument that separates a unique member from all candidates of
the opposite collection shape. Untyped collection literals, opaque
parameters and two remaining array candidates provide no such proof.
A local procedure value takes precedence. Normal calls preserve the Odin
group name, so a local with the same name as a group member cannot redirect
the call. Captured callbacks can use the selected member's specialization.

This covers the first M2 experiment. Several compiler passes still ask
the same resolver for a declaration. There is no persistent call identity
or general protocol mechanism yet. The package defining the overload still
lists its members. The [follow-up experiment](../experiments/static-extensions/README.md)
adds a third type in a separate adapter without editing that package and
diagnoses overlapping adapters independently of import order. It requires
an opt-in compiler build.

The [generic map experiment](../experiments/static-extensions/README.md#generic-map)
also exposed a leak in the ordinary compiler. A function returning
`(ops.map inc xs)` for `xs: []int` lost the result's ownership when the
lifetime pass could not see the type of `xs`. Two integers leaked 16 bytes
on arm64. The lifetime pass now binds the parameters and resolves overloads
with their arguments. The tracked regression covers a direct tail call,
an explicit return and a result passed through a local binding.

The [forwarding experiment](../experiments/static-extensions/README.md#mapping-through-generic-functions)
specializes two generic functions when the caller supplies a collection
and an overloaded callback. The same local `(count ys)` uses native
array cleanup or Data release according to the selected implementation.
Moving `(report.rows render batch)` into a scope without a local named
`xs` exposed a second 16-byte leak. Lifetime analysis had resolved the
callee's parameter against the caller's locals. The regression now uses
different parameter names across both packages and checks the generated
cleanup as well as tracked execution.

The [associated result experiment](../experiments/static-extensions/README.md#associated-result-types)
extends `project` and `report.rows` to return either a native array or Data.
The library declares `(def Mapped (experimental-result map))` and writes
`-> (Mapped C U)`. With the caller and callback unchanged, switching only
the Batch adapter from a native array of Data to a Data vector changed
the generated counting and cleanup code. Restoring the original adapter
restored the native path. The compiler rejects mismatched result parameters
and missing operations in Kvist. This syntax remains experimental.

## Filtering and reducing across packages

The [collection experiment](../experiments/static-extensions/README.md#generic-filter-and-reduce)
adds `filter` and `reduce` to the same opt-in library and Batch adapter.
One generic function can filter a Batch into an invoice array and reduce
that array through the native implementation. With Data the same function
keeps a Data intermediate. Generated Odin includes the appropriate cleanup
in each body. Reducing `[1 2 3]` with the same overload and seeds `4` and
`false` selects different procedures and returns `4123` and `true`.
At this stage the compiler recognized three specific signature shapes.

A separate REPL regression reproduced without the experiment. Given
`(defn accepts [pred: (fn [x: $T] -> bool), x: T] -> bool (pred x))`,
rendering `pred` in a debugger snapshot failed when Odin tried to pass a
polymorphic procedure to `any`. The debugger now uses the already bound
type `proc(x: T) -> bool` when formatting the value. The original REPL
case with a positive integer now returns `true`.

The follow-up passed 1,040 compiler tests and 245 tracked runtime tests
in each configuration, with the extension flag disabled and enabled.
The CLI and LLVM REPL suites passed 23 and 17 tests respectively.
The experimental build passed all 21 tracked examples and the
[isolated verification script](../experiments/static-extensions/verify.py).

## Declared operations

The [operations package](../experiments/static-extensions/operations/ops.kvist)
now supplies the signatures for all five operations. The compiler checks
the member signatures, including registered adapters, and resolves the
result from the declaration and selected implementation. The previous
classification of groups as map, filter or reduce has been removed.
Ordinary overloads with identical signatures remain ordinary overloads.

The [independent library check](../experiments/static-extensions/README.md#an-independent-library)
adds a sixth operation after the compiler build. Its two receiver types
are Packet and Batch. A three-argument callback takes an index, a bound
and an item. Switching the bound from an integer to a boolean changes
the selected procedure at compile time. The experiment still requires
one callback first, one receiver last and positional arguments.

Both compiler configurations passed 1,040 tests each. The experimental
compiler passed all 23 collection and identity examples, 245 runtime
tests under memory tracking and ownership audit, and the isolated
verification script. The CLI and mandatory LLVM REPL suites passed
23 and 17 tests respectively.

## Static protocol checks

The [Collection declaration](../experiments/static-extensions/README.md#grouping-operations-into-a-protocol)
requires five operations for every receiver that implements any one of
them. The compiler infers the common callback item from the visible
implementations. Generic slices, Data and Batch pass. Removing only
`reduce` from Batch reports the missing operation even in an application
that calls none of the five. A conflicting predicate reports both item
types. An alias of Invoice passes and a different type named Invoice fails.

The valid fixture produced byte-identical Odin across 22 files with and
without the declaration. The protocol currently checks the combined set
of visible implementations. It does not introduce a runtime value or
a public constraint syntax for generic signatures.

A separate diagnostic fix preserves the source path of duplicate declarations
in imported packages. The regression checks the path, line, column and
source excerpt for the second definition in `ops.kvist`.

The follow-up passed 1,041 compiler tests with the flag off and 1,041
with it on. The experimental build passed the 23 collection examples
and 245 runtime tests under memory tracking and ownership audit. The
isolated verifier passed, including a live REPL edit and recovery.
The CLI and LLVM REPL suites passed 23 and 17 tests respectively.

## Small protocols and derived algorithms

The [access fixture](../experiments/static-extensions/access/main.kvist)
uses separate Counted, Indexed and Reducible protocols. Feed supports
only count. The compiler rejects `nth` on Feed directly and through a
generic wrapper. An explicit Access block missing `nth` also fails when
unused. Restoring the adapter repairs the same running REPL. A separate
operation with no built-in members selects a receiver in the middle of
three arguments. Changing only the adapter body updates the cached client.

The generated `last-item` specializations return Invoice for Batch, int
for native integer arrays and Data for Data. Fixed arrays go directly to
`[$N]$T` members without a temporary slice conversion. This result applies
to count and nth. The existing eager mapping path retains its prior
fixed-array conversion.

The [Kvist algorithms](../src/kvist/coll/algorithms.kvist)
derive `count-if` from reduction alone. Indexed `every?` made two calls
for three invoices when the second failed and zero for an empty batch.
The allocator recorded zero allocations for `last-item` and `every?` on
Batch and `count-if` on Interval together. The observation excludes input
construction and output-producing operations such as `collect`. It does
not establish a general timing or allocation guarantee.

Both compiler configurations passed 1,041 tests each. The access fixture
passed 11 tests with memory tracking and ownership audit. The CLI and
LLVM REPL suites passed 23 and 17 tests respectively.

## Short-circuiting a reduce-only source

The [reduction experiment](../experiments/static-extensions/README.md#early-termination-through-reducible)
replaces the indexed implementation of `every?` in the access fixture.
A single Kvist operation supports `every?`, `some?`, `count-if` and
`collect`. Inline `reduce` accepts `reduced` as a tail expression. The
step returns the new accumulator and a stop flag as ordinary Odin
results. The loop checks the flag before another pull. No runtime
protocol lookup or lazy sequence is needed.

The tests cover 110 combinations of 0–9 available items and a stop at
position 1–11. Each run opened once, made exactly `min(size + 1, stop)`
requests including any EOF check, and closed once. Direct consumers
of the same iterator made zero pulls for `take 0` and three each for
a loop breaking on item 3 and a transduction taking three items.
`collect` built arrays of integers and owned Data in one pass.

Three compiler issues surfaced during testing.

- A callback returning Data and a boolean leaked the original reference
  when a caller conditionally returned the Data or assigned it to the
  accumulator. The reduced example leaked 304 bytes over two steps.
  A standalone reproduction without experimental extensions leaked
  152 bytes. Both pass memory tracking after extending the fallback
  cleanup for destructured callback results.
- A captured reducer could leave a stale copy in its caller after a
  body edit. Shortening a stream changed a cold result to `true 2 1`
  while a warm client kept `false 3 1`. Both now agree. The cache also
  follows edits to iterator next and disposal names.
- A REPL abort in a captured specialization emitted an empty return for
  a procedure with a single result. Generated safe points now use its
  actual return type. A live REPL evaluates both a reduce-only predicate
  and an inline reducer with early exit.

Both compiler configurations passed 1,043 tests each.
The 29 access tests and 89 ownership transfer tests passed with memory
tracking and ownership audit. The latter emitted the same six KVO008
warnings as the baseline. All 23 CLI and 17 LLVM REPL tests passed.
The isolated verifier also checked changed signatures, imports and cache
recovery.

## Captured predicates and direct iteration

The [access fixture](../experiments/static-extensions/access/main.kvist)
now calls `some?` with a local target and forwards a captured predicate
through `report.all?`. Two values can be captured together, and a Data
predicate can borrow a local Data value. The compiler keeps the declared
callback signature for type inference and passes the extra arguments to
the generated Odin procedures. For a compile-time callback the capture
types must be bound before the callback parameter. Otherwise Odin reports
a partially polymorphic procedure when forwarding the callback.

The [stream adapter](../experiments/static-extensions/access/stream/stream.kvist)
opts into direct iteration with `[reduce-step reduce-stream :source items]`.
The generated `filter`, `map`, `take` example has one loop, one output
allocation site and direct calls to open, pull and close. It creates no
intermediate collection. The same generic `sum-first` accepts a native
slice and a stream through another package. A tracking allocator recorded
zero allocations across a captured `some?`, a forwarded `sum-first` and
the equivalent direct iterator transduction. Each consumed three items
and closed its cursor once.

The test varies the stream length from 0 through 8 and the quota from 0
through 6. The filter skips the first two items. All 63 combinations open
and close once. A zero quota requests nothing. Positive quotas request
exactly `min(size + 1, 2 + quota)` items including an EOF check when needed.
Changing only the registered iterator changes the sum, pull count and
close count from `6 3 1` to `1 2 1` on both cold and warm builds. The
live REPL rejects a missing source and recovers when it is restored.

The source annotation is provisional. An adapter must keep its reduction
and iterator in agreement. The compiler checks their types, while tests
establish their order and stopping behavior.

Both compiler configurations passed 1,045 tests each. The 37 access tests,
23 collection tests, 8 transform exit tests and 89 ownership transfer tests
passed with memory tracking and ownership audit. The same six KVO008
warnings remain in the ownership transfer fixture. All 23 CLI and 17 LLVM
REPL tests passed, as did the isolated extension verifier.

## Derived collection algorithms

The [five algorithms](../experiments/static-extensions/README.md#five-algorithms-from-reducible)
use the existing reduction protocol. The new experimental parameter
`xs: (ops.Reducible $C $T)` binds the concrete receiver and item type
together. A generic wrapper can call `distinct` and then `count` on a
reduction-only interval, a dynamic array or Data. In the generated Odin,
the first two paths delete the native result and the last releases Data.
The field-selector specialization of `group-by .serial` reads `x.serial`
inside the reducer, including when the caller supplies an empty batch.

A stream of 100 elements closed after three pulls when `find` matched
the third item. Each complete pass through `frequencies`, `distinct` and
`group-by` took 101 pulls including EOF and one close. The algorithms
also work with the interval that has no pull iterator. Tests check
structural Data keys, grouping order, nil as a successful search result,
unchanged array seeds, and Data list, vector, map and set destinations.

The compiler suite passed all 1,046 tests with the experiment enabled and
again with it disabled. All 23 CLI and 17 LLVM REPL tests passed. The
[verifier](../experiments/static-extensions/verify.py) also checked a live
REPL, reversed overload order and removal and restoration of an adapter.
Memory tracking and the ownership audit passed for 47 access tests, 23
collection tests, 89 ownership transfer tests and 8 transform exit tests.
The ownership transfer suite still reports six conservative KVO008
warnings about cleanup of returned fields.

### Allocation measurements

The [measurement program](../experiments/static-extensions/access/measure/main.kvist)
runs the same 1,024-element integer slice twice, first with unique values,
then with values repeating modulo four. Each operation gets a fresh Odin
tracking allocator. The table gives allocation requests and cumulative
bytes requested during construction, excluding input setup and printing.
These figures are from macOS arm64 with Odin `dev-2026-09:a2fb372b7`.

| Operation | Unique keys | Qualified arr calls / bytes | Generic calls / bytes |
|---|---:|---:|---:|
| frequencies | 1,024 | 2 / 73,984 | 9 / 99,264 |
| frequencies | 4 | 1 / 24,704 | 1 / 320 |
| distinct | 1,024 | 3 / 60,672 | 17 / 87,104 |
| distinct | 4 | 2 / 25,728 | 2 / 384 |

The qualified implementations reserve space based on input length. The
generic implementations start small, so repeated keys cost less memory
and unique keys cause additional growth. Generated slice specializations
call the reduction loop directly with a typed step and a pointer to the
output. The distinct step also receives a pointer to its temporary map.
There is no intermediate array of source items or protocol dispatch table.
This test does not measure throughput. A bounded capacity hint is worth
testing before choosing a default.

## Independent collection library

The [rolling window](../experiments/static-extensions/README.md#an-independent-rolling-window)
provides a test where physical storage order differs from iteration order.
The library builds with the ordinary compiler. The separate adapter reuses
its public size, index and iterator declarations and implements one
reduction procedure. The application imports the adapter directly.
Reversing imports works. Removing the import, making a member private or
substituting a compatible member from an unrelated package fails.

The [window tests](../experiments/static-extensions/rolling/main.kvist)
check capacities 0 through 8 after 0 through 25 writes. In all 234 cases,
indexing, iteration, reduction and transduction agree with the expected
suffix of the input. The allocation counter stays at zero across a
forwarded last-item lookup, sum, search and a fused filter/map/take sum.
For input 2, 5, 6, 7 these return 7, 20, the first odd value 5 and 10.
The generated Odin calls the original library procedures directly.

The [algorithm tests](../experiments/static-extensions/access/main.kvist)
also run eager map, filter and map-indexed on a reduction-only interval.
The same imports support one-argument transform steps on iterable sources.
Data keeps its own result representation. A native dynamic array of Data
can now feed a captured reducer through the required slice view. Filtering
retains matching Data nodes so they survive cleanup of the source.

Two independent compiler fixes apply in the default configuration.
An anonymous function in a package defining `map` now resolves
`(map string int)` in its signature as a type and `(map x)` in the body
as the package function. A local `([]Data [a b])` with `a: Data [1]` and
`b: Data [2 3]` previously leaked four allocations totaling 336 bytes on
arm64. The ownership analysis now treats these elements as borrowed.
The [regression test](../examples/coverage/packages/ownership-data-edge-tests.kvist)
also repeats the same binding in the view. The original bindings must
remain alive for as long as the view is used.

All 1,046 compiler tests passed both with and without the experiment.
The 7 window, 51 access and 23 collection tests passed with memory
tracking and ownership auditing. The default compiler passed the seven
[runtime suites](testing.md) and the package edge suite, 289 tests in
total. No leaks or invalid frees were reported. The 6 KVO008 warnings in
ownership transfer and 48 in package edge matched the output of
`fce2658f` line for line. The 23 CLI and 17 LLVM REPL tests passed, as
did the live REPL checks in the [verifier](../experiments/static-extensions/verify.py).

## Protocol syntax trial

The [current experiment](../experiments/static-extensions/README.md#protocol-syntax)
uses `defprotocol` to declare a protocol and its operations together. The
loader makes those names visible before resolving imports. The default
compiler still accepts ordinary procedures named `defprotocol` and
`extend-type`. The experiment keeps `extend-type` and `reducible-from`
in Kvist. The compiler exposes the receiver and yield types of a unary
iterator to the macro during the current expansion.

The [bridge](../experiments/static-extensions/rolling/bridge/bridge.kvist)
now needs two existing procedures and a single iterator name. The handwritten
reduction shown in the earlier trial is gone. Both versions of the stream
adapter pass the same 52 access tests with memory tracking. With five items
available, `every?` rejects the third, stops at three pulls and closes once.
Changing the cleanup function to close twice gives two closes on cold and
warm builds. Removing the source registration disables generic iteration.

The [verifier](../experiments/static-extensions/verify.py) builds a separate
Access protocol with two inline implementations. A call to `head` returns a
Row whose field is 11. Generated Odin calls the selected method directly.
Both `lib.Access` and an explicit `:refer [Access]` work in the adoption and
function signature. A third package derives a reduction using an iterator
that yields Row. Mapping `.n` over the batch produces `[11, 20]`, including
when the bridge imports the model under a different alias first.

**Follow-up, 26 December 2026.** We chose the syntax above and explicit
adoption. Access supplies `count` and `nth`, while `(Counted $C)` requires
the adapter to adopt Counted explicitly. This lets a library make promises
beyond the shape of a method. Functions that only need the operation can
still use an unconstrained receiver and call it directly.

The [overlap test](../experiments/static-extensions/README.md#overlapping-protocols)
initially failed with `conflicting implementations of count for Batch`
when both protocols selected `count-batch`. The linker now checks
adoptions separately from method targets. The [standard library trial](../experiments/static-extensions/README.md#standard-library-trial)
also exercises two separate adapters. Generated Odin calls the window's
size and indexing procedures directly in both import orders. Replacing
the shared size procedure with a separate function in each adapter
produces the same diagnostic with both source locations in either order.

All 1,046 compiler tests passed in both configurations, along with the
23 CLI and 17 LLVM REPL tests. The isolated verifier passed, including
the 7 rolling window and 23 collection tests. The live REPL returned 6
for the sum of the first three items before and after replacing the
handwritten reduction with `reducible-from`. The separate Row iterator
case was added and run again against the same compiler.

## Collection packages

On 26 December 2026 the [collection algorithms](../src/kvist/coll/algorithms.kvist)
and [protocol declarations](../src/kvist/coll/coll.kvist) moved into
`kvist:coll`. The [extension macro](../src/kvist/protocols/protocols.kvist)
lives in `kvist:protocols`. Both packages require the experimental compiler.
The [example](../experiments/static-extensions/stdlib/example/main.kvist)
prints `4 20 [4, 10, 12, 14] [10]`. The [tests](../experiments/static-extensions/stdlib/main.kvist)
use the same overloaded callbacks with native arrays, Data and a window.
The verifier copies the library for its negative tests.

A separate application outside the repository used the installed library
with `KVIST_ROOT` unset. Its local `Report` implementation of Counted,
a native map/filter pipeline and integer reduction printed `true 42 8`
on a cache miss and again on a hit. Both `doc` and `lookup` resolved
`empty?` to the installed algorithms file, and `xref` found `coll.Counted`
in the protocol declarations. The default compiler diagnosed the missing
experimental flag at the import. The verifier also checks that an indirect
import cannot activate an adapter and that REPL edits update dispatch.

The [allocation program](../experiments/static-extensions/access/measure/main.kvist)
compares a slice of 1,024 integers with values repeating modulo four.
The filter keeps 512 even values. The table shows allocation requests
and cumulative requested bytes on macOS arm64 with Odin
`dev-2026-09:a2fb372b7`. Input construction and printing are excluded.

| Operation | Original derived algorithm | Current `kvist:coll` | Qualified `kvist:arr` |
|---|---:|---:|---:|
| map | 8 / 16,320 | 1 / 8,192 | 1 / 8,192 |
| map-indexed | 8 / 16,320 | 1 / 8,192 | 1 / 8,192 |
| filter | 7 / 8,128 | 1 / 8,192 | 1 / 8,192 |

The initial capacity is the input length for native arrays. This trades
64 additional requested bytes for six fewer allocation requests in the
filter case. A very selective filter can leave most of the buffer unused.
Other reducers grow the result without a preliminary pass. These are
allocation measurements only. The distinct and frequencies measurements
above still apply.

The same trial exposed three issues in regular Kvist. [Explicit imports](language.md#imports-and-exports)
now win over implicit core macros, including for `empty?`. The [slice rules](language.md#slices)
now cover type inference and ownership of attached views. The array library
accepts `(arr.reduce + 0 xs)` as well as typed callbacks. The
[artifact tests](../tests/compiler_package_artifacts_test.odin) also exercise
an imported macro changing its expansion without changing its signature.
The calling package now records the expansion in its cache key.

## Automatic collection names

The [invoice program](../experiments/static-extensions/stdlib/implicit/main.kvist)
compiles without source imports in the experimental build. Before the
ownership fix, even an explicit import produced an error asking the caller
to bind the owned map result. The compiler now binds the filter and map
results and emits both cleanups. A side-effecting reduction seed runs
before the receiver. The pipeline still allocates intermediate arrays.

The [resolver](../src/odin/kvist/experimental_core_collections.odin) checks
for collection calls after loading explicit imports. This avoids an import
cycle through the macros that the library uses itself. A type-only use of
`(map K V)` or `(distinct T)` and a standalone transform do not require
the eager implementation in generated Odin. Static builds now scan the
candidate forms before adding the implicit dependency. The REPL uses a
separate manifest because a future expression can introduce a call. The
[measurements](../experiments/static-extensions/core-discovery.md#after-narrowing-static-dependencies)
show a reduction from 15 files to one for a plain program, a type-only
use or a transform. Eager calls still visit all 15.

The [verifier](../experiments/static-extensions/verify.py) checks a cold
result of 165, a warm result of 165, a change to 167 after editing the
copied library, and a restored result of 165. It also checks source
locations for bare and qualified names. A separate application run against
the installed layout with `KVIST_ROOT` unset also produced 165 on a miss
and a hit. Its generated `paid_total` procedure contains two deferred
deletes. In a fresh REPL with no imports, a direct reduction produced 9,
and a newly defined function containing `reduce` returned 33 on a later
evaluation. The verifier now also edits the library while a plain static
program and an eval context share a source file. Static runs keep hitting
the cache while the same eval expression produces 6, then 9, then 6 again.

The compiler now gives `map` and `distinct` safe Odin identifiers when
used as values, including procedure names, parameters and struct fields.
It preserves type constructors, package aliases and quoted Data. A
[regression](../experiments/static-extensions/stdlib/implicit/shadow/main.kvist)
makes a local `map` in a macro template visible from the next initializer,
even when an independent reduction loads the whole collection library.
The [imported macro tests](../experiments/static-extensions/stdlib/implicit/templates/main.kvist)
cover statically spelled calls in templates. The later
[application trial](#applications-with-adapters) also covers operations
whose names only become known during expansion.

The [managed pipeline](../experiments/static-extensions/stdlib/implicit/managed/main.kvist)
reduces an array of Data values and maps it back to integers. The emitted
cleanup releases each element before freeing the temporary buffer. When
a callback returns a string into a temporary Data element, owning the
output array alone is insufficient. The verifier checks that this case
still requires a binding. Keep the backing values alive through the last
use of the strings.

Two loops over `(map wrap xs)`, one binding each item and one destructuring
it, used to leak 912 bytes for three input integers. A loop over
`(map value (map wrap xs))` leaked 552 bytes including the inner buffer.
Both now pass memory tracking. Loop exit releases all elements, including
unvisited ones after `take` or an early return. Returning Data retains the
result. Returning a native string into an element of the temporary array
now gets a source diagnostic. Returning a newly allocated string works.
The checks cover direct uses and local aliases. They do not prove arbitrary
effects through foreign procedures.

A borrowed loop item and an outer Data owner can have the same name.
In that case a return from inside the loop retains the item and still
releases the outer owner. A [tracked test](../examples/coverage/packages/ownership-data-matrix-tests.kvist)
also covers an empty input where the outer value is returned instead.
Storing the item in a Data variable uses the normal managed assignment.
For a native array, retain a reference for storage with `data.retain` or
`data.append-retained!`.

The [frontend profile](../experiments/static-extensions/core-discovery.md#where-eager-compilation-spends-time)
compares equivalent array, qualified collection and automatic calls. Most
of the extra compiler work was in Odin emission for library declarations.

### Library reuse

26 December 2026. A [callback edit](../experiments/static-extensions/core-discovery.md#reusing-emitted-libraries-after-a-change)
now reuses the emitted array, Data and collection packages. Kvist still
reads the program, expands macros, lowers declarations and infers ownership
before making a reuse decision. Each file compilation has a fresh counter
for macro-generated names. Compiling the same program twice in a single
process now preserves the library keys. Independent interactive expansions
continue to receive unique IDs.

The [interface tests](../tests/compiler_package_interface_test.odin)
exercise changes that can alter code at a call site. Struct field defaults,
the original spellings of decoder keys and enum variants, and overload
members all participate in the interface. A caller can also emit its own
copy of a generic procedure for a managed argument or captured callback.
Such a copy can remove the last Odin import of the provider. Kvist records
the provider dependency separately and checks its package source hash.
An unrelated change in that package can recompile a specialized caller.
Ordinary procedure calls retain interface-based reuse.

The [CLI regression](../scripts/test_frontend_cache.sh) compares cold,
warm and partially reused diagnostics from an unused library function.
It compares generated files and source maps with a cache-disabled run,
checks fallback from malformed maps and exercises both scopes of cache
clearing. The [collection verifier](../experiments/static-extensions/verify.py)
switches between two library roots while leaving both source trees intact.
The unchanged client prints 165, 167 and 165 as the selected root changes.

Both cache levels now use a table of file paths and eight integers per
source mapping. In a separate nine-pair invoice trial, the package cache
JSON fell from 628,736 to 224,471 bytes. The ten generated Odin and map
files matched byte for byte. That trial measured the map change in
isolation, before split compilation started sharing the graph cache.

A fresh frontend check of the invoice example emitted five packages.
The subsequent build reused all five, recorded zero Kvist frontend time
and produced a program that printed 165. The full compiler suite passed
1,088 tests per mode and the CLI suite passed 27 per mode. The experimental
verifier and tooling integration script also passed. After the final cache
repair changes, both modes passed the focused package and import checks
and the CLI suite again.

Profiling exposed a separate variadic argument bug. With `core:fmt`
imported, `(println (let [x 2] (+ x 1)))` could emit a block returning
`..any`, which Odin rejects. The block now infers `int` and prints 3.
A [regression](../tests/compiler_imports_test.odin) also checks that
later positional arguments use the variadic element type even when the
procedure declares named options after the variadic parameter.

### Reusing resolved imports

26 December 2026. After a callback edit, Kvist can reuse the resolved
imports and expanded library forms before it decides which generated
packages to reuse. The [benchmark](../experiments/static-extensions/core-discovery.md#reusing-resolved-imports)
checks the result of each native build.

The CLI fingerprints the compiler, selected library roots, imports,
siblings and Odin sources. It includes the implicit core library even
when the entry file has no explicit imports. The compiler rereads the
entry package and checks its declarations, import forms, local names and
need for automatic collection operations. An explicit import of
`kvist:coll` can keep the file set unchanged while an edit switches
between `c.map` and `map`. Those calls require different resolutions.

The [import snapshot](../src/odin/kvist/import_snapshot.odin) keeps
original macro and iterator declarations available for application
expansion. It restores the counter for generated names after replaying
the library. A root macro or iterator disables this shortcut. A library
expansion that reads a file or generates a macro is never saved. The
[verifier](../experiments/static-extensions/verify.py) compares the
resulting Odin and source maps against a fresh translation and checks
recovery after a truncated write. Macro-generated references to missing
qualified core members still produce a Kvist diagnostic.

Every graph miss still lowers the current program and infers ownership.
Within one compilation, a procedure is revisited when its parameter
ownership or a procedure it consulted changes. Tooling now initializes
the same feature tracking for keyword literals. Previously both
`lifetimes` and `symbols` could crash on
`(defn f [] -> []keyword (let [k [:ok]] k[:]))`.

Individual package entries store Odin text and compact map coordinates
in a checked binary file. Complete graph maps retain the JSON format.
The linker adds imports from the current graph after saving the package.
The [two-program test](../scripts/test_frontend_cache.sh) catches a
previous leak where `t__testing.T` picked up an unrelated `testing`
import and shifted source lines in a later program. The
[symlink tests](../scripts/test_import_symlink_cache.sh) cover imported
paths that exchange targets while the set of source files stays the same.
The CLI and REPL preserve the entry directory used for relative imports.
Two directory links to one program can therefore import different
siblings. A symlink to the entry file itself still bypasses caching.

The final compiler suite passed 1,100 tests in each mode with memory
tracking enabled. Both CLI variants passed 28 tests each. The experimental
verifier and tooling integration suite also passed, including REPL edits
and the Emacs integration. The [adapter benchmark](../experiments/static-extensions/core-discovery.md#editing-a-window-adapter)
checks the result of reversing the indexing order without changing the
client or any public signature.

### Linking native collections

26 December 2026. The [paired trials](../experiments/static-extensions/core-discovery.md#linking-native-collections)
compare the previous compiler and library with the smaller generated
graph. The integer pipeline now emits 2,530 bytes of Odin across the
application, collection package and shared package. The same source
previously emitted 189,449 bytes.

The library shares the [collection subset](../src/kvist/data/collections/collections.kvist)
of Data between `kvist:coll` and `kvist:data`. Public Data operations
remain available through their usual import. Neither package needs
`kvist:arr`. The core macro `dotimes` evaluates its limit once, supports
`break` and `continue` and allocates no sequence. It works in both modes.
The Data implementations of `keys`, `vals`, `vec` and `list` reuse a
retained buffer. With four items the tracking allocator recorded two
allocations totalling 248 bytes per call, down from three totalling 376.

The experimental compiler can call a statically selected operation
directly. For a plain value, it can distinguish writing to a native array
from retaining an item in an array of Data. The [linker](../src/odin/kvist/package_collections.odin)
examines all callers, including cached packages and specializations. It
keeps unresolved overload candidates and falls back to the complete
library for stateful packages or unresolved dependencies. It still
checks unused Kvist bodies and saves complete library entries. Both
modes [select shared Data helpers](../src/odin/kvist/emit_shared_data.odin)
from the linked packages, literal initializers and transitive helper
references. An unrecognized runtime template keeps the full helper set.

The [edit tests](../experiments/static-extensions/verify_native.py)
compare generated Odin and source maps byte for byte with caching
disabled. They switch between slices, inferred native arrays and
explicit Data, change an adapter, and introduce an error in an unused
library procedure. The [managed tests](../experiments/static-extensions/stdlib/implicit/managed/main.kvist)
also return filtered and remapped Data arrays after cleaning up the
source. Returning views into temporary items still fails.

Passing a procedure that consumes an argument through an ordinary
borrowing callback previously allowed cleanup twice. The compiler now
reports the known mismatch at the callback argument. The
[ownership tests](../tests/compiler_ownership_inference_test.odin) cover
named and anonymous procedures, aliases, overloads and direct calls.

Both modes passed 1,108 compiler tests and 28 CLI tests each. The
experimental verifier and the tooling suite passed, including REPL and
Emacs integration. A clean install outside the checkout passed the 67
Data API tests in both modes with memory tracking and ownership auditing.
The installed experimental CLI printed 165 for the invoice example.

The public immutable `append` in `kvist:data` shadows the native
operation. Sorting and counting use indexed writes to pre-sized buffers.
The [qualified operation](packages.md) now lets code in the same package
choose native storage explicitly with `(core.append (addr out) x)`.

## Typed macro parameters and ordinary function calls

27 December 2026. The [standalone experiment](../experiments/typed-macros/README.md)
uses `KVIST_EXPERIMENTAL_TYPED_MACROS` alone. The same normalization
procedure yielded `"åpen"` from a constant, a macro and a runtime call.
A separate runtime counter verified that the `Form` example performs
one read. The scalar version rejected a runtime-dependent call at the
argument. A procedure named `name` exercised three paths. The macro
operation inspected a symbol, the quoted call remained syntax and
`comptime` selected the ordinary procedure.

The model library uses a private key function and templates for
struct encoders and enum labels. A third package called both generated
functions. The editor identified their source locations. Replacing a
helper in the REPL changed the field key, then replacing the struct
added the new field to the same encoder. A rejected generator edit
preserved the previously installed function. The field verifier checked
same-size edits with unchanged modification times, cache restoration,
source maps, unsupported operations and evaluation limits.

The [pinned application checks](../experiments/buildtime/applications/README.md)
used temporary source copies. Kimen checked four settings. Ro checked
normalization, phase and delta-field policies, including a warm edit to
case conversion. Vev exercised a 13-field statistics encoder, an enum
label and specialized transaction checks. Memory tracking passed for
all three fixtures. The ownership audit still reported 13 upstream
warnings for Kimen, 24 for Ro and 604 for Vev. None pointed to the
added fixture files.

On macOS arm64 with Homebrew Odin `dev-2026-09:a2fb372b7`, the
[example comparison](../experiments/typed-macros/compare.py) found
identical generated Odin and diagnostics for all 98 main programs,
both between profiles and against Kvist `e98509d2`. The experimental
Odin matrix on `a3360498` passed native runs, nREPL, mandatory LLVM discovery
and object checks for Linux i386, Linux amd64 and Darwin arm64.
Cross-target checks build and inspect objects without executing them.

The [implementation plan](implementation-plan.md#m4--let-a-library-generate-code-from-declarations)
records the remaining discovery and evaluation limits.

### Editing a generated library

27 December 2026. The [typed macro example](../experiments/typed-macros/README.md)
now supports importing a generator at the prompt and working from a test
file. Checking a nested `let` used to leave its locals visible to later
debug captures. A separate problem affected `kvist:test` because a
known dynamic array could be destructured in place of the map lookup
pair. The library now reads the entry once under its lock and returns
an explicit pair. Both fixes are exercised in the Odin matrix.

The [record library](../experiments/derivation/records/README.md) passes
the same nine tracked tests and rejection checks with either the typed
flag alone or the older derivation and build-call flags. A second pair
of tests compares generated encoders and both decoder paths with
handwritten Kvist. The test suite checks public error paths, defaults,
alias collisions and ownership after the input goes out of scope.

A whole-program cache hit can conceal a broken import snapshot. In a
temporary directory with copies of `experiments/typed-macros/json` and
`model`, we ran `frontend-check --timings-json` on this entry, then
changed only the number from 7 to 8 and repeated the check.

```clojure
(package main)
(import json "json")
(import m "model")
(import edn "kvist:edn")
(json.defencoder show m.User)
(defn main [] (edn.prn (show (m.User 7 "Ada"))))
```

Both second runs reported an import hit. With the typed compiler at
`d57bc523` the type was missing. With the fix, compilation succeeded and
reused seven generated packages. On this local macOS arm64 fixture the
import snapshot grew from 1,190,056 to 1,843,760 bytes. The absolute
sizes include temporary paths and source text. The typed profile keeps
original declarations so a warm build checks the same input as a cold
one. The [snapshot test](../tests/compiler_import_edit_test.odin) also
checks invalidation through a private transitive helper.

### Reusing typed declarations and measuring the REPL

27 December 2026. A typed import snapshot now stores repeated source
text once. A raw declaration can also refer to an identical expanded
tree. The comparison includes spelling, flags, spans and documentation.
A helper containing a user macro that expands to a literal must still
fail the scalar check on a hit. The regression places that helper
between ordinary procedures and uses a function generated from a
macro-created struct in the same imported file.

The [measurement script](../experiments/typed-macros/measure.py) ran
the preceding edit with both CLIs in each order, with separate caches
on macOS arm64 and Odin `dev-2026-09:a2fb372b7`. Both builds used only
the typed macro flag and warnings as errors. The edited entry missed
the whole-program cache and reused seven packages in all four runs.

| Measurement | Before at `e38fd285` | With sharing and generator changes |
| --- | ---: | ---: |
| Import snapshot, bytes | 1,844,564 | 1,360,633 |
| Cold frontend check, ms | 227–228 | 234–264 |
| Edited frontend check, ms | 70–71 | 71–73 |
| REPL frontend, ms | 188 | 189 |
| REPL generated source preparation, ms | 329 | 328 |
| REPL Odin build, ms | 483 | 482 |
| REPL controller total, ms | 1,264 | 1,215 |

Each session evaluated the generated encoder with six distinct inputs
and checked the output. REPL rows show medians over the ten requests
per compiler after excluding the first in each session. The total
includes the phases above. Snapshot size fell 26.2 percent. Cold checks
took longer in this small sample. The measurements do not establish a
latency improvement. Source preparation and native compilation deserve
separate profiling before further work on the interactive path.

### Generator and ownership checks

The [typed generator](macros.md#generating-a-function) can use a
struct or enum generated earlier or later in its file. Discovery still
requires a direct destination. The [string and integer trials](../experiments/buildtime/README.md)
and [dependency trial](../experiments/buildtime/dependencies/README.md)
now run in both profiles. The 169 guarded integer pairs agree with
native execution. The typed evaluator rejects the intermediate
`46341 * 46341` even when only the sign is used. The earlier derivation
can attach a target-width assertion to its output procedure.

An assignment to a known slice or fixed array now supplies its element
type to a vector literal. Borrow analysis tracks the backing array
through named struct copies and field replacement. A separate
[retry pilot](../benchmarks/agent_changes/README.md#retry-pilot-on-27-december-2026)
confirmed that an empty early return and a successful transfer of a
dynamic scalar array can share a cleanup policy. The compiler continues
to warn when a different path can return borrowed storage.

The [agent pilot](../benchmarks/agent_changes/README.md) records all four
first submissions by outcome and distinguishes source token counts from
session usage. The first failed edit led to a more specific diagnostic
for unsupported callback shorthand in a transform.

## Derivation and build-time helpers

26 December 2026. Three opt-in experiments explore how much a library
can express using normal Kvist declarations. The default compiler still
uses its existing macro and runtime rules.

```clojure
(derive codec.to-data vev.Query-Stats stats-to-data)
(derive codec.enum-label vev.Value-Kind kind-label)
```

The [Vev fixture](../experiments/static-extensions/applications/derive.kvist)
uses the same [library](../experiments/derivation/codec/codec.kvist) as the
small model. Its two tests check the order of all 13 statistics keys,
three nonzero values and three enum labels. All Vev declarations come
from the unchanged upstream snapshot. The generator chooses supported
types and the representation of each field. Kvist supplies the ordered
syntax of the requested declaration. The explicit destination gives the
editor, package resolver and REPL a binding before expansion.

The [derivation verifier](../experiments/derivation/verify.py) compares
generated and handwritten Odin procedure bodies after normalizing
temporary names. It checks that a cloned string and a retained Data
child survive the source scope. Changing a struct or enum in an imported
package refreshes generated code, even after a same-size edit with a
restored modification time. The CLI now checks file change time on
macOS and Linux and verifies content when that timestamp is unavailable
or has whole-second precision.

A REPL definition of a struct with one more field immediately changes
the generated encoder. This works for a request at the prompt or in
the context file. An ordinary procedure invalidated by a layout change
still needs to be resubmitted. A generator can now pass the offending
field or variant to `error`. Both the CLI and the JSONL REPL show the
request and the original declaration. The REPL retains the working
encoder when a type edit fails. Earlier interactive forms use the
location `<session>` because their original editor paths are unavailable.

The [field-name trial](../experiments/buildtime/README.md#sharing-a-field-name-function)
calls the same ordinary typed Kvist function at runtime and from a
generator. Changing its mapping from `id` to `pk` changes both results.
The generator consumes the string during expansion. Only a bounded
subset of typed expressions runs in the compiler. Both branches must
qualify. The [integer comparison](../experiments/buildtime/README.md)
uses a separate native worker on a fixed trusted input. The compiler
never starts that worker.

[Marked template locals](macro-hygiene.md) such as `value#` receive a
fresh name after interpolation, including when a later splice already
uses the candidate name. The ordinary rules for unmarked symbols still
apply. The [Odin comparison](odin-compatibility.md) records the separate
toolchain and REPL checks.

### Transitive helper calls and record decoding

The [three-package example](../experiments/buildtime/dependencies/README.md)
uses a private helper, a condition and a second imported function with
the same name as its caller. A dependency edit two imports away changed
both runtime calls and generated keys. Restoring the input reproduced
the original Odin packages and maps. An early implementation could
resolve an undeclared library function to a caller's definition. Build
calls now require resolution in the package that wrote the call. This
also applies to calls from imported macros and cached private helpers.

The [public view](../experiments/buildtime/fields/library/fields.kvist)
uses a typed predicate to decide whether to include each key. The REPL
test changes only `wire-key`. The full encoder then writes `{:pk 7}`
and the public view writes `{}` because its predicate only accepts
`id` and `name`. The generated code contains no predicate call.

The [record codec](../experiments/derivation/records/README.md) uses
an explicit child encoder, an enum encoder and a strict decoder. Six
tracked tests cover an EDN round trip, an omitted default, invalid
values, unknown keys and lifetimes after the input has left scope.
Both generators reject duplicate external names before emission.
Renaming currently applies to outer keys. The decoder builds an
intermediate Data map, which can be expensive for wide records.

The codec also exposed a default compiler bug. After
`(import d "kvist:data")`, `(d.decode-strict Row {:id 7})` could
generate `Undeclared name: d__Decode_Error` in the shared runtime.
The package containing the actual decode error type now provides the
aliases. The [cache test](../tests/compiler_package_artifacts_test.odin)
builds a consumer without a decoder first, then adds decoding and
validation while reusing library output.

### A package resolution regression found in Vev

A main package imported `kvist:data` as `data`. A library imported it
as `kdata` and used both `(data.vector? item)` and
`(kdata.equal? item item)`. Previously the first import could suppress
implicit Data calls in the library. Odin then reported
`Undeclared name: data` for `data.vector_p(item)`. The emitter and type
inference now share one lookup for remaining implicit calls after the
compiler resolves qualified source imports. The
[regression tests](../tests/compiler_packages_test.odin) cover both import
orders and an explicit Odin package alias named `data`.

### Integrated checks

On macOS arm64 with Odin `dev-2026-09:a2fb372b7`, the full compiler
suite passed 1,183 tests in each of two builds. One used defaults. The
other enabled derivation, automatic local names, build calls and static
extensions together. Some tests check the default behavior or return
early when their experiment is off. Both CLI builds passed 31 tests
and the REPL passed 18 with mandatory LLVM integration.

The full runs preceded the [scratch storage change](../experiments/buildtime/README.md#scratch-storage).
After it, 14 focused compiler tests and the field, dependency and record
checks passed. The latter examples also ran with just derivation and
build calls enabled. The [Kimen and Vev checks](../experiments/static-extensions/applications/README.md)
included two new derived procedures on Vev and introduced no new
ownership warnings.

The earlier [Ro quick check](../experiments/static-extensions/ro/README.md)
produced identical single-file Odin and diagnostics for the unmodified
native client in both builds. Each ran 15 upstream tests and two tracked
selection tests. The temporary `keep` and `find` rewrite passed the same
17 checks. The [Kimen and Vev verifier](../experiments/static-extensions/applications/README.md)
compares normal application behavior, including persisted SQLite results.
The upstream applications still have conservative ownership warnings.

### Ordinary Kvist functions in generators

27 December 2026. The [Vev experiment](../experiments/static-extensions/applications/README.md#using-existing-vev-functions-during-compilation)
uses the existing `tx-data-op-known?` and `tx-data-op-needs-attr?`
from Vev revision `2dce405c` during expansion. Neither function needed a
special declaration or a second implementation. For `:db/add` the
generated code validates the runtime attribute name. For
`:db/retractEntity` it only compares the operation. An unknown operation
fails at the request. This covers one part of transaction validation.

The [integer example](../experiments/buildtime/README.md#computing-integers-inside-a-generator)
produced the same six results through a native worker, a standalone
semantic analyzer and `build-call`. Another 169 input pairs agreed across
generated constants and native execution with nested conditions and
three potential zero divisors. Both arms are checked and charged to
the expression limit. Only selected operations execute. A failed REPL
edit left the previous result available. Word size remains host-dependent.

The [record library](../experiments/derivation/records/README.md#choosing-an-encoder-for-each-field)
now accepts explicit encoders for native child fields. It supports
different projections of one imported type and avoids translating keys
when all names match. Nine tracked tests covered both paths, including
a changed package alias and an edit to a child encoder. The opt-in
[macro resolver](macro-hygiene.md) also distinguishes a private helper
from an identically named parameter through forwarding and nested quotes.

Four fixes apply to the default compiler too.

- Forwarding a decoded native record could free its strings before
  return. The [wrapper test](../examples/coverage/packages/package-edge-tests.kvist)
  transfers the result or cleans it up according to the selected path.
- [Macro folds](../tests/compiler_macro_eval_test.odin) preserve an owned
  accumulator or item returned by the reducing operation.
- [Hexadecimal digits](../tests/compiler_numeric_literal_test.odin) in
  `0xFE` and `-0x1e` now produce integers in Data.
- The [REPL adapter](../tests/compiler_repl_test.odin) resolves functions
  named `result`, `args`, `arg-count` or `value` outside its local scope.

On macOS arm64 with Odin `dev-2026-09:a2fb372b7`, both default and
combined experimental builds passed all 1,190 compiler tests, 31 CLI
tests and 57 tracked package edge tests. The mandatory LLVM run passed
18 REPL tests. Some compiler tests return early when their feature is
disabled. The Kimen and Vev CLI comparisons recorded 13 and 631 existing
ownership warnings respectively in each mode. In the
[Ro comparison](../experiments/static-extensions/ro/README.md), the
unchanged client linked in both modes and produced identical Odin and
diagnostics. Both ran 266 upstream tests and two tracked selection
tests. The temporary `keep` and `find` variant passed the 15 targeted
upstream cases and two selection checks. See the [toolchain
results](odin-compatibility.md#results-on-27-december-2026) for the
separate cross-compilation and Linux checks.

### P23 and application policies

27 December 2026. [Enum coverage](../experiments/exhaustive-case/README.md)
is now enabled by default. In the Vev trial described below, an explicit
default and a proved exhaustive list both handle all 13 current variants.
Adding a variant invalidates the latter. A local type or generic parameter
that shadows a package type cannot borrow its coverage. The migration
switch `-define:KVIST_EXPERIMENTAL_EXHAUSTIVE_CASE=false` restores
the requirement to supply a default. Explicit defaults and `:else` in
test position retain their meanings. The [native match comparison](../experiments/native-match/README.md)
uses ordinary field tests to cover seven outcomes before a syntax decision.

The [string evaluator](../experiments/buildtime/README.md#working-with-strings)
now applies Odin whitespace, case conversion and case-insensitive equality
rules. The [application verifier](../experiments/buildtime/applications/README.md)
compares Ro's tag, phase and field normalization and Kimen's settings
predicate with their ordinary runtime calls. A size- and time-preserving
edit in Ro changed the generated constant from `"åpen"` to `"ÅPEN"`.
Restoring the source recovered the cache hit. The tests introduced no
ownership warnings. The two source trees already emitted 24 and 13
respectively in those fixtures.

Package-aware `macroexpand` now sees sibling declarations, import aliases
and retained REPL definitions. The editor buffer API continues using the
supplied text. [Hygiene migration checks](macro-hygiene.md#checking-an-existing-macro)
and [enum migration checks](../experiments/exhaustive-case/verify_migration.py)
separately compared generated Odin, maps and diagnostic output with
December Homebrew Odin. Kimen, Vev, Vev's managed ownership suite and
Ro matched in each comparison. Two valid older macros still change
meaning with hygiene enabled, so the experiment remains opt-in.

The [transform tests](../examples/coverage/packages/transform-exit-tests.kvist)
cover temporary buffers produced by an allocating `mapcat` callback.
A split allocates an array of string descriptors. Releasing it leaves
the line bytes with the original owner. Only the full fresh buffer can
be released. A window or a mix of fresh and borrowed results now gets
a diagnostic. Closures pass their captures to the same analysis used for
named callbacks. This prevents a shadowed package procedure from causing
a borrowed slice to be deleted. An [explicit iterator](../experiments/static-extensions/consumers/README.md#borrow-check)
also retains the dependency on the original field of a process result.

At `daa17d67`, the [Ro verifier](../experiments/static-extensions/ro/README.md)
linked the client in both modes. Each version emitted identical Odin
and two warnings and passed 266 application tests and two tracked
selections. The temporary `keep` and `find` variants passed 15 application
tests and the two selections. [Kimen and Vev](../experiments/static-extensions/applications/README.md)
agreed on the five mapping cases, persisted SQLite results and 12
managed ownership tests. The mapped serializer ran both tests with
601 ownership warnings across the application, down from 604. These
checks preceded the captured callback fix in `b0e5f2b6`. After that fix,
the default compiler produced byte-identical Odin, maps and diagnostics
for all four application targets compared with the preceding build.
The final [toolchain comparison](odin-compatibility.md#verification-after-the-fixes)
includes both full compiler suites and the separate ownership checks.

### Checking application code during compilation

27 December 2026. The [Vev trial](../experiments/static-extensions/applications/README.md#using-existing-vev-functions-during-compilation)
now runs an additional unmodified procedure, `vev.attr-name-valid?`.
When both the operation and the attribute are fixed, the generator checks
their compatibility and the attribute spelling once. At runtime
`add-name?` only compares two fields. An invalid literal fails at the
request. Three tracked tests stayed within the existing warning set.
The [string trial](../experiments/buildtime/README.md#working-with-strings)
compared byte offsets, embedded zero bytes and partial UTF-8 slices
against ordinary runtime calls.

An [imported calculation](../experiments/buildtime/README.md#target-integer-width)
returns `true` for both `46340 * 46340 > 0` and `46341 * 46341 > 0` on a
64-bit host. The second multiplication requires a wider intermediate.
Checking the emitted Odin for Linux i386 rejected only that case, even
after switching back to the smaller argument with a warm cache.
[Interpolated macro bindings](macro-hygiene.md#interpolated-bindings)
also survive import reuse. The initializer calls the library helper
while the body uses the new local binding.

The [exhaustive enum trial](../experiments/exhaustive-case/README.md)
removed the fallback `99` from Vev's `value-kind-rank` in a temporary copy.
All 13 ranks agreed. Adding `.Decimal` pointed to `core.kvist:1168:3`.
Restoring the declaration restored the working program. At this stage
the standard build still required a default. P23 enabled proven coverage
by default. Previously a short final
partition could silently select `nil` or run the last body for a
different input.

### P22 and verification

With [several protocol receivers](../experiments/static-extensions/README.md#choosing-an-overload-across-several-inputs),
a concrete batch and a fixed price array can each have a specialization.
The call needs an unambiguous winner for both. Deleting the intersection
member now gives the same diagnostic with either declaration order.
The [regression](../experiments/static-extensions/constraints/main.kvist)
also checks a scalar call between two owned temporaries. The observed
order changed from `132` to `123`, with each allocation released once.

Both builds of the unchanged [Ro client](../experiments/static-extensions/ro/README.md)
produced 1,069,494 bytes of identical Odin and the same two diagnostics.
Each passed 266 upstream tests and two tracked selections. The separate
`keep` and `find` variant passed 15 targeted cases and both selections.
The Kimen and Vev CLI comparisons preserved the 13 and 631 existing
ownership warnings. The [application checks](../experiments/static-extensions/applications/README.md)
ran in temporary copies of pinned revisions.

At `c8774500` both default and combined September Odin builds passed
1,207 compiler tests and 31 CLI tests on macOS arm64. Some feature tests
return early in default builds. The [Odin comparison](odin-compatibility.md#native-generations-on-macos)
records further failures in the full December suite, fixes to native
REPL and reload builds, and the change to imported Odin callback checks.
[After the fixes](odin-compatibility.md#verification-after-the-fixes),
the default December and combined September builds each passed 1,208
compiler and 31 CLI tests. The optimized December experimental CLI
also passed all 307 memory-tracked Kvist tests.

## Core collections by default

26 December 2026. P21 makes the [core collection operations](packages.md#core-collections)
available in a standard build. The implementation and ownership checks
are in `c8618eac`. The [invoice tests](../examples/coverage/packages/core-collection-tests.kvist)
exercise implicit names, an explicit core alias, a shadowing import and
both eager and fused computations. Both ways of summing paid invoices
return 165.

The compiler selects a concrete implementation for native collections
and Data. It follows indirect helper dependencies while linking, so a
native program can use the helpers it needs without pulling in Data.
Generic wrappers accept `[]$T` and `[dynamic]$T`. A value or field named
`dynamic` is escaped in Odin output. Editor queries show the public
package `kvist:core` and retain the implementation file for navigation.

Direct imports of `kvist:coll` and `kvist:protocols`, new protocols and
adapters still require `-define:KVIST_EXPERIMENTAL_EXTENSIONS=true`.
The import check uses the resolved package identity. In this build
[several constrained inputs](../experiments/static-extensions/README.md#independent-protocol-parameters)
can supply different item types to one callback. Ranking a group of
overloaded procedures still requires a single constrained receiver.

### Lifetime and allocation checks

A [process adapter](../experiments/static-extensions/consumers/README.md#borrow-check)
passes all seven tests with a cold and a warm cache. Each of five invalid
variants produces one KVO005 for `process.stdout` before execution.
The new case returns a record containing a view from a `mapcat` transform.
The search follows visible owners through nested fields and constructors
with limits of 24 levels and 512 expressions. Opaque callbacks can still
hide a dependency.

The [optional string check](ownership.md#optional-native-strings) examines
every return path for one named string result alongside plain scalars.
A zero string can share cleanup with a newly allocated string. A borrowed
slice or a key retained by a native map needs separate handling. The
[Vev audit](../experiments/static-extensions/applications/README.md#after-bounded-reservation)
went from 636 to 631 warnings. Nineteen ambiguous results were resolved,
eleven uses still need a decision about stored keys and three uses after
a transfer became visible in `index_storage.kvist`.

The [capacity probe](../experiments/static-extensions/capacity/README.md)
compared five policies across 264 measurements each. On the Ro input
with 128 matches in 1,024 rows, peak result storage fell from 16,384 to
2,048 bytes. Selecting every row kept the 16,384-byte peak and cost one
extra allocation. Rejecting every row required no allocation. A dense
prefix can still overestimate the final count. These measurements cover
allocator requests and live storage only.

### Compatibility and verification

On macOS arm64 with Odin `dev-2026-09:a2fb372b7`, the standard and
protocol builds each passed 1,158 compiler tests, 29 CLI tests, 17 LLVM
REPL tests and 368 memory-tracked Kvist tests. Mode-specific compiler
tests can return early. The extension verifier, cache checks, tooling
suite and an isolated installation also passed. The installation found
the library without `KVIST_ROOT`.

The [12-project comparison](../experiments/static-extensions/corpus/README.md)
also built a baseline with `-define:KVIST_CORE_COLLECTIONS=false`.
All three configurations produced identical Odin, source maps and
ownership diagnostics for the original entries. Each ran 73 tracked
tests. The pinned Brev entry still needs `core.count` in its temporary
copy after reproducing the two expected shadowing errors.

The [application checks](../experiments/static-extensions/applications/README.md)
covered Kimen and Vev. The Ro client passed 266 upstream tests and two
tracked selections per build, with byte-identical UTF-8 output. The
separate `keep` and `find` trial passed 15 upstream tests and both
selections. All application changes were confined to temporary copies.

## Collection ownership and linking

26 December 2026. The P20 follow-up used isolated copies of the same
15 applications as the [compatibility pass](#application-compatibility).
The compiler and standard library are at `3e6afb4f`. At that revision the new
collection operations still required the experimental flag. No external checkout
was edited.

### Which values survive a transformation

The [process adapter](../experiments/static-extensions/consumers/README.md#borrow-check)
allows the caller to release a temporary array of string views while
the original process still owns the text. A line returned after releasing
the process gets a KVO005 warning naming `process.stdout`. Four invalid
edits exercise direct, forwarded, eager and fused paths. Each is audited
without execution. The corresponding valid paths render a new string
and compare the results after cleanup. All six adapter tests pass.

A `keep` flag, a `find` predicate or a slice bound can inspect storage
without borrowing it for the returned text. The [analysis](../src/odin/kvist/experimental_reduction_borrows.odin)
uses the returned item and the iterator field that supplies it. It
requires visible cleanup. It cannot yet establish the owner for arbitrary
callbacks, `mapcat` or a view nested inside a returned record.

### Native returns and cleanup

An early return of borrowed text followed by a clone on the fallthrough
path previously let the caller delete borrowed storage. Kvist now checks
the earlier returns before relying on a tail allocation. Deep branches
can use an already established result contract. A separate fix covers
a local destructured from `strings.clone` and stored directly in one
field of a returned record. The [regressions](../tests/compiler_result_provenance_test.odin)
include mutation, duplicate storage and aliases.

| Application | Prior warnings | Current warnings | Observations |
|---|---:|---:|---|
| Vev CLI | 674 | 636 | 41 fewer KVO008 and three newly visible transfers in the serializer |
| Brev | 452 | 300 | An immediate replacement through a pointer can leave the caller responsible for the new field |
| [Twelve-project check](../experiments/static-extensions/corpus/README.md#ownership-of-returned-strings), including Brev | 686 | 479 | The remaining 55 fewer reports are across four radar applications |

Vev still reports 454 KVO008. Mixed ownership needs an explicit choice
where the compiler cannot prove a uniform result. Brev still requires
the temporary `core.count` qualification explained in the original pass.

### Code size and allocation

[Ro](../experiments/static-extensions/ro/README.md#generated-and-linked-size)
showed a difference between single-file and split output. Single-file
compilation used to include every procedure in the collection libraries.
The compiler now follows references after emitting specializations and
adjusts source maps for omitted declarations. The client trial adds
2,265 bytes of Odin, down from 63,105. Only the work-list change reaches
the generated client source. A standalone program that actually calls
all three changed operations adds 4,318 bytes of Odin, down from 66,299.
Its additional machine code remains 2,304 bytes.

The [paired allocation check](../experiments/static-extensions/applications/README.md#allocation-measurements)
shows why capacity choices depend on the workload. Ro's dense selection
uses one allocation for 1,024 results. When only 128 entries pass,
reserving the full input uses eight times the peak bytes of the loop.
In Vev the [mapped serializer](../experiments/static-extensions/applications/README.md#serializing-nested-values)
eliminates all three repeated transfers and cuts peak tracked storage
from 135,170 to 20,480 bytes for a vector of 1,024 small integers.

### Incremental builds

The [Ro replay](../experiments/static-extensions/ro/README.md#replaying-entry-edits)
uses real entry changes against fixed dependencies. Median time for
the body edit fell from 2.70 to 1.26 seconds. Two changes to the import
list triggered fresh resolution. A same-size edit of embedded content
with its timestamp restored still forced a new expansion. All source
maps, diagnostics and Odin files matched clean builds at each step.

### P20 verification

Both compiler modes passed 1,149 compiler tests, 29 CLI tests and
330 tests from twelve memory-tracked package suites apiece. All 17 LLVM
REPL tests, the static extension verifier and tooling checks passed.
The macro, frontend and import symlink cache checks passed in both modes.

The [Ro verifier](../experiments/static-extensions/ro/README.md) linked
the client and ran 266 upstream tests per mode without launching Ro.
The temporary collection trial repeated the 15 relevant upstream tests
and two tracked selection tests. Both modes passed Kimen's five CLI
cases, Vev's SQLite workflow and twelve upstream tests, the twelve-project
check with 73 tests and the four-library check with 21 upstream tests.
The experimental Vev serializer passed the same two new tests before
and after the rewrite. The external checks are optional and require
the local Git snapshots documented in each verifier.

## Application compatibility

26 December 2026. The compatibility pass uses pinned local Git objects
and isolated working directories. None of the external projects needs
a library migration to opt into the test. No external checkout was edited.
The three harnesses are optional. The compiler regression tests use
small examples that require none of these projects.

| Check | What ran | Result |
|---|---|---|
| [Ro](../experiments/static-extensions/ro/README.md) | Complete native client, 36 upstream suites, UTF-8 embedding | Both modes linked the same generated source, passed 266 upstream tests each and reproduced both embedded documents byte for byte. No client was launched. |
| [Kimen](../experiments/static-extensions/applications/README.md#kimen) | CLI lint with valid, invalid and duplicate mappings | Both modes and a captured `find` predicate passed the same five cases. |
| [Vev](../experiments/static-extensions/applications/README.md#vev) | SQLite transaction, Datalog query, pull and info, 12 upstream tests per mode | Both clients reopened the private database. Two additional tracked tests exercise `keep-indexed`, `reduce`, `map` and `find`. |
| [Twelve projects](../experiments/static-extensions/corpus/README.md) | 150 generated or copied Odin files plus source maps and diagnostics | Both modes agreed byte for byte. 73 tracked tests passed per mode. Brev needed a qualified core call for the native check. |

The Ro experiment replaces a filtering loop with one invocation of
`keep` and two lookup loops with `find`. The same two tracked tests run
on the original code and the trial. The trial also passes the original
15 selection and health tests. Generated Odin grows by 63,105 bytes.
Both modes of the original client and the trial report two overwrites
in an upstream CRM helper. Those warnings remain actionable in Ro.

### Compiler changes from the applications

- **Brev** exposed a field tag being read as part of an Odin type.
  The [import reader](../src/odin/kvist/emit_calls.odin) now tokenizes
  the declaration. A separate issue let a conditional native `append`
  release a string still held by the destination array. The transfer now
  disarms cleanup at argument evaluation on the path that appends.
  In two functions a local integer called `count` also shadows the
  function. Both modes preserve lexical precedence. The verifier first
  checks both original errors, then qualifies the call in its temporary
  copy. All nine people-index tests pass there.
- **Varemerkeradar** exchanges two work buffers between iterations.
  The [exchange proof](../tests/compiler_deferred_exchange_test.odin)
  accepts a complete swap of two deferred native slices in one scope or
  two separate views of those owners. Partial exchanges, mixed owners
  and aliases, and intervening calls stay outside the proof. A separate
  [text proof](../tests/compiler_result_dependencies_test.odin) distinguishes
  a copy or static string from a view of a deferred input. A mixture of
  copies and literals still needs an explicit cleanup decision.
- **Vev** repeatedly destroys a record's fields and assigns a new record.
  The value analysis now marks replacement fields live independently of
  the cleanup contract. Moving a tracked source still propagates its
  actual field state. Returning a whole local buffer in a record can
  transfer the buffer. The [view tests](../tests/compiler_borrowed_views_test.odin)
  retain warnings for unsafe partial or explicitly deferred views.
  Vev's CLI audit falls from 1,104 warnings to 674. Of those, 495 are
  KVO008. The [measurements](../experiments/static-extensions/applications/README.md#frontend-cost)
  also cover the time required for this analysis.
- **Iterator adapters** can carry several references. The
  [borrow check](../experiments/static-extensions/consumers/README.md#borrow-check)
  follows the field supplying an item through positional forwarding
  procedures. Tests cover a length derived from a different field,
  reordered arguments and named cursor construction.

### Verification of the compatibility pass

Revision `477235d7` passed 1,136 compiler tests, 29 CLI tests and 318
memory-tracked package tests in each mode. The earlier four-library
check passed 21 upstream tests per mode and five adapter tests. The
full static extension verifier, both macro cache checks, tooling
integration and all 17 LLVM REPL tests passed. The external application
checks above cover different workloads. Their test counts are reported
separately to avoid counting reruns as independent coverage.

## Static collections in existing applications

26 December 2026. The [external trial](../experiments/static-extensions/consumers/README.md)
adds a line iterator to an unmodified process library. A generic report
stops at the first failing line, on a slice or on captured stdout. The
generated Odin contains one concrete procedure for each receiver. Only the
entry package needs the adapter import. Removing the import or registration
fails even after a successful cached build.

The four pinned libraries passed 21 upstream tests in each compiler mode.
Five experimental tests additionally cover process output and rendering
owned HTML. The HTML tests still report six KVO008 warnings and the
adapter reports two. The check reads local Git objects. The pinned HTML
revision includes the empty-string constructor fix.

### What the ownership audit can prove

* The [text analysis](../src/odin/kvist/emit_result_text.odin) follows
  named results separately, including destructuring and recursive calls.
  Static strings are safe. For a text view, the returned record must
  also carry the Data value backing that view. Computed native text,
  a different owner or an unknown return path prevents the proof.
  See the [positive and negative cases](../tests/compiler_result_dependencies_test.odin).
  Ledger went from eight KVO008 diagnostics to zero and Dispatch from
  nine to zero. The checks compare cached and freshly generated programs.
* Returning the first matching line after deferring cleanup of stdout
  now produces KVO005 naming `process.stdout`. Returning the rendered
  HTML succeeds. The [borrow check](../tests/compiler_reduction_borrows_test.odin)
  follows one cursor reference, an inline reducer and at most one
  forwarding function. Absence of a warning on a more complex adapter
  does not establish safety.
* A generic function returning a new buffer can receive automatic cleanup
  when the concrete call proves ownership on all paths. A conditional
  return of the caller's buffer still produces KVO008.

### Selection and ownership

The experimental core adds `remove`, `keep`, `keep-indexed`, `not-any?`
and `not-every?`. The [contracts](packages.md#selecting-successful-results)
distinguish the flag returned by a native callback from a nil result on
sequential Data. Overloaded callbacks select the return type from the
actual receiver. [Tracked examples](../experiments/static-extensions/stdlib/implicit/managed/main.kvist)
include closures, empty collections, false values, grouped Data arrays
and chains that outlive a temporary input. Fixed array initializers and
copies into native result buffers preserve references to Data items.

The default and experimental compilers both support
[`keep-indexed` in transforms](transforms.md#steps). A four-item
`transduce` with a `keep` callback returning a fresh one-element Data
vector used to leak eight allocations, 608 bytes on the test machine.
Cleanup now runs for each callback result, including rejected items
and the last item before an early exit. The
[regression tests](../examples/coverage/packages/transform-exit-tests.kvist)
check that the collected items remain readable after that cleanup.

See the [paired builds](../experiments/static-extensions/core-discovery.md#private-package-edits)
for the effect of editing a private helper in each application.

### Verification of the collection changes

On macOS arm64 with Odin `dev-2026-09:a2fb372b7`, compiler and library
revision `c94bc9fa` passed 1,126 compiler tests, 29 CLI tests and 316
memory-tracked tests across ten packages in each mode. Six conservative
KVO008 warnings remain in the transfer fixture. Macro cache checks
passed in both modes. The full static extension verifier, tooling
integration and 17 LLVM REPL tests passed. The expanded overload
and private-edit checks also passed separately.

The `Data transforms match sequence model` property passed 250 generated
cases with seed `26122026` and no discards. It exercises the shared Data
helpers. The direct compiler and package tests cover the fused steps.

## Applications with adapters

26 December 2026. [Dispatch](../experiments/static-extensions/dispatch/README.md)
reads an immutable manifest, scans a circular conveyor once and writes
a new manifest for the next van. The [belt](../experiments/static-extensions/dispatch/belt/belt.kvist)
implements `Counted`, `Indexed` and `Reducible`. The [planner](../experiments/static-extensions/dispatch/plan/plan.kvist)
defines one `load!` over `$C`. It skips parcels that do not fit and
returns `(reduced 0)` as soon as the van is full.

The [tests](../experiments/static-extensions/dispatch/tests/main.kvist)
compare the belt and a native slice against a direct scan at each of
five starting positions and sixteen capacities. The verifier inspects
both concrete Odin procedures, runs three successive trips and checks
invalid input. Removing the direct adapter import from the entry package
reports the missing operation, receiver, protocol and registration file.
Importing the planner alone still leaves the adapter inactive.

[Paired measurements](../experiments/static-extensions/core-discovery.md#applications-with-adapters)
cover this application and Ledger. Foreign procedure lookup now scans
each required Odin file once per compilation and qualifies types for the
calling import. Edits in a later compilation see fresh signatures.

### Collection names after expansion

The compiler can now resolve a [computed operation name](macros.md#constructing-a-collection-call)
in the calling package. Lexical bindings and explicit referrals have the
same priority as in an ordinary call. A missing library triggers one
resolution retry with the original symbol counter. The static dependency
probe conservatively includes the library for user macro definitions.
This can invalidate an otherwise reusable graph. Interactive contexts
with user macros may load the library before the first generated call.
The bootstrap packages continue to work independently.

[Cache regressions](../experiments/static-extensions/verify_native.py)
compare generated packages and source maps against clean compilation.
Changing the library alters the computed sum from 12 to 15. Restoring
it recovers 12 from cache. The tests also cover `eval`, a local `nth`,
an explicit referral, a qualified `(->> xs k.distinct)` and conditional
threading. A test position in `cond->` never acquires an extra argument.

### Ownership at call boundaries

- In both modes, `core.append` selects the native operation even when
  `append` names a Data operation or a local procedure. The transfer
  analysis distinguishes a native store from a user call.
- Ordinary callbacks borrow their inputs. Inferred literals, generic
  callback arguments and inline transforms now reject visible consumers.
  Passing an alias for a callback that deletes its input previously
  produced a bad free in a tracked run.
- [Data assertions](testing.md#assertions) accept literals on either side.
  The other argument can establish a generic `T` as Data before checking
  a literal. A map assertion used to fail with expected type `T` or leak
  184 bytes with a message. Tests cover both paths, nested vectors, sets,
  scalar lookups and short-circuiting with an addressed local.
- A Data-valued `let` initializer now keeps its own cleanup scope.
  `(cond-> xs true distinct)` previously lost the result reference
  and could release the input prematurely. Tracked tests read the input
  again after both branches and verify mutation of an outer variable.

### Application verification

The compiler and tests at `5ad493de` ran on macOS arm64 with Odin
`dev-2026-09:a2fb372b7`. Both default and experimental builds passed
1,117 compiler tests, 28 CLI tests and 313 Kvist tests in ten suites
with memory tracking and ownership auditing. The ten suites comprise
the seven CI ownership and transform suites, array helpers, package edge
cases and the assertion library. The core macro property passed 100
generated cases per mode with seed `26122026`.

The [static extension verifier](../experiments/static-extensions/verify.py),
tooling integration, macro file cache checks and 17 REPL integration
tests passed. Outside the checkout, with `KVIST_ROOT` unset, the installed
source packages and experimental CLI produced the expected dispatch
manifest and passed all six conveyor tests. Both modes also passed a
tracked example combining a referred Data `append` and native
`core.append` in the same procedure.

## Ledger application

26 December 2026. The [ledger command](../experiments/static-extensions/ledger/README.md)
exercises the collection API in an application written entirely in Kvist.
The only direct `kvist:coll` import in the application is in the package
that implements the borrowed Open view. The report's generic `ageing`
procedure compiles once for Open and once for a native dynamic array of
rows. Both specializations call a concrete reduction. The verifier inspects
both procedure signatures and checks the command's output against a fixture.

The tracked view test measured zero allocations for construction, reduction,
counting matches and finding a match together. Grouping by customer does
allocate a map and a dynamic array for each group. The oldest-invoice pass
uses a fused filter and take. Its zero-limit test records no predicate calls.
A separate local comparison with an independent calculation on 10,000 shuffled
invoices and 15,099 payments matched all 143 customer rows, 2,700 credits,
the first 12 overdue rows and the totals. The checked-in regression uses
35 smaller generated cases and a reference algorithm that rescans each
payment history and computes invoice ranks without sorting.

Two failures exposed by the command now have regressions.

* Passing `older?` to `core:slice.sort_by` used to produce
  `expected proc(order.i, j: order.E) -> bool callback`. The compiler now
  expands grouped names and binds the generic element type separately at
  each call. The [import tests](../tests/compiler_imports_test.odin) use
  the same imported procedure with a struct and an integer slice, and
  reject wrong parameter types, arity and return type.
* `(edn.try-read "18446744073709551617")` used to return the integer 1.
  Odin's conversion success flag checks syntax. The [reader](../src/kvist/edn/edn.kvist)
  now checks the signed range before narrowing. A long numeric prefix
  followed by letters can still be a symbol. The [edge tests](../examples/coverage/packages/package-edge-tests.kvist)
  cover both endpoints, signed overflow, large prefixes and error locations.

At the end of the first ledger trial, both configurations passed 1,062 compiler tests on Odin
dev-2026-09. During the first parallel run, the Odin process building
the CLI for one root-lookup test crashed in code generation. The isolated
test and a clean four-thread rerun both passed. The tracked package edge
suite passed 51 tests in each configuration. The static extension verifier
passed, including the four ledger suites and tracked file processing.

### Ledger follow-up

The application now uses all five forms that exposed problems during the
first trial.

* [Reconciliation](../experiments/static-extensions/ledger/balance/balance.kvist)
  declares `:defer` on `paid`. Its callback copies an integer from the map.
  The compiler still rejects escaping addresses and borrowed fields.
* The [decoder](../experiments/static-extensions/ledger/input/input.kvist)
  binds `customer` before validation and appends the string to an Invoice.

  ```clojure
  (let [customer (:customer bill)]
    (append invoices (Invoice (data.string customer))))
  ```

  This used to retain an extra 120-byte Data node and four bytes of text
  for Nord. The tracked reproduction now finishes with zero bytes retained.
  The compiler follows immutable lookups back to a caller-held Data argument.
  The caller must keep the original document alive through the final read.
  If a fallback or reassignment could leave the local as the only owner,
  the compiler stays conservative and can retain storage longer.
* `(for [bill i bills] ...)` reads Data items and their zero-based indices
  directly. Temporary inputs stay alive through loop exit. The existing
  `[index pattern source]` order for destructuring stays unchanged.
* The [allocation test](../experiments/static-extensions/ledger/view-tests/main.kvist)
  now uses `(t.is (= 0 allocations))` with an `i64` counter. A single numeric
  literal takes its type from the other operand.
* The [input test](../experiments/static-extensions/ledger/input-tests/main.kvist)
  writes `"A\x1bB"` directly. Kvist decodes the escape to byte 27 and
  preserves the final B. Invalid escapes now fail at the backslash.
  Regular expressions retain their pattern escapes.

### Ownership audit

A multi-result procedure that returns only built-in Data and plain scalars,
including nested structs of those types, has known cleanup for each slot.
The [result tests](../tests/compiler_result_dependencies_test.odin) check
the generated retains and releases and keep KVO008 for mixed native storage.

At this point Ledger still reported eight conservative KVO008 warnings at
`edn.try-read-file` and within the EDN reader. The native strings in
`Read-Error` and `Source-Location` can refer to managed backing storage.
The [later analysis](#static-collections-in-existing-applications) checks
the origin of each text field on all return paths.

### Follow-up verification

On Odin `dev-2026-09:a2fb372b7`, revision `be00d5ad` passed 1,077
compiler tests, 27 CLI tests and 309 memory-tracked package tests in
each configuration. The ten package suites were the [seven ownership
and transform suites](testing.md), array helpers, package edge cases
and the test library. The static extension verifier passed, including
the four ledger suites, cache edits and REPL checks.

After the final change to unary overload resolution at `70f5a0df`, 201
compiler tests for transforms, packages, resolution and imports passed
in each configuration. The program overloading `map` for `int` and `bool`
printed `3 false`. The managed, keyword and shadowing fixtures passed
with memory tracking. The ownership property suite passed 750 checks
across 15 properties with seed 20261030.

## Other behavior changes

| Area | Reproduction and result |
|---|---|
| Names | `øk` prints 3. Lookup and editor symbols show the original spelling. The transformed loop with `kvist-item` prints `42 1`. A visible `user-id` and `user_id` now produce a diagnostic identifying both bindings instead of printing `2 2`. |
| Transforms | [Runtime cases](../examples/coverage/packages/transform-exit-tests.kvist) cover `reduced` inside `mapcat`, transformed `break`, nested user loops, callback counts, pulls and disposal. `take 0` opens and closes a source without calling its next operation. The measured output allocation for 100,000 integers and `take 1` fell from 800,000 to 8 bytes on arm64. |
| Macro inputs | [One script](../scripts/test_macro_cache.sh) checks changed contents with unchanged size and timestamp, dependency selection, deletion, imported macros and a live REPL. The cache hashes the bytes read. A file-dependent REPL evaluation uses native execution. |
| Source ownership | [Range cases](../examples/coverage/packages/ownership-range-tests.kvist) previously leaked 64 bytes each with and without an alias. Automatic cleanup, explicit cleanup and a returning wrapper pass memory tracking. A source in a streaming slot still streams. |
| Assertions | Two Data operands use structural equality with or without a message. The [CLI regression](../tests/compiler_tooling_test.odin) also checks failing assertions, native failure text and single evaluation. |

## Verification

The source baseline was `0142e82e`. The integrated compiler was
`1a6e7a20`, with the extra imported-package fixture in `dab69390`.
Runs used macOS 15.5 arm64, Homebrew Odin `dev-2026-09:a2fb372b7`,
LLVM 22.1.8 and PBT `3b46533`. The Odin root was
`/opt/homebrew/Cellar/odin/2026-09/libexec/`. Each toolchain used a private
temporary directory and cache. See the [Odin trial](odin-compatibility-2026-12-25.md)
for archive revisions, build flags, warnings and promotion criteria.

| Check | Result |
|---|---|
| Baseline compiler suite, four threads | 1,027 passed in 135.0 s, including the earlier interrupted case |
| Integrated compiler suite, four threads | 1,036 passed in 135.2 s |
| CLI and mandatory LLVM REPL suites, one thread | 23 and 17 passed on Homebrew September |
| Seven tracked runtime suites | 235 passed per toolchain on August, September and December. Zero leaks or bad frees reported |
| Macro cache regression | Passed on all three toolchains |
| Property tests, seed 20261030 | 24,000 checks across 24 properties, plus 750 checks across 15 compiler ownership properties |
| Reference tools | 17 Python and 6 Emacs tests passed |
| Eval and REPL | Both returned 6 for the sum of the two counts. The workflow transcript matched native results in all four modes |

Run the [verification commands](implementation-plan.md#verification-and-release)
with the [seven runtime suites](testing.md) and `./scripts/test_macro_cache.sh`.
Build `./kvist` after `odin test src/cli/kvist`, or give the test binary a
different output path. The first combined cache check found the executable
missing after that test command and passed after rebuilding. One development
Odin build exited with signal 11 and succeeded on retry. The property run
preceded the final local-shadowing guard. The compiler suite, ownership
properties and tracked calls were checked again with that guard. Timings
from concurrent jobs are unsuitable for a speed comparison.

## Remaining limits

- Entry packages can now use `(def map (overload ...))`, including unary
  overloads that share their spelling with a transform. A local named
  `dynamic` still reaches Odin unchanged. The indexed-item
  test uses `buffer` to avoid the resulting syntax error.
  General public name escaping and all generated temporaries remain open.
  The new collision check covers parameters and simple locals, with
  destructuring and cross-package ABI collisions still to cover.
- Graph-wide macro inputs can invalidate unrelated package artifacts.
  A symlinked entry bypasses graph reuse. A separate fresh-build package
  grouping error can still produce an invalid dotted Odin package name for
  a symlinked entry. Use the actual source path for now.
- Keep the August CI pin while testing December with compatible LLVM.
  Neither official macOS archive supplied both required LLVM symbols.
  The full cross-platform and external consumer release matrix remains open.
