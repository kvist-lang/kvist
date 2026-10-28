# Data consumer profile — 2026-10-20

All eight consumer phases now pass, including Vev queries and nested pull.
All eight also pass AddressSanitizer checks for invalid memory access. The
completed flows create only small Data maps (1–4 entries); this evidence
supports keeping the current map representation and 32-entry index threshold.

## Sources and method

- Kvist: working tree based on `742f15846f40045477446e60a290c6b2c967125e`,
  including the Data/runtime/compiler changes developed in this session.
- Vev: sibling checkout at `1020a8ae10608dbb06c8053b69bd17eb4aff5bbb`.
  Calls use `src/vev_app`, with contact/schema/query/pull inputs derived from
  `examples/kvist/contact_book.kvist`.
- kvist-html: sibling checkout at
  `3cb05c4b8b675dad5e13724666c980edbc3ccf41`. Calls use the real renderer
  and template APIs, with constructed contact lists of 32 and 256 items.
- EDN-Datalog here means Vev's EDN query representation and query API; no
  separate EDN-Datalog implementation was supplied.
- Inputs and deterministic result checks live in `data_consumers.kvist`.
  `scripts/profile_data_consumers.sh` compiles the actual consumer sources and
  instruments only temporary emitted Odin using `profile_data_consumers.py`.

The HTML copy normalizes three obsolete `(Render-Error [])` constructors to
`(Render-Error)`. Generated HTML labels use the implicit text copy in contextual
Data literals. The query-result check uses a nested Data receiver directly;
both former compiler workarounds have regression coverage and are removed.
Relation query results are sets, so the probe traverses the first row with
`data.item-at`.
Neither consumer checkout is edited. Vev compilation still emits ownership
warnings; successful examples do not establish correctness of every Vev path.
See `docs/testing.md` for the expression/dependency regressions.

The instrumented native program is built with Odin `-o:none`. Counts include
result checks and recursive equality/hash calls. They are not durations,
allocator counts, or production traffic frequencies. Map creation counts
cover runtime-owned maps; static quoted maps have no owned node and are not
counted as created. Text counts cover strings, keywords, and symbols at the
runtime constructor. Sequence counts cover the seven publishing paths for
owned list/vector/set nodes. Collection sizes count entries/items; text sizes
count bytes. Size 512 is an overflow bucket. Native Odin collections and Vev
indexes are outside these counters. Connection/schema setup and DB snapshot
acquisition occur outside the measured phases.

## Observations

Each row is one deterministic phase execution after the lifetime fixes.

| Phase | Owned maps created | Map sizes | Sequences created | Text nodes created |
| --- | ---: | --- | ---: | ---: |
| Contact transaction | 2 | 4 entries × 2 | 2 | 0 |
| EDN query read/write | 1 | 4 entries × 1 | 7 | 19 |
| Vector Datalog query | 0 | — | 3 | 2 |
| Map Datalog query with input | 1 | 2 entries × 1 | 2 | 5 |
| Nested contact pull | 2 | 1 entry × 1; 3 entries × 1 | 0 | 7 |
| HTML, 32 contacts | 65 | 1 entry × 33; 2 entries × 32 | 97 | 32 |
| HTML, 256 contacts | 513 | 1 entry × 257; 2 entries × 256 | 769 | 256 |
| HTML template, 2 bindings | 1 | 2 entries × 1 | 0 | 1 |

Of 585 owned maps created, 291 had one entry, 290 had two, one had three, and
three had four. None reached the 32-entry index threshold. There were no Data
hash, assoc, or dissoc calls. Across the phases there were five map `get`
calls and one map `contains` call, all on maps of 2–4 entries. Other `get`
calls access sequences. These counts include the checks in the probe.

HTML reads attributes by position: the 32-contact phase made 97 `key_at` and
97 `value_at` calls; the 256-contact phase made 769 of each. It made 484 and
3,844 sequence `item_at` calls respectively. The root HTML vectors had 34 and
258 items; card vectors had 2–4 items. The larger HTML structure is the
vector/tree, rather than an individual attribute map.

| Phase | Node retains | Node releases | Owned nodes created |
| --- | ---: | ---: | ---: |
| Contact transaction | 3 | 7 | 4 |
| EDN query read/write | 72 | 99 | 27 |
| Vector Datalog query | 12 | 17 | 5 |
| Map Datalog query with input | 19 | 27 | 8 |
| Nested contact pull | 16 | 25 | 9 |
| HTML, 32 contacts | 581 | 775 | 194 |
| HTML, 256 contacts | 4,613 | 6,151 | 1,538 |
| HTML template | 2 | 4 | 2 |

In every phase, releases minus retains equals owned nodes created. This is
an instrumentation consistency check, not a complete allocator leak test:
Vev's native containers and rendered strings are outside these counters.

## Lifetime failures found and fixed

