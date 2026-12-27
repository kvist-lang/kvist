# Benchmarks

The benchmark scripts compare equivalent Kvist and Odin workloads. Treat their
timings as local diagnostics rather than general performance claims: use the
same machine and build configuration when comparing revisions.

## Coding tasks

The [agent change fixtures](agent_changes/README.md) check small edits
to native programs and a generated encoder. They record source counts
separately from the cost of a full coding session.

## REPL Workflow

The maintained workflow checks that the normal REPL produces the same visible
results as forced native execution, then reports per-submission and whole-session
times:

```sh
./scripts/repl_workflow_report.sh \
  benchmarks/repl_native_packages.kvist \
  benchmarks/repl_workflow.jsonl
```

Use an existing optimized compiler with:

```sh
KVIST_WORKFLOW_COMPILER=/absolute/path/to/kvist \
  ./scripts/repl_workflow_report.sh \
    benchmarks/repl_native_packages.kvist \
    benchmarks/repl_workflow.jsonl
```

The first line should report `semantic parity: ok`. The remaining rows show
which requests were fast, which used the ordinary compiler path, and how the
complete session compared with native execution.

The reporter's additional execution modes isolate individual acceleration
mechanisms for development measurements. Override them with
`KVIST_WORKFLOW_MODES`, or use `KVIST_WORKFLOW_MODES='auto native'` for the
ordinary product comparison. It disables persistent compile artifacts by
default so one mode does not warm another; set
`KVIST_WORKFLOW_NO_COMPILE_CACHE=0` when deliberately measuring warm starts.

To use another project, pass its development context and a JSONL transcript.
The requests argument may be `-` to read the transcript from standard input.

The older phase and generated-source-size report remains available:

```sh
./scripts/bench_repl_source_packages.sh
```

Set `KVIST_BENCH_COMPILER` to use an existing compiler and
`KVIST_BENCH_CONTEXT` to use another project context.

## Compiler and Runtime Workloads

```sh
./scripts/bench_sequence_helpers.sh
./scripts/bench_aggregate_helpers.sh
./scripts/bench_mutation_helpers.sh
./scripts/bench_closure_helpers.sh
./scripts/bench_source_backed_arr.sh
./scripts/bench_core_helpers.sh
./scripts/bench_package_helpers.sh
./scripts/bench_data_collections.sh
./scripts/bench_data_messages.sh
./scripts/bench_data_map_lookup.sh
```

The sequence and source-backed array scripts accept `BASE_REF` to compare the
current checkout with another Git revision:

```sh
BASE_REF=main ./scripts/bench_sequence_helpers.sh
```

Compare equivalent workloads and inspect generated Odin whenever a result
changes unexpectedly.

### Data Map Lookup And Index Benchmarks

```sh
./scripts/bench_data_map_lookup.sh 3 > /tmp/data-map-indexed.tsv
KVIST_BENCH_MAP_INDEX_THRESHOLD=2147483647 \
  ./scripts/bench_data_map_lookup.sh 3 > /tmp/data-map-linear.tsv
```

This builds an optimized executable comparing direct linear lookup with the
production map dispatcher. The internal benchmark override raises the index
threshold above the measured sizes for the second run; normal builds use 32.
Both runs use the same generated Odin and runtime, isolating index costs.
`KVIST_BENCH_COMPILER` can select an existing compiler to avoid rebuilding it
for each run. The argument selects samples (default three).
Output is TSV with elapsed nanoseconds, repetitions, allocation counts,
allocated/peak bytes, and checksums. Divide each elapsed time by its repetition
count before comparing samples.

Key kinds are integers (`0`), keywords (`1`), and two-element vectors (`2`).
Each size uses 256 prebuilt queries with 50% hits and 50% misses. Text and
vector queries have separate storage from stored keys; successful comparisons
therefore exercise structural equality. Setup and query allocation are outside
the measurements. `lookup-linear` is a direct Kvist loop over borrowed entries;
`lookup-runtime` calls `data.lookup`. Before timing, every query is checked
against linear lookup, including a separate full 64-bit collision fixture.
Each measured operation must finish with zero live tracked bytes. Paired
lookup checksums and checksums between the threshold runs must agree.

The runtime uses power-of-two slot arrays at up to 50% occupancy, storing entry
positions and resolving collisions by linear probing and structural equality.
Canonical entries keep their insertion order. `build` measurements construct
a map and look up the final key.
Updates replace the first key in the same original map, optionally rebuild the
index, and look up the replacement. Both variants consume the retrieved value
so the index construction remains observable. Hash measurements alternate
between two prebuilt maps to avoid hoisting a constant hash out of the loop.

