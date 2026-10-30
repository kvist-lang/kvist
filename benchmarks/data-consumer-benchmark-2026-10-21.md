# Data consumers: timing, allocations and ownership follow-up

Measurements: 2026-10-21; report finalized 2026-10-28. Question: what do the real Vev/EDN-Datalog and Hiccup/HTML
flows cost, and which remaining ownership diagnostics deserve action?

This follows [the operation profile](data-consumer-profile-2026-10-20.md).
The inputs exercise actual consumer APIs but come from examples; their sizes
and operation frequencies are not a production traffic distribution.

Historical baseline: the [October 29 follow-up](data-boundary-followup-2026-10-29.md)
fixes the measured native allocation growth and fixed teardown remainder,
resolves the macro stack overflow, and adds a strict typed consumer check.
The observations below describe the earlier revisions.

## Sources and method

- Kvist base: `742f15846f40045477446e60a290c6b2c967125e`; implementation
  `bc702913`, property coverage `df0fb0a7`, on
  `agent/data-boundaries-20261021`.
- Vev: `1020a8ae10608dbb06c8053b69bd17eb4aff5bbb`.
- kvist-html: `3cb05c4b8b675dad5e13724666c980edbc3ccf41`.
- Apple M1 Pro, macOS 15.5 arm64; Odin `dev-2026-09:a2fb372b7`; native `-o:speed`.
- `benchmarks/data_consumers.kvist` supplies all eight workloads and result
  checks. HTML's three obsolete empty constructors are normalized only in a
  temporary copy. Neither consumer repository was edited.
- Timing and allocation samples are separate processes. Setup, seeding and
  teardown stay outside the timer; per-operation input construction and result
  assertions stay inside. Transactions are single cold operations; other
  phases use batches of 1,000 operations with no separate warmup.
- Heap and temporary allocation samples track one operation. Heap tracking
  begins before setup, so closing the snapshot/connection can be measured
  against the same allocator. Counts/bytes exclude setup; live baselines and
  peaks include it. Allocation-mode timing is not used as throughput evidence.
- There is no valid whole-application speed comparison against the old
  compiler: some query/pull paths previously failed. These measurements
  establish a reproducible current baseline, not a measured speedup.

## Timing baseline

Seven samples per phase; microseconds per operation. Each batched sample is
the elapsed batch time divided by 1,000. Ranges show sample variation, not
confidence intervals. The cold transaction has substantial first-sample
variation; the full range is retained.

| Phase | Median µs | Min–max µs |
| --- | ---: | ---: |
| Transaction, two contacts | 61.042 | 59.333–757.750 |
| EDN parse and write | 3.770 | 3.633–3.808 |
| Relation query | 8.878 | 8.667–11.940 |
| Map query | 32.904 | 32.576–34.588 |
| Nested pull | 11.939 | 11.689–12.019 |
| HTML, 32 contacts | 43.155 | 42.024–45.588 |
| HTML, 256 contacts | 346.963 | 344.019–360.896 |
| Template | 0.570 | 0.567–0.580 |

The [sample TSV](data-consumer-samples-2026-10-21.tsv) contains all 112
timing/allocation samples. Zero allocation columns in timing rows mean
tracking was disabled for those samples; allocation rows provide the counts.

## Allocation results

Counts/bytes are per operation and stable across the repeated samples. Heap
peak is absolute live bytes, including setup. All sizes below are bytes.

| Phase | Heap allocations | Heap bytes allocated | Live setup | Peak | Live after operation | Live after teardown | Temporary allocations / bytes |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Transaction, two contacts | 281 | 37,842 | 22,196 | 41,342 | 22,521 | 9,486 | 105 / 3,002 |
| EDN parse and write | 69 | 6,974 | 0 | 4,590 | 0 | 0 | 0 / 0 |
| Relation query | 104 | 23,044 | 29,185 | 40,889 | 29,209 | 9,510 | 4 / 72 |
| Map query | 482 | 62,286 | 29,185 | 47,080 | 29,228 | 9,529 | 8 / 160 |
| Nested pull | 218 | 20,458 | 29,185 | 39,051 | 31,105 | 11,406 | 0 / 0 |
| HTML, 32 contacts | 593 | 56,056 | 0 | 49,064 | 0 | 0 | 0 / 0 |
| HTML, 256 contacts | 4,628 | 447,158 | 0 | 390,496 | 0 | 0 | 0 / 0 |
| Template | 10 | 522 | 0 | 472 | 0 | 0 | 0 / 0 |

