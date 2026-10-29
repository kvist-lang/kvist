# Data client acceptance, 2026-10-29

This continues the [native allocation follow-up](data-boundary-followup-2026-10-29.md).
Kvist is `fafc9b45` (including `84a70e47`); Vev is `ec4c3786`, based on
`953d87cb`. HTML remains `3cb05c4b8b675dad5e13724666c980edbc3ccf41`.
Hardware/toolchain and the original eight consumer inputs are unchanged.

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

The complete Vev gates remain red. The five memory roots have these outcomes:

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
