# Cost of discovering automatic collection dependencies

26 December 2026 · Baseline at `4a59ed26` on an Apple M1 Pro, macOS arm64,
Odin dev-2026-09:a2fb372b7. Run the [benchmark](bench_core_discovery.py)
from the repository root.

```sh
python3 experiments/static-extensions/bench_core_discovery.py --samples 9
python3 experiments/static-extensions/bench_core_discovery.py --samples 3 --command build
```

Since P21, the script builds three CLIs. `legacy` disables core collections,
`default` enables the core calls and `experimental` adds protocol declarations
and explicit library imports. The historical tables below use the names
from their respective revisions. The pre-P21 default corresponds to the
current `legacy` configuration for collection discovery. Each pair runs
two separate processes with one fresh Kvist cache. Both the output and
fingerprint caches must miss, then hit. Compiler order alternates between
pairs. The OS file cache stays warm. The numbers below are medians from
`--timings-json` in milliseconds. Other work ran concurrently, so treat
small timing differences as estimates. The counts and cache status are
more reliable.

## Frontend check

Each pair of columns shows default / experimental. At that revision only the experimental
compiler supported the unqualified eager calls. The explicit `arr` program
does the same work using `arr.map` and `arr.reduce`.

| Source | Files checked | Cold discovery | Cold total | Warm total |
|---|---:|---:|---:|---:|
| Plain program | 1 / 15 | 0.20 / 2.32 | 19.44 / 22.91 | 15.28 / 16.40 |
| Map type only | 1 / 15 | 0.20 / 2.39 | 19.78 / 23.40 | 15.32 / 16.34 |
| Map transform | 1 / 15 | 0.20 / 2.37 | 19.83 / 23.60 | 15.14 / 16.15 |
| Explicit arr | 8 / 15 | 1.07 / 2.43 | 70.75 / 73.73 | 26.89 / 27.86 |
| Eager map and reduce | — / 15 | — / 2.43 | — / 181.04 | — / 53.38 |

The baseline [dependency scan](../../src/odin/kvist/compiler_packages.odin)
visited `kvist:coll` before resolving any calls. For a plain input this
added six arr files, five data files, two coll files and one core file.
The [resolver](../../src/odin/kvist/experimental_core_collections.odin)
already skipped eager library loading in the first three cases. Their
cold frontend phases stayed within 3.1–3.5 ms in both modes.

Every warm lookup skipped discovery. The CLI still validated the manifest
and [fingerprinted the compiler](../../src/cli/kvist/fingerprint_cache.odin)
once per process. The plain warm fingerprint phase alone took 15.09 / 16.20 ms.

## Native build

The script also ran each binary and verified that it printed 9. A warm
build still invokes Odin. Its process took a median of 240–249 ms across
the cases. For the plain program the total was 301.76 / 304.36 ms cold
and 282.01 / 283.34 ms warm. The experimental eager program took 501.60 ms
cold and 304.98 ms warm, compared with 364.50 and 288.90 ms for explicit
arr in that mode.

## After narrowing static dependencies

At `1e99874c`, nine more pairs per case on the same machine gave these
medians for the experimental frontend check. All warm runs skipped discovery.

| Source | Files before → after | Cold discovery before → after (ms) | Cold total (ms) | Warm total (ms) |
|---|---:|---:|---:|---:|
| Plain program | 15 → 1 | 2.32 → 0.29 | 20.31 | 16.11 |
| Map type only | 15 → 1 | 2.39 → 0.31 | 20.03 | 15.99 |
| Map transform | 15 → 1 | 2.37 → 0.32 | 20.09 | 16.02 |
| Explicit arr | 15 → 8 | 2.43 → 1.17 | 71.95 | 27.86 |
| Eager map and reduce | 15 → 15 | 2.43 → 2.15 | 182.80 | 53.96 |