The heap remaining after Vev teardown is not explained by Data-node counts.
Allocation-site grouping finds a common 9,486-byte remainder: 4,864 bytes from
schema-cache construction, 1,280 from entity-index construction, 2,856 across
transaction/source-report allocations, 350 in owned strings, 112 in transaction
metadata and 24 in a temp-ID clone. These sites identify allocations, not the
place where cleanup responsibility was lost; the fixed remainder still needs
an ownership audit of connection/snapshot/report teardown.

Repeated read-only operations establish additional growth, rather than a
one-time setup cache:

| Phase | Live after teardown, 1 operation | 10 operations | 100 operations | Growth per operation |
| --- | ---: | ---: | ---: | ---: |
| Relation query | 9,510 | 9,726 | 11,886 | 24 |
| Map query | 9,529 | 9,916 | 13,786 | 43 |
| Nested pull | 11,406 | 28,686 | 201,486 | 1,920 |

The extra relation-query bytes are two `string-owned` allocations; the map
query adds owned strings and two allocations in `query-result-map-key-data`.
The pull increment is one allocation in recursive `edn-pull-specs`.
In `edn_text.kvist:925`, `nested` is passed as a slice to
`pull-spec-with-pattern`; cleanup of its native buffer needs particular
attention. These are repeatable unreleased allocations in this compiler and
consumer combination. Determining whether to repair source ownership or
compiler cleanup inference requires small regressions for the specific paths.
The consumer repositories remain unchanged by this investigation.

## Ownership findings

Native struct construction previously marked a direct argument transferred
before evaluating later fields that read it. The compiler now orders these
root argument stores after field evaluation. Nested consuming calls retain
source order and continue to diagnose an actual later use after consumption.
Focused positive and negative regressions cover both cases.

The reader's multi-result false dependency on a deferred byte buffer is fixed.
The query follows result constructors, local aliases and named calls;
independently owned Data is distinguished from native strings borrowing an
input. Owning one field of a struct does not prove that its other fields are
independent. Unknown calls, analysis bounds and native containers with borrowed
elements retain conservative handling. Runtime checks read values and both
duplicate-key locations after source-buffer cleanup.

The same operation-profile command reports 74 Vev warnings, down from 107:
use-after-transfer 88 → 55, overwrite-before-cleanup 16 → 16, unreleased local
3 → 3. The constructor ordering fix removes 33 use-after-transfer warnings;
it does not suppress other warning classes.

| Source file | Remaining warnings |
| --- | ---: |
| `query_resident_fast_paths.kvist` | 18 |
| `query_input.kvist` | 15 |
| `pull.kvist` | 8 |
| `shared_index_log.kvist` | 8 |
| `query_dispatch.kvist` | 7 |
| `query_relation.kvist` | 6 |
| `transaction_validate.kvist` | 5 |
| `query_source_stream.kvist` | 2 |
| `storage_sqlite_db_snapshot.kvist` | 2 |
| `index_storage.kvist`, `storage_sqlite_index_cursor.kvist`, `transaction.kvist` | 1 each |

Remaining Vev diagnostics require individual ownership decisions:

| Location | Evidence and next action |
| --- | --- |
| `query_resident_fast_paths.kvist:722–771` | Returning a result after pointer helpers reset/append its fields produces 18 warnings. Model the helpers' field replacement rather than assuming their input is consumed. |
| `query_input.kvist:459`, `query_relation.kvist:564` | Failure cleanup after repeated `relation-column-add!` calls produces 12 field warnings. Audit the helper's conditional result and mutation contract. |
| `query_input.kvist:268,385–413` | One unreleased loop-local binding and eight initially empty buffer replacements need separate path checks. |
| `transaction.kvist:25` | `attrs` enters `Tuple-Schema`; a later failure path deletes it. Clarify the cleanup owner before changing the diagnostic. |
| `query_dispatch.kvist:444` and nearby cleanup | `build-db` stores its `datoms` argument. The sampled empty array has no backing allocation, but deleting a transferred nonempty array would be unsafe. Track the empty value precisely or simplify the source cleanup. |
| `pull.kvist:225` and related assignments | An initially empty dynamic array is replaced. The analyzer does not prove absence of backing storage; audit each branch before treating overwrite warnings as harmless. |
| `storage_sqlite_db_snapshot.kvist:224` and nearby | Ownership changes through string-array cleanup helpers and alternative snapshot paths. The in-memory workload does not exercise SQLite, so runtime results cannot clear these warnings. |
| `shared_index_log.kvist:66` and related paths | Helpers replace owned fields and generations. Model or simplify the handoff before suppressing later-use warnings. |
| `transaction_validate.kvist:178` | Connection state and returned report share a transition. The sample does not cover this reset path; establish which snapshot/report owns each reference. |

