# Data boundary follow-up, 2026-10-29

This continues the [October 21 measurements](data-consumer-benchmark-2026-10-21.md).
The goals are to remove measured native allocation growth, resolve the macro
failure with ordinary worker stacks, and exercise strict decoding on a real
Vev return-map boundary. Changes are local to Kvist and its sibling Vev repo.

The subsequent [public-client acceptance](data-client-acceptance-2026-10-29.md)
resolves the decoder compile blocker, fixes native return/ABI ownership, and
records broader Vev checks that remain red.

## Sources and method

- Kvist: `bb423fe7` plus `bc63198a` (macro stack) and `026fa265`
  (native result ownership and decode support aliases). The consumer fixture
  and this report are committed together after those changes.
- Vev: `953d87cb`, based on `1020a8ae10608dbb06c8053b69bd17eb4aff5bbb`.
- kvist-html remains `3cb05c4b8b675dad5e13724666c980edbc3ccf41`.
- Apple M1 Pro, macOS 15.5 arm64; Odin `dev-2026-09:a2fb372b7`.
- The original eight workloads, setup, assertions and native `-o:speed`
  allocation harness are unchanged. The additional `typed-contact` check is
  separate. The existing temporary HTML constructor normalization still applies.
- Heap tracking starts before setup. Allocation counts/bytes exclude setup;
  live bytes include it. Teardown closes the snapshot and connection. Read-only
  repeat checks use one seeded snapshot and fresh processes for each batch.
  Heap and temporary allocator counts remain separate.
- One fresh sample per original workload verifies allocation totals. Earlier
  seven-sample timings remain historical evidence; this follow-up makes no
  application throughput comparison. Allocation-mode elapsed times are not
  throughput measurements.

## Root causes and changes

### Macro evaluation stack

A four-worker run of the 86 macro tests with AddressSanitizer reproduced an
actual stack overflow in `macro_eval_expr`, through recursive user-macro calls
and `macro_eval_sequence`. The earlier fault in a reader on another worker
was not sufficient to identify the cause; the sanitizer reproduction is.

The large evaluator held unrelated builtin locals in every recursive frame,
including unoptimized/debug builds. Builtin bodies now live in five operation
families, with a small dispatcher in `macro_eval_expr`. Evaluation order,
cleanup, diagnostics and the existing depth limit of 160 remain the same.
All 86 macro tests pass under AddressSanitizer at the ordinary 8,176 KiB stack,
and a full four-worker compiler run passes without a stack override.

### Native text copied into Data

The minimal reproduction was:

```clojure
(let [key (data.from-keyword
            (strings.concatenate ([]string [":" "field"])))]
  (data.keyword key))
```

Expected: Data owns its copied text; the temporary native text is deleted.
Before the fix, the tracked test leaked six bytes. Known unconditional native
text allocations now participate in the existing nested-temporary emitter.
`strings.concatenate` is recognized as an allocation, including through local
wrappers. Conditional `strings.replace` results are excluded because they may
borrow the input. Runtime/compiler regressions cover both bound expressions
and returned `cond` branches. No raw Odin workaround is used.

Interop contract matching also normalizes hyphenated import aliases before
matching Odin names. A negative runtime regression keeps a conditional
`strings.replace` result borrowed through such an alias.

### Named native collection results

Native maps and dynamic arrays allocated with `make` now preserve their
separate result lifecycle through named tuple returns and aggregate fields.
A minimal aggregate containing a returned map and array previously retained
448 bytes in two allocations. In Vev, lost cleanup of scratch DB index/schema
fields accounted for 6,144 bytes of the fixed teardown remainder.

The proof is conservative: direct bindings only, no explicit cleanup,
reassignment, transfer, capture or unknown pointer mutation between allocation
and return. Appending to the owned array remains supported. Tracking tests
cover separate owned fields, a borrowed sibling, reassignment to borrowed
storage, and replacement through a pointer helper. The latter two cases must
not acquire automatic ownership of the borrowed result.