A cold static scan now checks candidate source files for the same call
forms used by the resolver, including transitive macro templates. It can
still include extra dependencies for shadowed names and aliases shared
across files. Interactive sessions keep a separate manifest with the
whole library because the next expression can introduce a new call.

## Where eager compilation spends time

A second nine-pair run added an explicit `coll` case to isolate the cost
of automatic names. All three programs map the same three integers and
reduce the result. These are cold medians in milliseconds for selected
phases in the experimental compiler at `1e99874c`. The benchmark prints
each frontend phase separately. Medians do not sum to the median total.

| Call spelling | Read and resolve | Expand macros | Analyze | Emit Odin | Whole frontend |
|---|---:|---:|---:|---:|---:|
| `arr.map`, `arr.reduce` | 11.38 | 4.29 | 2.34 | 24.14 | 46.23 |
| `coll.map`, `coll.reduce` | 27.92 | 11.46 | 10.80 | 81.32 | 141.66 |
| `map`, `reduce` | 27.83 | 11.34 | 11.44 | 84.16 | 143.53 |

Both collection spellings cost about the same. Emission accounts for
roughly 60 ms of the 97 ms gap between the array and automatic versions.
This measures compiler work. The [allocation comparison](../../docs/implementation-results-2026-12-25.md#collection-packages)
measures the resulting programs.

To locate that work, a temporary instrumented build timed each `.Proc`
around `emit_decl` in [emit_program.odin](../../src/odin/kvist/emit_program.odin)
during a cache-disabled frontend check of the [invoice example](stdlib/implicit/main.kvist).
One run visited 234 procedures. The 145 Data procedures took 50.5 ms,
58 array procedures took 25.4 ms, 27 collection procedures took 1.2 ms
and the four application procedures took 4.6 ms. A procedure's time can
include shared work triggered on first use.

## Reusing emitted libraries after a change

26 December 2026. The [edit benchmark](bench_core_edits.py) starts with
a fresh cache, changes `(+ x 1)` to `(+ x 2)` in the application's callback
and runs the edited program again without touching the file. Each command
uses a fresh process. The benchmark checks cache status and runs every
native binary, expecting 9, 12 and 12. It alternates the order of the
array and automatic cases.

```sh
python3 experiments/static-extensions/bench_core_edits.py --samples 7
```

These are median total milliseconds on the machine above, using Odin's
default build flags with experimental extensions enabled. The baseline
was `2a700dae` and the second run was `22c9f226`. Run the same script
with `--compiler /path/to/kvist` to measure an older compiler. Both
versions use the library in the benchmark checkout.

| Command and input | Cold before → after | Callback edit | Exact hit |
|---|---:|---:|---:|
| `frontend-check` · automatic | 186.8 → 208.5 | 184.9 → 117.3 | 57.5 → 19.3 |
| `frontend-check` · array | 72.0 → 72.8 | 72.6 → 51.3 | 29.3 → 18.4 |
| `build` · automatic | 532.1 → 493.6 | 472.2 → 412.3 | 317.0 → 327.2 |
| `build` · array | 362.9 → 363.0 | 359.8 → 329.8 | 297.0 → 294.1 |

The first frontend check pays for generating and recording individual
packages as well as the graph. An application edit then reuses three of
five packages for automatic calls and one of three for `arr`. Both cases
emit the application and the shared runtime again. An exact hit reuses
the whole graph. Native builds still invoke Odin, which took 264 ms on
the automatic hit in the second run. The timings include other activity
on the machine and do not establish a speedup for every command.

For automatic calls after the edit, frontend-check emission fell from
85.4 to 2.8 ms. The package cache accounts for most of the reduction.
A profile after introducing reuse still spent 20.8 ms in emission,
including an `odin root` process and a scan of `core:fmt` for `println`.
The compiler now knows which arguments of the core printing and string
helpers accept arbitrary values. It can skip that lookup and infer a
concrete result for block expressions passed as arguments.

The remaining 92.8 ms of frontend work includes 29.5 ms reading and
resolving the program, 11.8 ms expanding macros, 11.5 ms in analysis
and 30.4 ms outside the named phases. Measure the costs of package
validation, loading and output rewriting separately before caching any
earlier representation. Reusing a generated library still requires
resolving and analyzing its declarations in the current program.

## Reusing resolved imports

26 December 2026. The same seven-sample callback benchmark compared
`870ec87d` with the compiler at `4bf25f7d` on the same machine. Each
cell shows median total time in milliseconds. A subsequent change
added validation of linked import paths. This workload uses regular
files and directories.

| Command and input | Cold before → after | Callback edit | Exact hit |
|---|---:|---:|---:|
| `frontend-check` · automatic | 190.5 → 159.5 | 113.4 → 54.8 | 19.6 → 19.7 |
| `frontend-check` · array | 73.3 → 63.4 | 49.9 → 29.3 | 17.8 → 17.9 |
| `build` · automatic | 484.0 → 440.4 | 410.9 → 340.0 | 322.3 → 315.0 |
| `build` · array | 348.3 → 333.5 | 324.2 → 300.5 | 296.5 → 289.4 |

For an automatic call, the edited frontend check spent 31.2 ms in
Kvist frontend work, down from 90.5 ms. The remaining time includes
starting the CLI, validating its inputs and saving the graph. Exact
hits already skipped the frontend and stayed near 20 ms. Odin alone
took 256.7 ms in the edited native build.

| Frontend phase after the edit | Before (ms) | After (ms) |
|---|---:|---:|
| Reading and resolution | 28.69 | 4.86 |
| Macro expansion | 11.63 | 2.23 |
| Post-expansion resolution | 2.21 | 0.34 |
| AST parsing | 1.58 | 1.71 |
| Lowering | 2.29 | 2.34 |
| Analysis | 11.22 | 5.44 |
| Emission | 2.76 | 2.91 |

The new phase breakdown also attributes 3.5 ms to package validation,
1.9 ms to loading, 0.8 ms to publication and 4.7 ms to linking. These
were previously included in unclassified frontend time. Independent
medians need not sum to the median total.

The first automatic check spent 4.9 ms saving expanded library forms
and 83.1 ms emitting Odin. After an edit the benchmark requires
`imports_reused` and still reuses three emitted packages. The root
and shared runtime are emitted again. Lifetime analysis tracks the
procedures consulted during inference within the current compilation.
It retains no analysis state between invocations.

This benchmark changes one digit in an existing procedure. Changing
imports or top-level bindings can require fresh resolution. A plain
file also has an implicit dependency on the core macros, adding a file
to the earlier discovery counts when core was previously absent.

## Editing a window adapter

The [adapter benchmark](bench_adapter_edits.py) fills a three-element
window with 10, 20, 30 and 40. An application uses the automatic `count`
and `nth` operations. A separate package implements Counted and Indexed
for the [window](rolling/window/window.kvist). Reversing its indexing
order changes only a method body. Each build starts a fresh process and
the benchmark executes the binary and checks the answer.

```sh
python3 experiments/static-extensions/bench_adapter_edits.py --samples 7
```

Median times in milliseconds at `0dde3a02`, using the same flags and
machine as the callback trial.

| Edit | Result | Imports reused | Packages reused / 7 | Frontend | Build |
|---|---:|---|---:|---:|---:|
| Count the samples | 3 | No | 0 | 136.24 | 439.12 |
| Switch to `(nth xs 0)` | 20 | No | 5 | 60.91 | 375.58 |
| Read the last sample | 40 | Yes | 5 | 31.24 | 337.45 |
| Reverse indexing in the adapter | 20 | No | 5 | 55.46 | 356.79 |
| Return to `(nth xs 0)` | 40 | Yes | 6 | 29.92 | 333.04 |
| Build again | 40 | Graph hit | 7 | 0.00 | 318.61 |

Switching to `nth` changes the required implicit names even though the
adapter already imports the collection library. This costs a fresh
resolution. The last application edit restores a previously compiled
caller, which Kvist can reuse because the adapter signature is stable.
Its answer still reflects the new indexing order. This trial covers
separate packages with a direct method call. A caller that specializes
a generic method also depends on the provider's implementation.

## Generated source and executable size

Run the same two cold builds with `--generated` to count the entire Odin
graph. This mode executes both binaries and requires each to print 9.

```sh
python3 experiments/static-extensions/bench_core_edits.py --sizes-only
```

One run at `7a24ffa2` on the machine above produced the following sizes
in bytes. Source maps are excluded. Binary size can vary slightly across
builds.

| Input | Main | Array | Collection | Data | Shared helpers | Total Odin | Executable |
|---|---:|---:|---:|---:|---:|---:|---:|
| Explicit array | 350 | 22,009 | — | — | 47 | 22,406 | 330,080 |
| Automatic | 1,546 | 23,709 | 5,587 | 122,737 | 35,870 | 189,449 | 330,800 |

The automatic version emitted 167,043 additional source bytes. Data
and the shared helpers accounted for most of the difference. The next
trial changes the library dependencies and the linked graph.

## Linking native collections

26 December 2026. Compare the current tree with the previous revision
using a clean source snapshot. The benchmark builds both experimental
compilers. Each uses its own matching standard library. The optional
`--compiler` argument supplies a prebuilt current CLI.

```sh
before=$(mktemp -d)
git archive ee0ad4d5 | tar -xf - -C "$before"
python3 experiments/static-extensions/bench_core_edits.py --compare "$before" --samples 7
python3 experiments/static-extensions/bench_core_edits.py --compare "$before" --sizes-only
```

The automatic and explicit array cases map an integer callback over
three items and sum the results. The explicit Data control calls
`data.count` on a three-element vector. All three print 9 before the
edit and 12 after it. The benchmark runs each binary and checks its
output, the cache status and import reuse. Compiler order alternates
between pairs. Each cold run starts with a fresh Kvist cache.

### Generated files

One pair of builds at `ee0ad4d5` and `be03f98c` on the machine above,
in bytes. The executable size can vary slightly between builds.

| Input | Odin before | Odin after | Executable before | Executable after |
|---|---:|---:|---:|---:|
| Automatic | 189,449 | 2,530 | 330,800 | 330,800 |
| Explicit array | 22,406 | 22,406 | 330,064 | 330,080 |
| Explicit Data | 170,621 | 138,537 | 331,696 | 331,200 |

The automatic case contains 1,548 bytes of application code, 963 bytes
of collection procedures and a 19-byte shared package. No Data helper
or array library is needed. The explicit Data case keeps the public
library and uses the same collection implementation as `kvist:coll`.

### Compilation time

Medians from seven pairs of fresh processes in milliseconds. These
timings compare `ee0ad4d5` and `351a34f7`, before the final lifetime
tests for filtering. The first three columns of measurements are total
CLI times from `--timings-json`. The last two isolate the frontend.

| Command and input | Cold | Edit | Hit | Cold frontend | Edit frontend |
|---|---:|---:|---:|---:|---:|
| Automatic check before | 154.15 | 52.85 | 19.47 | 131.06 | 29.88 |
| Automatic check after | 52.44 | 29.34 | 17.73 | 33.34 | 10.74 |
| Array check before | 63.11 | 28.84 | 17.77 | 43.27 | 9.46 |
| Array check after | 62.62 | 29.13 | 17.74 | 42.79 | 9.95 |
| Data check before | 135.31 | 45.47 | 18.74 | 112.77 | 23.46 |
| Data check after | 105.32 | 41.05 | 17.95 | 83.87 | 19.86 |
| Automatic build before | 436.16 | 337.44 | 313.17 | 130.31 | 30.31 |
| Automatic build after | 313.19 | 288.41 | 280.86 | 31.82 | 10.60 |

The automatic and explicit array checks now take about 29 ms after
an edit. Odin still runs for a build on an exact hit. These timings
measure compilation only. No runtime speedup follows from them.

### What the cache keeps

On a cold automatic build the frontend processes four packages. After
the callback edit it reuses two and emits two. The exact hit reads
three linked packages. The complete library entries remain available
when the next edit introduces a Data receiver.

The [link step](../../src/odin/kvist/package_collections.odin) runs
after the compiler has checked the full Kvist program. It emits a
smaller collection package only when it can account for the remaining
references. State, warnings or unresolved dependencies can keep the
full packages. This costs a second emission of the selected procedures
on a miss. The edit check spent 1.08 ms in package linking in this run.
The compiler also skips starting `odin root` when looking up intrinsics
or absolute package paths.

## Applications with adapters

26 December 2026. The [benchmark](bench_apps.py) builds the same
[Ledger](ledger/README.md) and [Dispatch](dispatch/README.md) sources
with two experimental compilers and their matching source libraries.
The comparison uses `7622d559` and `237abc3a` on an Apple M1 Pro with
Odin dev-2026-09:a2fb372b7. Run from the repository root.

```sh
before=$(mktemp -d)
git archive 7622d559 | tar -xf - -C "$before"
python3 experiments/static-extensions/bench_apps.py --compare "$before" --samples 7
```

Each pair starts with fresh caches. The script alternates compiler order,
builds the application, changes a private helper, then builds again with
no further edits. In Ledger, a tie between two invoices breaks in the
opposite order. In Dispatch, a parcel that fits exactly no longer qualifies.
The script checks the entire output of every executable, verifies the cache
status and compares all generated Odin files between the edit and the hit.

Medians in milliseconds over seven trials per row. Emission is part of
the frontend. Total includes the Odin process even on a graph hit.
Package counts show reused and emitted packages in that order.

| Application | Build | Packages | Odin bytes | Emission before → after | Frontend before → after | Total before → after |
|---|---|---:|---:|---:|---:|---:|
| Ledger | cold | 0 / 14 | 251,581 | 171.2 → 155.4 | 258.4 → 244.1 | 608.4 → 600.9 |
| Ledger | edit | 12 / 2 | 251,581 | 21.3 → 21.2 | 104.3 → 107.0 | 445.7 → 453.4 |
| Ledger | hit | 14 / 0 | 251,581 | — | — | 353.2 → 354.8 |
| Dispatch | cold | 0 / 10 | 243,993 | 162.8 → 146.0 | 242.1 → 226.6 | 584.5 → 569.0 |
| Dispatch | edit | 8 / 2 | 243,992 | 9.9 → 10.3 | 86.5 → 87.5 | 421.4 → 428.9 |
| Dispatch | hit | 10 / 0 | 243,992 | — | — | 348.7 → 351.3 |

### Source of the change

Signature lookup used to scan the same Odin source files once for each
requested procedure. The [emitter](../../src/odin/kvist/emit_calls.odin)
now indexes raw signatures on demand within a single compilation. It still
qualifies types separately for each import and preserves first-match order.

A separate instrumented comparison isolated the signature index. For
Ledger, file reads for these lookups fell from 203 to 81 and bytes read
from 2,912,910 to 878,384. For Dispatch the counts fell from 188 to 74
and bytes from 2,678,950 to 725,389. Generated Odin and source maps
matched byte for byte. Those counts describe signature lookup alone.

Cold emission fell by 9.3% for Ledger and 10.3% for Dispatch. The
corresponding reductions in total build time were 1.2% and 2.7%.
A private edit still resolves imports and emits two packages. Total
time after an edit increased by 7.7 ms and 7.5 ms respectively. Macro
expansion rose by about 1–2 ms in each case. The measurements do not
establish a cause for the entire difference. An exact hit avoids the
frontend entirely. These are build times, with no runtime speed claim.

Both versions report eight conservative `KVO008` ownership warnings for
Ledger and nine for Dispatch. Seven sites are in the EDN reader. Each
entry point calls `edn.try-read-file`, and Dispatch also reports the
mixed return paths of `plan.dispatch`. The memory-tracked application
tests exercise successful reads, parse failures and invalid manifests.

## Private package edits

26 December 2026. The [same two applications](#applications-with-adapters)
run on the same machine with Odin dev-2026-09:a2fb372b7. The baseline
is `fe865f9a`, and the new compiler and library are at `c94bc9fa`.
Each compiler uses its own standard library. The script alternates
compiler order, checks all 84 program transcripts and compares emitted
Odin for the edited build and its exact hit. Run from the repository root.

```sh
before=$(mktemp -d)
git archive fe865f9a | tar -xf - -C "$before"
python3 experiments/static-extensions/bench_apps.py --compare "$before" --samples 7
```

Medians of seven trials, in milliseconds. Package counts give reused
and emitted packages in that order. Total time includes Odin.

| Application | Build | Packages | Odin bytes before → after | Frontend before → after | Total before → after |
|---|---|---|---:|---:|---:|
| Ledger | cold | 0 / 14 | 251,581 → 252,983 | 243.9 → 246.8 | 594.0 → 601.4 |
| Ledger | edit | 12 / 2 | 251,581 → 252,983 | 108.5 → 73.6 | 461.1 → 429.9 |
| Ledger | hit | 14 / 0 | 251,581 → 252,983 | 0.0 → 0.0 | 360.3 → 360.3 |
| Dispatch | cold | 0 / 10 | 243,993 → 245,302 | 225.4 → 227.6 | 573.7 → 578.7 |
| Dispatch | edit | 8 / 2 | 243,992 → 245,301 | 88.6 → 57.1 | 436.7 → 403.1 |
| Dispatch | hit | 10 / 0 | 243,992 → 245,301 | 0.0 → 0.0 | 360.2 → 356.0 |

The edit reuses imports in both applications. Frontend time fell by
32.2% in Ledger and 35.6% in Dispatch. Reading and resolution fell
from 25.6 to 9.5 ms and from 22.9 to 8.2 ms respectively. Macro
expansion fell from about 14 ms to 2.5 ms. Each edit still emits
two packages. Total build time fell by 6.8% and 7.7%.

Cold builds took 7.4 and 5.0 ms longer in this sample. The two
applications gained about 1.4 and 1.3 kB of generated Odin. The
native-only core example still emits 2,530 bytes across three packages.
These comparisons cover the entire compiler and library change.
They measure build time and give no estimate of runtime performance.
The [ownership checks](../../docs/implementation-results-2026-12-25.md#static-collections-in-existing-applications)
explain the drop from eight and nine warnings to zero.

### What can be reused

When one local file changes in a single-file package of ordinary
procedures, the [import snapshot](../../src/odin/kvist/import_snapshot.odin)
can reuse the declarations around that package. The compiler reparses
and rewrites the entire edited file, including public procedures whose
source positions may have moved. It re-expands the changed package
at the original point in the macro name sequence. The number of names
consumed must still agree with the start of the next package.

The snapshot stays unchanged between successive private edits. A second
changed file, modified public code, changed imports or a changed implicit
core binding causes full resolution. A linked path keeps content hashes
in the import key. Files defining macros or iterators cannot use this
partial replacement. The complete program cache always checks content.

The [application check](verify_native.py) compares all generated packages
and source maps against clean builds after editing a private helper,
moving public declarations down a line, and renaming an import alias.
It compares diagnostics for a moved, invalid return in an unused private
function, then checks that repairing the function permits reuse again.
The [macro check](../../tests/compiler_import_edit_test.odin) places calls
that generate names on both sides of the changed package.