The initial run completed five phases; queries and pull failed with invalid
frees or `shared datom log index out of range`. Smaller reproductions and
AddressSanitizer isolated four compiler issues:

1. A native aggregate passed through a helper returning a shallow alias kept
   automatic cleanup of its projected array fields in the caller. Ownership
   transfer now includes those fields, including named arguments.
2. A partial destructor forwarded through helper procedures was not recognized.
   Field cleanup analysis now follows wrappers and nested paths, distinguishes
   possible from definite cleanup, and respects local shadowing. It retains
   the warning when cleanup remains conditional.
3. Assigning `next-snapshot` into a connection moved its native array fields
   without canceling local cleanup. Those fields were freed while still used
   by the connection. Assignment now transfers projected fields, connects
   tracked destinations, and disarms conditional source cleanup when stored.
4. A consuming Data overload was considered together with an incompatible
   native struct overload. The caller then released a temporary already
   released by the selected procedure. Ownership inference now filters proven
   incompatible concrete alternatives for known Data arguments. The map-query
   phase previously showed one extra release and failed AddressSanitizer;
   both checks now pass.

The profile does not patch around those lifetime failures. All fixes are in
Kvist; Vev and kvist-html are unchanged. The probe itself also needed the
`data.item-at` correction for set-valued relations.

The probe now also exercises two expression fixes directly: hoisted owned
temporaries preserve their type for nested Data lookups, and returned Data
literals copy native text before its deferred cleanup. Negative regressions
still reject native arrays/structs carrying the freed text. Checking this
boundary exposed a separate native string escape: directly returning a
deferred string was incorrectly exempt from dependency analysis. It is now
rejected, while known independent text construction remains accepted, including
`fmt.aprintf`, `strings.concatenate`, and `fmt.tprintf` in the caller's temporary
allocator. The temporary allocator's lifetime is unchanged.
`strings.replace` is excluded from that exception because its no-change
branch can return the original input. Removing the probe's explicit text-copy
call and intermediate row binding leaves every operation count unchanged.

Field analysis carries a depth bound through recursive procedure calls and
memoizes within each query. Its temporary allocation scope begins after
persistent emitter indexes are initialized. This prevents intermediate query
allocations from accumulating for the entire compilation. In a local run
with an optimized compiler, the frontend used 29.0 CPU seconds and 63.7 wall
seconds, with 822 MB maximum resident size and a 6.13 GB reported peak memory
footprint. Compiler tests were running concurrently; these are resource
observations, not a benchmark comparison or application runtime measurement.

## Validation and reproduction

- All eight normal phase checks pass.
- All eight phases pass an Odin `-sanitize:address -debug -o:none` build, with
  `ASAN_OPTIONS=detect_leaks=0`. This checks invalid access/free, not leaks.
- The two focused text-copy/nested-lookup runtime cases also pass
  AddressSanitizer, including formatted and concatenated native string returns.
- 78 ownership-transfer cases pass with memory tracking, including 15 added
  handoff, wrapper, assignment, and consuming-overload regressions.
- The other ownership suites and package-edge suite pass 169 memory-tracked
  tests. Together these cover 247 runtime boundary/ownership tests.
- The compiler suite passes 1,013 tests. The four-worker run used
  `ulimit -s 65520` on this macOS host: the default stack had produced a
  segfault in the recursive macro limit test. This stack sensitivity is
  separate from Data ownership. Focused expression regressions additionally
  cover independent native text allocation and conditional aliasing from
  `strings.replace`.
- The property suite passes 24 properties and 24,000 generated checks.

```sh
scripts/profile_data_consumers.sh > /tmp/kvist-data-consumers.tsv
```

Override sibling paths with `KVIST_VEV_ROOT` and `KVIST_HTML_ROOT`.
`KVIST_BENCH_COMPILER` selects an existing compiler. To retain emitted source
and its companion `.packages` directory, set `KVIST_PROFILE_ODIN` to a fresh
output path. Each phase runs in a separate process; failed phases are reported
on stderr, remaining phases still run, and any failed phase makes the script
exit nonzero. The emitted executable takes one phase argument: `transaction`,
`edn`, `query`, `map-query`, `pull`, `html-32`, `html-256`, or `template`.

## Interpretation

Keep the current map representation and threshold. These flows do not justify
lowering the index threshold, caching structural hashes, or adding persistent
collections. HTML supplies a useful workload for many small immutable nodes
and sequence traversal. If allocation profiling identifies those nodes as
material, compare a focused construction change against these flows before
considering specialized inline layouts or arenas. Operation counts alone do
not demonstrate that either would improve runtime performance.

Rerun when consumer inputs, schemas, query shapes, or HTML construction change,
or before choosing a new representation. Production frequency and throughput
claims require application traces and benchmarks without these counters.

The [follow-up measurements](data-consumer-benchmark-2026-10-21.md) add optimized
timing, full native allocation tracking and a warning audit. They identify
unreleased native allocations that balanced Data-node counts did not reveal.