### Source query result ownership

Vev previously selected shallow result cleanup from query syntax alone. That
was wrong for source-backed execution: a simple query can still allocate its
own projected strings. The query wrapper now uses the same resident-route
predicate as execution. Only eligible resident queries with a shallow-safe
shape borrow scalar cells; source scans, filtered sources and typed
projections own their results. The explicitly owned variant clones resident
borrowed cells and takes source-owned cells directly.

Focused tracking tests cover shared, SQLite-shaped and filtered source
results, plus resident borrowed literals, so both leaks and deleting borrowed
text are observable. The consumer benchmarks exercise the real shared source
query paths as well.

### Nested pull patterns

`edn-pull-specs` copied an outer native list into a spec and abandoned the
original buffer. Its child buffers transfer through the shallow copy.
The temporary outer list is now deleted after copying. Nested failures also
release partially constructed children before returning the outer error.
Tests cover nested successful patterns and a failure after a valid nested
child has already been constructed.

### Shared transaction reports

The shared-store adapter cloned report payloads and abandoned the originals.
Shared reports now consistently own independent datoms and metadata; their
cleanup helper releases those payloads. The store adapter transfers those
fields into its returned report, together with the retained snapshots, so
there is one cleanup owner. This also avoids the adapter's redundant clones.
The source-append `:db/txInstant` metadata key now has owned storage.

Native `Tx-Report` cleanup previously freed only its datom buffer, leaving
owned datom strings/values behind. Cleanup now follows the owned payload
contract. Listener clones and direct/reset/with report producers create
independent payloads, preventing report cleanup from invalidating a live DB
or borrowed input. Tests exercise all four producer paths.

## Allocation results

All sizes are bytes. The original eight workloads finish with zero live heap
bytes after teardown. The [allocation TSV](data-boundary-allocations-2026-10-29.tsv)
records the fresh samples and repeated read-only checks.

| Phase | Allocations/operation, before → after | Allocated bytes, before → after | Live after teardown, before → after |
| --- | ---: | ---: | ---: |
| Transaction, two contacts | 281 → 263 | 37,842 → 36,408 | 9,486 → 0 |
| EDN parse/write | 69 → 69 | 6,974 → 6,974 | 0 → 0 |
| Relation query | 104 → 104 | 23,044 → 23,044 | 9,510 → 0 |
| Map query | 482 → 482 | 62,286 → 62,286 | 9,529 → 0 |
| Nested pull | 218 → 218 | 20,458 → 20,458 | 11,406 → 0 |
| HTML, 32 contacts | 593 → 593 | 56,056 → 56,056 | 0 → 0 |
| HTML, 256 contacts | 4,628 → 4,628 | 447,158 → 447,158 | 0 → 0 |
| Template | 10 → 10 | 522 → 522 | 0 → 0 |

Query, map query and pull each return to the same 19,699-byte live setup
baseline after 1, 10 and 100 operations. Previously they added 24, 43 and
1,920 bytes per operation, on top of the common 9,486-byte teardown remainder.
The remainder disappeared in stages: shared report ownership removed 3,229
bytes; named native result cleanup removed 6,144; native report datom payload
cleanup removed the final 113. These are attribution observations from this
fixture, not general constants for Vev databases.

Transaction allocation counts improve because the shared adapter now transfers
already owned report fields. Direct/listener report producers must deep-copy
borrowed payloads to uphold independent lifetimes; that cost depends on those
paths' inputs. The macro refactor adds no runtime collection machinery.

## Typed consumer boundary

The `typed-contact` consumer check queries Vev for return maps and immediately
uses `data.decode-strict Contact-Summary` to construct native contacts. It also
checks a misspelled field through `validate-strict` and requires the full path
`[:contacts 0 :compnay]`. This example uses the actual Vev API without changing
the generic Datalog API's schema contract. It is separate from the original
eight timing phases so their workloads remain comparable.

