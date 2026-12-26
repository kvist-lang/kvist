# Testing Kvist with several Odin versions

Keep the August CI pin for now. On macOS arm64 the December Homebrew
build is a working candidate for the next round of tests. The LLVM
library in the official December macOS archive still fails the mandatory
REPL integration check. Record the distribution and LLVM version when
comparing results.

## Local comparison

The [matrix script](../scripts/test_odin_matrix.py) uses trusted local
executables on macOS or Linux. It archives one committed Kvist revision
once, then extracts it into a fresh directory at the same path for each
compiler. Uncommitted changes are excluded. It never downloads tools,
installs packages or replaces the CLI in the checkout.

```sh
python3 scripts/test_odin_matrix.py --nrepl \
  /path/to/pin/odin /path/to/candidate/odin /path/to/pin/odin
```

Pass `--revision` to select a commit, `--release` for a CLI built with
`-o:speed` or `--full` for the entire compiler test suite. The default
build and the REPL tests treat Odin warnings as errors. Each compiler
runs in sequence. A failed check stops its configuration, the next
compiler still runs and any failure makes the overall command fail.
Repeating the first path checks a fresh rebuild after switching back.

Each configuration has a private temporary directory and cache. A PATH
wrapper records Odin invocations. The harness checks that Kvist builds
the emitted hello program through that wrapper. It removes other Odin
directories from PATH and clears inherited root and LLVM overrides.
The mandatory integration check specifically looks for LLVM from the
selected Odin toolchain. Ordinary REPL execution can use a fallback.

One deliberate exception to cache isolation exercises the invoice
program across toolchain changes. The script compiles it twice against
a shared cache and once with caching disabled. It compares all generated
files and source maps within each configuration, requires a hit on the
second run and reports the first lookup separately.

## Results on 26 December 2026

Kvist `dd644bcb`, macOS 15.5 arm64, Apple M1 Pro. The
[previous trial](odin-compatibility-2026-12-25.md) recorded the
unquoting incompatibility and the original worker lifetime warnings.