These are investigation findings, not a claim that all remaining warnings are
false positives. Consumer source changes are a separate follow-up.

## Concrete language friction

- Qualified generic type members: substituting `$T` also rewrote the `T` in
  `^otesting.T` to the concrete type (for example `^otesting.Data`). Generic
  substitution now respects the member boundary; a compiler regression covers
  the minimal generic call with a concrete testing pointer and Data argument.
- The test helper's value-reporting `(t.is (= actual expected))` path requires
  native comparability and does not accept Data. Runtime tests use
  `(t.is (data.equal? actual expected))`; improving the assertion macro's
  structural equality reporting remains useful library work.
- Allocator context assignments inside a `when` block do not persist outside
  that block. The harness assigns both context allocators in the measurement
  scope and asserts a positive allocation count. This caught and prevented
  publication of spurious zero-allocation measurements.

## Verification and remaining macro failure

- 1,020 compiler tests pass with four workers and `ulimit -s 65520`.
- 24 properties pass 24,000 generated checks.
- 251 runtime boundary/ownership cases pass with memory tracking and ownership
  audit: 78 transfer, 20 edge, 40 matrix, 67 Data API and 46 package cases.
- All eight consumer phases pass normally and with AddressSanitizer
  (`-sanitize:address -debug -o:none`, `ASAN_OPTIONS=detect_leaks=0`). This checks
  invalid accesses/frees; the native heap measurements above separately reveal
  unreleased allocations.
- Shell syntax, Python compilation and `git diff --check` pass.

The default-stack compiler run is **not green**: 1,019 of 1,020 tests pass,
with a segmentation fault attributed to
`macroexpand_doto_threads_target_through_setup_calls`. That test passes alone.
A separate 86-test macro group also crashes at the default 8,176 KiB stack.
LLDB stopped in `parse_container` on one worker while another was deeply
recursive in `macro_eval_expr`/`macro_eval_sequence`. This is evidence of a
parallel-run failure sensitive to stack size; it does not establish the exact
cause. Larger stack is a tested workaround, not a root-cause fix.
The isolated recursion-limit test passes. The macro subsystem still needs a
reduced concurrent reproducer and stack/memory analysis before claiming that
its nesting limit is safe under ordinary worker stacks.

```sh
# Observed full-suite failure with the default stack:
odin test tests -define:ODIN_TEST_THREADS=4

# Verified full-suite workaround:
(ulimit -s 65520; odin test tests -define:ODIN_TEST_THREADS=4)
```

## Reproduction

```sh
scripts/profile_data_consumers.sh > /tmp/data-operations.tsv
KVIST_CONSUMER_BENCH_OUT=/tmp/data-consumer-bench \
  scripts/bench_data_consumers.sh 7 > /tmp/data-bench.tsv
/tmp/data-consumer-bench pull sites 1 0
```

See [the benchmark guide](README.md#data-consumers-vev-edn-datalog-and-html)
for source/compiler overrides and exporting generated Odin for sanitizer runs.

## Next decisions

1. Reproduce and repair the per-query and per-pull native allocation growth,
   then audit the fixed connection/report remainder. Use both tracked native
   allocations and Data-node balance as acceptance criteria.
2. Resolve the concurrent macro failure at the default stack, then reduce the
   remaining warning groups through precise pointer-mutation and
   empty-buffer modeling, with negative ownership regressions.
3. Apply strict decoding to an actual message/configuration boundary. Numeric
   range validation, accumulated errors and tagged-union schemas remain future
   additions, not promises of the current API.
4. Keep arena parsing, hash caching and persistent collections deferred until
   representative workloads justify their added ownership/retention costs.
   The measured example maps remain below the ordered-index threshold.
