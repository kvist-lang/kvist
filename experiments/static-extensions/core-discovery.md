# Cost of discovering automatic collection dependencies

26 December 2026 · Baseline at `4a59ed26` on an Apple M1 Pro, macOS arm64,
Odin dev-2026-09:a2fb372b7. Run the [benchmark](bench_core_discovery.py)
from the repository root.

```sh
python3 experiments/static-extensions/bench_core_discovery.py --samples 9
python3 experiments/static-extensions/bench_core_discovery.py --samples 3 --command build
```

The script builds both CLIs with Odin's default build flags. Each pair runs
two separate processes with one fresh Kvist cache. Both the output and
fingerprint caches must miss, then hit. Compiler order alternates between
pairs. The OS file cache stays warm. The numbers below are medians from
`--timings-json` in milliseconds. Other work ran concurrently, so treat
small timing differences as estimates. The counts and cache status are
more reliable.

## Frontend check

Each pair of columns shows default / experimental. Only the experimental
compiler supports the unqualified eager calls. The explicit `arr` program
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