| Distribution | Embedded revision | Backend | REPL | Mandatory LLVM |
|---|---|---|---:|---:|
| [August archive](https://github.com/odin-lang/Odin/releases/tag/dev-2026-08) | `dev-2026-08-nightly:902106f` | 20.1.8 | 18/18 | 17/18 |
| September Homebrew | `dev-2026-09:a2fb372b7` | 22.1.8 | 18/18 | 18/18 |
| [December archive](https://github.com/odin-lang/Odin/releases/tag/dev-2026-12) | `dev-2026-12-nightly:709b1cf` | 20.1.8 | 18/18 | 17/18 |
| [December Homebrew](https://formulae.brew.sh/formula/odin) | `dev-2026-12:709b1cf51` | 22.1.8 | 18/18 | 18/18 |

Download digests matched the GitHub release metadata and Homebrew's
[formula metadata](https://formulae.brew.sh/api/formula/odin.json).

| macOS arm64 asset | SHA-256 |
|---|---|
| August release | `941b3bf1d930908a63214df7b3ebeff955ef33c20d3c123b417526fa2caf3205` |
| December release | `bb143e9cfcab34212fe431d40d8b728d75e6d1fd6491d7c0fa91cf97e07ec1fe` |
| December Sequoia bottle | `990a1d0353bba4d46dc0b52166564bc51e45df18ae6ba18dcc9d21c3a739309e` |

For the isolated trial the wrapper pointed to a temporary Cellar, the
Mach-O load command pointed to the existing Homebrew LLVM 22 library
and the relocated executable received an ad hoc signature. The system
installation was unchanged.

### REPL history

The December compiler warned about retaining a pointer to a local worker.
The [regression test](../src/odin/kvist_repl/runtime_test.odin) exposed
a functional bug. Worker A stored 17 and worker B stored 91. Reading
`*1` from A returned 91 through both the execution plan and native history
adapter. The [runtime](../src/odin/kvist_repl/runtime.odin) now selects the
reader for the duration of the synchronous call on that thread and
restores the previous reader on return. Nested calls preserve the outer
worker. The test also checks that no worker remains selected afterwards.

The [LLVM loader](../src/odin/kvist_repl/incremental_llvm.odin)
requires `LLVMParseIRInContext2` and
`LLVMOrcCreateNewThreadSafeContextFromLLVMContext`. Inspection with
`nm -gU` confirmed that both are absent from each archived LLVM 20
library and present in the Homebrew LLVM 22 library. A passing ordinary
REPL test suite alone therefore provides insufficient evidence for
upgrading the pin.

### Running the checks

These runs used `--nrepl` and the default debug CLI. The Homebrew run
started with December and returned to the installed September compiler.
The release archive run used August, December and then August again.
Each configuration passed eight focused compiler tests, 29 CLI tests
and 265 memory-tracked Kvist tests with one test thread. The ownership
transfer fixtures produced the same seven KVO008 warnings. Each
toolchain change produced a cache miss, followed by a hit. Generated
files matched the uncached version in the same configuration.

Both Homebrew builds passed the full focused run. The official August
archive failed mandatory LLVM discovery. The December archive stopped
at nREPL. Running mandatory LLVM discovery separately with the December
archive reproduced the same failure as August. Switching back to August
reproduced the expected outputs but hit a second intermittent nREPL
failure. See the follow-up below.

For an additional optimization check, the December Homebrew compiler
passed all 18 mandatory REPL tests with
`-o:speed`, `-warnings-as-errors` and three test threads.

The focused set includes unquoting borrowed, escaped and invalid strings,
structs, SOA, sorting with captured callbacks, the Odin root cache, REPL
planning and reload discovery. The six executable examples cover hello,
a package tour, SOA mutation, sorting order totals and two encoding
examples. The JSONL check changes a function in a live REPL and verifies
that the result changes from 11 to 110. The nREPL adapter runs separately.

A first harness run lost the CLI after `odin test src/cli/kvist`.
Odin reused the path `./kvist` for its test executable and removed it
afterwards. The script now supplies a distinct output path. The
single-command failure check also used an unsuccessful executable and a
missing path. Both configurations were reported and the script exited
with status 1.

### Sequential requests and overlapping evaluations

On the December archive, `(+ adapter-value 2)` immediately after defining
`adapter-value` did not return the expected 42. Two isolated retries
passed. On the August rollback a completion request received no
completions. Neither original response was retained.

The adapter could acknowledge a request with `done` while its handler
was still exiting. A subsequent request then saw a running thread and
received `server-busy`. A scratch copy delayed handler exit by 100 ms
after sending the final frame. The [adapter test](../scripts/test_nrepl.py)
reproduced the failure and captured the `server-busy` reply. With the
same delay, the [fix](../src/cli/kvist/nrepl.odin) passed. The handler
publishes completion before sending its terminal reply and the reader
joins it before reusing its state. A genuinely overlapping evaluation
still receives `server-busy`. The
[unit test](../src/cli/kvist/nrepl_lifecycle_test.odin) checks the
transition without a timer.

After `736c48a3`, all four distributions passed the 30 CLI tests with
warnings treated as errors and the standalone nREPL adapter check,
including interrupts and the busy response for an overlapping evaluation.
The CLI test executable must be placed in the checkout root or have an
explicit library root. A separate run with the binary in a temporary
directory and no library root failed six package-discovery tests before
the output path was corrected.

### Remaining checks

Keep [promotion](implementation-plan.md#odin-compatibility) separate from
this focused comparison. Check the release build, full compiler suite,
editor integrations, installer and pinned consumers under the candidate.
Repeat on Linux and run the existing Windows subset. Decide how to supply
the required LLVM API in CI before changing pins. No global toolchain or
workflow configuration changed in this trial.
