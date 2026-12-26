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

The first optimization to check is skipping implicit dependencies only
where the scanner can rule out eager calls. Keep macro expansion, imported
packages and future evaluation forms covered by cache invalidation tests.
Then profile the eager frontend separately. In the experimental frontend
check its 144.48 ms cold phase exceeded explicit arr's 48.52 ms even
though discovery took 2.43 ms for both.
