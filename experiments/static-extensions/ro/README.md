# Ro client compatibility

The [offline check](verify.py) reads the local Git object for Ro
`d7862505` into a temporary directory. It creates the two build inputs
for the installer, compiles the complete native client and compares
generated Odin and diagnostics byte for byte. Each compiler uses a
separate empty cache. The verifier never starts Ro, runs its setup
scripts or opens a personal database. It uses no live services.

```sh
python3 -B experiments/static-extensions/ro/verify.py --quick
python3 -B experiments/static-extensions/ro/verify.py --link
```

The defaults expect `~/Projects/ro/ro-agent-ops` and
`~/Projects/temporal-sdk-odin`. Use `--repo` and `--sdk` for other
locations. The SDK is read from the local directory. The tested revision
was `b081ec75`. The optional macOS link step uses the existing native
archives in the Ro checkout's `.deps/ro-link`, including the Temporal
bridge. It performs a development build with no installation.
Pass `--default` and `--experimental` to reuse two local Kvist binaries.

## What the check covers

- Each mode runs 36 upstream suites with 266 tests. The allowlist omits
  the alert routing configuration, native runtime and IPC wait suites.
  The quick version limits this to the 15 work-list and service-health
  tests. These upstream suites run with their ordinary allocator setup.
- Two additional [tracked tests](selection.kvist) exercise actual list
  selection and service lookups. They check order, a closed record with
  local changes, filtering, empty input, duplicate keys and missing keys.
- A separate macro probe embeds each original UTF-8 document with
  `read-file` and checks the resulting bytes. This covers the files that
  the upstream build encodes as Base64. The upstream build stays intact.
- The experimental trial replaces a work-list loop with `keep` and two
  first-match loops with `find` in the temporary copy. The verifier
  recompiles the client and repeats the 15 upstream and two tracked tests.
  This checks compatibility and selection semantics. It does not compare
  allocation costs or imply a change to Ro's own source.

## Generated and linked size

Only the work-list package is in the client graph. The client calls
`matches?` directly, so its single-file Odin source contains `select`
but the linked client omits that procedure. The health lookups appear
only in the health tests and the [standalone program](selection_main.kvist).
The verifier compiles and runs this small program before and after
rewriting all three operations. Each run must print `visible 3 true`.

On macOS arm64, Odin `dev-2026-09:a2fb372b7`, the table shows the
additional bytes for the collection version over the loop version.
The source paths in a temporary checkout affect absolute sizes.
The link check uses `size -m` to measure the Mach-O `__text` section.

| Measurement | Before | After |
|---|---:|---:|
| Client Odin source | +63,105 | +2,265 |
| Standalone Odin source | +66,299 | +4,318 |
| Standalone machine code | +2,304 | +2,304 |

The compiler now keeps only referenced procedures from the installed
collection libraries in single-file output. The native trial keeps the
captured specialization of `keep`, its reduction and capacity helpers
and a native append. It no longer brings in the Data runtime. The
[link tests](../../../tests/compiler_flat_collections_test.odin) cover
source locations, raw references, shadowed names and Data retention.

The difference in emitted source fell by 96.4% for the client and
93.5% for the standalone program. The machine-code difference stayed
the same. No runtime performance claim follows from these sizes.
The client still reports two KVO004 warnings in the CRM helper where
`title` and `text` are replaced after concatenation.

The [allocation measurements](../applications/README.md#allocation-measurements)
use a separate entry point. They show how the fraction of selected
entries changes the cost of reserving a full output buffer.

## Replaying entry edits

The [edit benchmark](bench_edits.py) checks four consecutive revisions
of `src/native_client/main.kvist` against the same pinned dependency
tree. This isolates changes in the entry file. It does not rebuild
four historical Ro releases. The first two edits introduce imports.
The third adds actions inside a procedure. The next step changes one
byte of an embedded file without changing its size or timestamp. The
last build repeats that input. The first sample of each compiler also
compares Odin, source maps and diagnostics against clean builds.

```sh
before=$(mktemp -d)
git archive 139e2164 | tar -xf - -C "$before"
python3 -B experiments/static-extensions/ro/bench_edits.py \
  --compare "$before" --samples 3
```

Median milliseconds across three samples per compiler on an Apple M1 Pro.
The experimental builds at `139e2164` and `3e6afb4f` alternate order.
Each replay starts with a fresh cache. Total time covers the Kvist
`compile --packages` command including graph and source map output.
Odin compilation and application runtime are excluded. A first run
alongside the full test suites showed substantial contention. These
numbers come from a separate run without those concurrent builds.

| Step | Discovery before | Discovery after | Total before | Total after | Imports reused after |
|---|---:|---:|---:|---:|---|
| cold | 1,117.4 | 41.1 | 2,937.4 | 1,839.9 | no |
| tui-read | 1,124.7 | 40.9 | 2,670.9 | 1,520.5 | no |
| tui-write | 1,144.8 | 41.0 | 2,689.7 | 1,551.4 | no |
| actions | 1,135.8 | 41.8 | 2,704.2 | 1,258.9 | yes |
| embed | 1,130.1 | 42.0 | 2,989.6 | 1,915.1 | no |
| hit | 0.0 | 0.0 | 218.5 | 219.7 | graph hit |

The entry-body edit took 53.4% less time. Previously every edit required
resolving and expanding imports. Both builds still reused four of the six
emitted packages after each source edit. The exact graph hit does no
discovery or emission and takes about the same time in both revisions.

Two independent costs showed up in the client. Explicit file imports
scanned all regular siblings again for each import. Discovery now visits
those siblings together. Relative imports through a link still follow
their original spelling. Package loading also remembers sibling package
names within one compilation. During linking, Kvist indexes top-level
symbols and checks local imports once per emitted package.

The two installer macros used to preclude a saved expansion. A snapshot
now contains the exact file dependencies of imported macro calls. Kvist
checks their content before reuse and restores the whole set to the new
manifest. A missing input or changed bytes trigger fresh expansion.
Editing an imported package also forces expansion when the snapshot
includes macro reads. Entry macros continue to run on each entry edit.
The [cache tests](../../../scripts/test_macro_cache.sh) cover a file
that selects the next file, same-size changes with a restored timestamp,
removal and the entry package choosing different inputs.