Native heap tracking also checks this added phase at 1, 10 and 100 repetitions:
each batch returns to the 19,699-byte setup baseline and zero after teardown.
This includes both successful decoded contacts and the intentional unknown-key
validation failure.

The fixture exposed another compiler defect: nested packages can first import
`kvist:data` as `kdata`, while generated decoding support assumed `data`.
Support aliases now identify the canonical Data source declaration by origin;
a compiler regression uses the alternate import spelling.

## Validation and limits

- 1,021 compiler tests pass with four workers and the ordinary stack size.
- All 86 macro tests pass under AddressSanitizer with four workers and the
  ordinary stack size, including the recursion-limit case.
- 24 properties pass 24,000 generated checks.
- 258 runtime ownership/boundary tests pass with memory tracking and ownership
  audit: 82 transfer, 20 edge, 40 matrix, 67 Data API and 49 package cases.
- Ten targeted Vev ownership tests pass with memory tracking. The 93 existing
  Vev index/storage functional tests also pass.
- All nine consumer checks pass normally and under AddressSanitizer
  (`-sanitize:address -debug -o:none`, `ASAN_OPTIONS=detect_leaks=0`). Native
  allocation tracking above independently checks unreleased heap allocations.

Ownership diagnostics remain unresolved. The follow-up benchmark compile
reports 113 warnings versus 74 in the previous report. More fields now have
known owned lifecycles, exposing additional transfers and cleanup obligations;
passing these workloads does not establish that those warnings are harmless.
SQLite paths, pointer mutation and shared snapshot/report transfers still need
targeted analysis rather than blanket suppression.

Two new Vev report tests exposed incomplete ownership inference when a native
buffer reaches a partially owned DB through conditional helper calls. Without
an explicit handoff, the local buffer is deleted before the returned DB's
cleanup deletes it again. The narrow workaround in `with-datoms` and
`transact-datoms` clears the moved descriptor with
`(set! out (make [dynamic]Datom))` once the DB adopts it. This uses ordinary
Kvist and allocates no buffer. General inference across borrowing/consuming
native parameters remains open; it is not solved by this follow-up.

A broader public Vev client test initially failed at native compilation in
`clients/kvist/vev.kvist:900`: the nested `report-tx` condition references local
`report-ok`, but generated Odin reports `Undeclared name: report_ok`. The
same source fails with both the pre-follow-up compiler and the compiler used
here. The reproduction is:

```sh
kvist test ../vev/src/vev_tests/kvist_report_value_boundary_test.kvist --track-memory
```

No source workaround was added for that issue; Kvist `84a70e47` subsequently
fixed it. The whole Vev release gate remains red; see the acceptance report
above. The [Vev follow-up](../../vev/docs/data-boundary-cleanup-2026-10-29.md)
records its source changes and these validation limits.

## Reproduction and next work

```sh
odin test tests -define:ODIN_TEST_THREADS=4
scripts/profile_data_consumers.sh > /tmp/data-operations.tsv
KVIST_CONSUMER_BENCH_OUT=/tmp/data-consumers \
  scripts/bench_data_consumers.sh 1 > /tmp/data-samples.tsv
/tmp/data-consumers query allocations 100 0
/tmp/data-consumers map-query allocations 100 0
/tmp/data-consumers pull allocations 100 0
/tmp/data-consumers typed-contact allocations 1 0
kvist test ../vev/src/vev_tests/managed_ownership_test.kvist --track-memory
```

Reduce the public-client condition emission failure to a compiler regression,
then rerun the broader public boundary and Vev memory gates. Model conditional
native DB adoption and pointer mutation precisely before reducing the warning
groups. Keep arena parsing, hash caching and persistent collections deferred:
these measurements support cleanup and typed boundaries, without showing a
need for a more complex collection representation.