The index is built **after** the constructor's linear duplicate checks, so
construction remains quadratic for distinct keys. Build/update timings include
the tracking allocator overhead. Threshold decisions need both lookup savings
and the number of lookups between immutable updates.

#### Integrated Runtime Measurements (2026-10-20)

Three samples per workload on Apple M1 Pro (macOS arm64), Odin
`dev-2026-09:a2fb372b7`, `-o:speed`, with other test runs finished. Median
nanoseconds per `data.lookup`, index disabled → normal threshold 32:

| Entries | Integer keys | Keyword keys | Vector keys |
| --- | --- | --- | --- |
| 32 | 69.7 → 10.0 | 85.8 → 18.9 | 232.2 → 51.7 |
| 128 | 251.4 → 11.3 | 282.5 → 23.1 | 864.9 → 53.5 |
| 512 | 991.9 → 12.9 | 1,187.6 → 24.9 | 3,483.7 → 55.7 |

Keyword maps show the allocation and rebuild costs, with one verified lookup
included in each build/update:

| Entries | Build ns, disabled → indexed | Update ns, disabled → indexed | Extra bytes/operation |
| --- | --- | --- | --- |
| 32 | 2,105.4 → 2,428.1 | 532.4 → 927.3 | 512 |
| 128 | 24,619.8 → 25,631.8 | 1,227.1 → 2,751.9 | 2,048 |

The integrated index adds one allocation per newly constructed map at or above
32 unique entries. Smaller maps kept identical allocation counts and byte
totals. Lookup and hashing allocated nothing in either mode. Checksums agreed
across all 360 rows per mode, including build/update operations; all measured
operations finished with zero live tracked allocations. A compiler snapshot
from before index integration also produced identical checksums and baseline
allocation counts, confirming that reusing the node's auxiliary storage did
not grow nodes or entries.

In this 32-entry keyword workload, roughly six further lookups pay for the
extra update cost: `(927.3 - 532.4) / (85.8 - 18.9)`. These local results
support the default threshold for maps read repeatedly between updates;
construction still performs quadratic duplicate checking, and expensive
structural keys add hashing work to every index rebuild.

#### Prototype Measurements (2026-10-20, Before Integration)

Median nanoseconds per lookup over three samples, on Apple M1 Pro (macOS
arm64), Odin `dev-2026-09:a2fb372b7`, built with `-o:speed`. Each cell shows
the former linear runtime → a separate Kvist index prototype, in the same
executable. Unlike the current dispatcher, the prototype indexed small maps
as well. These historical figures precede the integrated runtime measurements:

| Entries | Integer keys | Keyword keys | Vector keys |
| --- | --- | --- | --- |
| 4 | 10.8 → 9.9 | 12.8 → 17.7 | 39.7 → 38.4 |
| 16 | 40.1 → 11.0 | 41.7 → 20.2 | 133.5 → 34.4 |
| 32 | 72.8 → 11.7 | 87.3 → 22.9 | 251.7 → 47.7 |
| 128 | 269.2 → 12.6 | 304.8 → 24.1 | 985.7 → 52.2 |

Keyword-map construction and updates show the other side of that tradeoff.
Timings include the tracking allocator and the single lookup described above:

| Entries | Build ns, linear → indexed | Update ns, linear → indexed | Extra bytes/operation |
| --- | --- | --- | --- |
| 32 | 2,174.9 → 2,522.5 | 539.6 → 979.7 | 512 |
| 128 | 24,731.8 → 26,706.1 | 1,207.8 → 2,889.1 | 2,048 |

The prototype adds one allocation and, at these power-of-two sizes on arm64,
16 bytes per entry. Both lookup variants and structural hashing allocated
zero bytes. Paired lookup/build/update checksums agreed across all 504 rows
(three key kinds, eight sizes, seven operations, three samples).

For the 32-entry keyword workload, about seven subsequent lookups would pay
for the measured extra update cost: `(979.7 - 539.6) / (87.3 - 22.9)`.
This supports experimenting with a production index around 16–32 entries for
maps with repeated lookups. It does not establish a universal threshold:
four-entry keyword maps were slower with the index, and rebuild costs depend
on key structure and workload. This experiment motivated the current threshold
of 32; representative size and operation distributions should inform further
changes.

### EDN Diagnostic Allocation Cost (2026-10-20)

