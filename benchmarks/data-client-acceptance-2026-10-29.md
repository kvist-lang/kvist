# Data client acceptance, 2026-10-29

This continues the [native allocation follow-up](data-boundary-followup-2026-10-29.md).
Kvist is `fafc9b45` (including `84a70e47`); Vev is `ec4c3786`, based on
`953d87cb`. HTML remains `3cb05c4b8b675dad5e13724666c980edbc3ccf41`.
Hardware/toolchain and the original eight consumer inputs are unchanged.

The earlier red checkpoints below are historical. See the
[completion results](#completion-results) and the
[2026-10-30 tooling follow-up](#tooling-and-inference-follow-up-2026-10-30).

## Changes and evidence

1. **Boolean guards:** infer `bool` for `and`/`or` so a generated cleanup scope
   captures preceding locals. This removes the public Vev decoder's
   `Undeclared name: report_ok` failure. Compiler and tracked runtime cases cover
   both operators, invalid input and short-circuiting before an invalid lookup.
2. **Explicit native aggregate returns:** move the fields still owned on the
   current CFG path. Pointer use and cleanup on a different branch previously
   prevented a whole-body proof and deleted returned stream buffers. The small
   regression had one tracked bad free before the fix; both branches now pass.
3. **Forwarded tuples:** when a single return call produces several values and
   cleanup remains, materialize all slots, clean up locals, then return all
   slots. The old code emitted a one-local assignment for two results in Vev's
   `apply-get-some`. The regression verifies evaluation/cleanup/return order.
4. **Vev ABI ownership:** the opaque native allocator copied a SQLite connection
   while the caller deleted its path. AddressSanitizer identified the free at
   connection creation. The pointer-based move empties connection/error sources
   after storing them in the ABI wrapper. Public ABI signatures are unchanged.

The ABI bug first appeared as a basis retry failure on the third transaction:
freed path text caused the new read handle to open an empty database. Fixing
that exposed the stream-return fault. The same five-write sequence now passes
normally and with both client and library sanitized. No retry or database
semantics were changed, and no new raw Odin application logic was introduced.
The small Odin change is in the existing ABI allocation boundary.

## Validation

- 1,024 compiler tests pass, four workers and ordinary stack size.
- 261 tracked runtime cases pass with ownership audit: 84 transfer, 20 edge,
  40 matrix, 67 Data API and 50 package cases.
- Four public Vev client cases pass with memory tracking and with both DLL and
  client sanitized. These include 128 repeated report lifetimes and the added
  failed-connect/error-lifetime case. Sanitizer options are
  `-sanitize:address -debug -o:none`, `ASAN_OPTIONS=detect_leaks=0`.
- All original eight allocation workloads still end with zero live heap bytes.
  Query/map-query/pull at 100 repetitions and strict decoding at 1 and 100
  repetitions return to their setup baseline, then zero after teardown.
  The [13 allocation rows](data-client-allocations-2026-10-29.tsv) record this
  rerun. Counts/bytes for the original workloads match the earlier follow-up;
  the transaction remains 263 allocations / 36,408 bytes. No new throughput
  comparison is claimed.

At the earlier checkpoint, the complete Vev gates remained red. The five memory
roots had these outcomes:

| Root | Cases | Failing cases |
| --- | ---: | ---: |
| Public report/value boundary | 4 | 0 |
| Managed ownership | 10 | 0 |
| Query page | 38 | 29 |
| Storage architecture | 157 | 14 |
| Core Vev | 398 | 19 |

All 13 other roots from Vev's unit script were run without memory tracking:
223 of 224 cases pass. The failing MusicBrainz SQLite-reopen assertion is
`mb-mini-source-queries-ok?`. The memory script stops on its first failing
root, so storage/core were run separately. These results cover all 18 unit
roots, but mix functional checks with the stronger tracked checks; they do not
constitute a passing release gate.

## Reduced next compiler defect

This isolated case fails identically with `026fa265` (before this round) and
`fafc9b45`, with zero allocations and one bad free:

```clojure
(package tests)
(import t "kvist:test")
(defstruct Result [error: string, rows: [dynamic]int])
(defstruct Page [result: Result])
(defn result-error [error: string] -> Result
  (Result :error error :rows (make [dynamic]int)))
(defn page-error [error: string] -> Page
  (Page :result (result-error error)))
(t.deftest borrowed-error-stays-borrowed
  (let [page (page-error "literal")]
    (t.is (= page.result.error "literal"))))
```

Expected: own the nested buffer and borrow the text. Actual: generated cleanup
also calls `delete(page.result.error)` on the literal. Result ownership records
top-level field indices; wrapping a child with some owned fields marks the
parent field owned, then leaf expansion includes borrowed siblings. The
query-page error-value case reduces to this problem. A proper fix needs
precise nested field ownership, including mixed owned/borrowed children and
partial destructors. No warning suppression or source workaround was added.
The other failing cases still need individual attribution and baseline checks.

General conditional DB adoption also remains open; the explicit descriptor
handoffs from the preceding follow-up remain in place.

## Reproduction notes

```sh
odin test tests -define:ODIN_TEST_THREADS=4
kvist test ../vev/src/vev_tests/kvist_report_value_boundary_test.kvist --track-memory
../vev/scripts/test_memory.sh
```

Use the rebuilt current compiler and library when running the Vev gates.
Direct Odin builds of the public test file need `-define:ODIN_TEST_THREADS=1`:
the tests share a database filename. An initial parallel sanitizer run collided
on that fixture; the serial run passes.

The installed Homebrew Odin still has the known quoted Darwin initializer bug.
Native verification relinked freshly emitted objects with
`-Wl,-init,__odin_entry_point`; sanitized objects resolve sanitizer symbols from
the sanitized host executable. This is a local toolchain workaround, without
a global compiler installation change or a project build-script patch. The
[Vev acceptance report](../../vev/docs/public-client-acceptance-2026-10-29.md)
records the ABI change, remaining failures and the prior linker finding.

## Completion results

Kvist `c539b605` and Vev `64445031` close the remaining failures described
above. HTML is still `3cb05c4b8b675dad5e13724666c980edbc3ccf41`.

Native results now preserve exact owned leaf paths instead of expanding an
owned parent into every descendant. The nested error example deletes only
`page.result.rows`. The metadata is included in symbol output and package
interface hashes; artifact cache version 6 invalidates older generated code.
Returning an adopting helper evaluates the result before clearing the source
owner flag, including nested wrappers, complete slices and tuple forwarding.
Container adoption inference remains bounded and keeps existing borrowed text
and aggregate parameter contracts.

The MusicBrainz missing-attribute result previously lost its row buffer at
return. It now survives later queries. The last core failure had the same
problem with a complete native slice used as relation input. Both have reduced
compiler/runtime coverage. Vev also fixes tuple-schema cleanup through the old
alias, gives converted store reports independent datom values, and clears
temporary connection/stream descriptors after ownership has moved. Failed
temporary connection reports borrow the original caller DB and release the
local clone normally.

Final checks:

- 1,026 compiler tests pass with four workers and ordinary stack size.
- 264 tracked runtime cases pass with ownership audit: 87 transfer, 20 edge,
  40 matrix, 67 Data API and 50 package cases.
- Vev's complete memory script passes: 609 cases across all five roots
  (4 public, 12 managed, 38 page, 157 storage and 398 core).
- Vev's complete unit script passes: 833 cases across all 18 roots, including
  both MusicBrainz cases. Unit and memory scripts used separate working
  directories for their relative fixtures; the shared absolute-path public
  client tests completed in the memory script before the unit script started.
- All 24 properties pass, 24,000 generated checks, seed `20261029`.
- Four public client cases pass with both the actual DLL and client sanitized.
  Three storage fixtures also pass in an ordinary heap-backed executable with
  AddressSanitizer: source projections, empty-store logical report groups and
  bulk report payloads. This harness calls the existing tests directly so the
  test arena cannot hide premature frees. The source-projection harness caught
  the final stream buffer use-after-free before its explicit handoff fix.

Several large integration fixtures use allocator-wide teardown. Their green
memory gate does not by itself prove every operation releases storage promptly;
the tests without arena-wide cleanup, operation-baseline measurements and
heap-backed sanitizer runs provide the more targeted lifetime evidence.

The [13 final allocation rows](data-completion-allocations-2026-10-29.tsv)
use the same inputs and setup as the earlier report. Every original heap and
temporary allocation count/byte total matches. All workloads finish with zero
live heap; repeated reads and strict decoding return to their setup baseline.
The transaction is still 263 heap allocations / 36,408 bytes. Timing columns
are single observations under concurrent validation; no throughput comparison
is claimed.

The implementation adds compiler ownership analysis and generated return
temporaries/flag updates, without new allocations in those measured workloads.
Converted resident store reports now deep-copy their owned datom payload,
which costs copies proportional to that payload and makes report destruction
independent of its source. This store conversion is outside the eight original
allocation workloads. No arena, persistent collection or inline-storage change
was added.

Conditional native factories with several results can still require an
explicit descriptor handoff. The Vev stream factory either adopts the array or
destroys it, but inference does not prove both paths through the returned
aggregate alias. Vev clears the old descriptor in Kvist; this is documented in
[the ownership test notes](../docs/testing.md). It is no longer a failing gate,
but generalizing that inference is separate compiler work. The Darwin linker
workaround described above remains necessary for this installed Odin version.

## Tooling and inference follow-up, 2026-10-30

Kvist `8d7ed53a` and Vev `494379a8` address the build, sanitizer automation and
concrete conditional-factory inference work left by the completion checkpoint.

Vev's native build supplies a Darwin initializer symbol alias, so the installed
Odin builds and initializes the DLL without manual relinking. Normal and
AddressSanitizer builds have separate generated sources, headers, libraries and
cache configuration; mode and compiler paths are part of the build config.
Both fresh builds and subsequent cache hits were checked. No global toolchain
change was made.

`scripts/test_sanitizer.sh` in Vev rebuilds and instruments the actual DLL and
public client, then calls the three existing storage reproductions on an
ordinary heap. Its driver exits unsuccessfully on failed assertions and memory
faults. Self-tests verify a passing fixture, an intentional failed assertion
and an intentional use-after-free. The release workflow includes this gate
for Linux x86-64 and macOS ARM64. Local validation is on macOS; GitHub CI has
not been run or published from this session.

The compiler now proves a specific native factory contract: every branch
either returns the aggregate containing the input buffer or destroys that
buffer field. Boolean constructor flags specialize conditional destructors
only if mutation analysis proves them stable, including through known pointer
calls. Mutated flags, replaced inputs, unknown mutation and managed containers
remain conservative. This removes Vev's explicit reset after the owned-datom
stream factory. The standalone regression previously produced two bad frees;
both success and failure now pass. General pointer/alias inference is still
not complete, and other explicit native handoffs remain valid.

Validation:

- 1,027 compiler tests pass with four workers and ordinary stack size.
- 265 tracked runtime cases pass with ownership audit (88 transfer cases).
- All 24 properties pass: 24,000 generated checks, seed `20261030`.
- The complete Vev memory script passes all 609 cases.
- The complete Vev unit script passes all 833 cases across 18 roots.
- The permanent sanitizer script passes all four public cases and three
  heap-backed storage fixtures, including its three driver self-tests.
- The [13 allocation rows](data-tooling-allocations-2026-10-30.tsv) retain the
  original heap/temp allocation counts and bytes. Teardown reaches zero and
  repeated reads/typed decoding return to their setup baseline. Timings remain
  single observations under concurrent validation, not a throughput comparison.

Vev pins the new compiler in `KVIST_REVISION`. These commits are local; later
publication must make that Kvist revision available before Vev's workflow can
check it out. This round adds compiler analysis and CI verification time, with
no extra allocations in the measured application workloads. Hash caching,
arena parsing and persistent collections remain deferred to measured needs.