The bounded reader was compared with the EDN package at `742f1584`, using the
same compiler/runtime changes and `benchmarks/data_messages.kvist`, built with
Odin `-o:speed`. These are local allocation observations, not throughput claims.
Both versions finished each measured operation with zero live allocations.

| Message fields | Allocations/parse before → after | Allocated bytes/parse before → after | Peak bytes before → after |
| --- | --- | --- | --- |
| 5 | 25 → 27 | 2,686 → 2,942 | 2,158 → 2,286 |
| 20 | 126 → 132 | 13,128 → 14,408 | 9,754 → 10,266 |
| 50 | 187 → 194 | 23,014 → 25,318 | 17,592 → 18,616 |

The reader now keeps a temporary native span buffer for each map so duplicate
errors can identify the first definition without reparsing. Buffer growth
accounts for the added allocations. Successful parses do not allocate error
excerpts or retain source provenance in the returned Data. Follow-up parser
work should compare these counts along with timing on the same machine.

### Data Consumers: Vev, EDN Datalog, and HTML

Run `scripts/profile_data_consumers.sh` with sibling `../vev` and
`../kvist-html` checkouts, or set `KVIST_VEV_ROOT` and `KVIST_HTML_ROOT`.
`KVIST_BENCH_COMPILER` can select an already-built Kvist compiler.
The script compiles `data_consumers.kvist` against the consumers' actual APIs,
checks deterministic results, and prints TSV counts of Data operations and
sizes. Each phase runs in a separate process; failed phases are reported on
stderr and make the script exit nonzero after collecting the remaining phases. Compiler diagnostics go to stderr. The Python instrumentation modifies
only temporary emitted Odin; it adds no production counters. The instrumented native build uses `-o:none`. Counts include
recursive equality/hashing and calls made by the result checks, and are not
timing measurements. Size 512 is the overflow bucket.

The HTML module is copied to a temporary directory with its three obsolete
`(Render-Error [])` forms changed to `(Render-Error)`. The consumer repositories
remain unchanged. Generated HTML labels are copied by contextual Data literals,
and query checks use nested Data receivers directly. Compiler and memory-tracked
runtime regressions cover both paths; see `docs/testing.md`.

The dated [consumer profile](data-consumer-profile-2026-10-20.md) records source
revisions, inputs, observations, and limits. These example-derived flows are
useful for checking architecture assumptions; they do not measure production
traffic frequencies.

For optimized timing and native allocation counts, run:

```sh
scripts/bench_data_consumers.sh 7 > /tmp/kvist-data-consumers-bench.tsv
```

The same sibling-path and compiler overrides apply. Each sample runs in a
separate process. Connection/schema setup, seeding and teardown are outside
the timer. Transactions use one operation on a fresh connection; other phases
use batches of 1,000 operations against fixed input. Results include workload
construction and deterministic assertions. There is no separate warmup.
Timing uses ordinary allocators; allocation samples run separately with one
operation and both heap and temporary allocators tracked. Allocation-mode
elapsed times are not throughput measurements.

Heap bytes/counts are allocations made during the operation. Baseline and peak
include live setup state; after-operation is before teardown, and
`heap_after_teardown` is after closing the snapshot and connection. Temporary
allocator counts are reported separately. Remaining native allocations need
allocation-site inspection; balanced Data-node counts alone do not establish
whole-program cleanup. The harness asserts that tracked operations allocate,
so an accidentally scoped-away context allocator cannot silently report zero.

Set `KVIST_CONSUMER_BENCH_OUT` to save the executable and
`KVIST_CONSUMER_BENCH_ODIN` to save generated Odin plus companion packages.
The saved executable also accepts `phase sites 1 0` to print remaining heap
allocation sizes/procedures/lines to stderr after teardown. Source paths in
emitted code may refer to the preparation directory, which is removed on exit.

The [timing and allocation follow-up](data-consumer-benchmark-2026-10-21.md)
records the optimized baseline, unreleased native allocations, warning audit,
and the historical default-stack macro failure. The subsequent
[Data boundary follow-up](data-boundary-followup-2026-10-29.md) records fixes
for the measured query/pull/report allocations and macro stack overflow, plus
current validation limits. The profile script also runs `typed-contact`, which
strictly decodes actual Vev return maps into native contacts and checks an
unknown-field path. It is separate from the original eight profiled workloads.
The exported benchmark executable accepts `typed-contact allocations 1 0`
to check that boundary's native allocation lifecycle too.

The [public-client acceptance report](data-client-acceptance-2026-10-29.md)
records the decoder and native return/ABI fixes, current allocation checks,
and broader Vev unit/memory failures, including a reduced nested ownership bug.
