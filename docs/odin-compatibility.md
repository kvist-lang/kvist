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

## Cross-compilation and experiments

Repeat `--target` to check multiple systems with a single host CLI. Add
`--cross-only` to skip the native test suites, including mandatory LLVM
discovery. This mode still builds and runs the host CLI to generate the
Odin packages. It requires at least one target and rejects `--full` and
`--nrepl`.

```sh
python3 scripts/test_odin_matrix.py --cross-only \
  --target linux_amd64 --target linux_arm64 --target windows_amd64 \
  --target darwin_amd64 --target darwin_arm64 \
  /path/to/pin/odin /path/to/candidate/odin
```

For each target the harness builds the CLI and the generated orders
report as separate single-module objects, checks the compiler test
package with `odin check` and treats warnings as errors. It inspects
each ELF, Mach-O or COFF header to catch a wrong output architecture.
This exercises code generation without a target linker or SDK. Linking,
execution and platform-specific library discovery need separate checks.

Repeat the command with `--experimental` to enable derivation, build-call,
static extensions, macro hygiene and exhaustive enum cases together. The target checks now also
build the record and enum example and the generated integer functions. For native tests use the
same option with the normal matrix command.

```sh
python3 scripts/test_odin_matrix.py --experimental --release --nrepl \
  /path/to/odin
```

The five defines apply to the CLI, its tests and the compiler tests.
The native run checks both derived programs and adds eight tracked
Kvist suites for collection extensions, protocol overloads, record
conversion, build-time dependencies, string operations, macro hygiene,
interpolated bindings and exhaustive cases. The default configuration keeps all
experiments off.

## Results on 27 December 2026

Kvist `59250def`, macOS 15.5 arm64 host. The August and December release
archives and September Homebrew installation have the revisions and LLVM
versions listed below. All five targets above passed the object and
type checks in both configurations with each compiler. The release
archives matched the recorded SHA-256 digests. Separate negative checks
rejected mismatched object architectures and a truncated COFF header.

The September Homebrew compiler also passed the native experimental
run with `--release --nrepl`. The optimized CLI ran seven examples,
the JSONL redefinition and cache checks and the nREPL adapter. Eight
focused compiler tests, 31 CLI tests, 265 standard and 17 experimental
memory-tracked Kvist tests passed. The ownership fixtures emitted their
seven expected KVO008 warnings. The ordinary and mandatory LLVM runs
each passed all 18 REPL tests. Only the CLI used `-o:speed`.

With September Homebrew, Kvist `fa64da22` passed all five experimental
target checks again after adding the integer example and separating
generated package directories. A native experimental run of `9ca28b24`
passed the eight examples, cache and REPL edits, nREPL, eight focused
compiler tests, 31 CLI tests, 265 standard and 23 experimental tracked
Kvist tests and both 18-test REPL runs. These follow-up runs used the
debug CLI.

### Native generations on macOS

At `c8774500` the September debug and December Homebrew release builds
passed all five experimental target checks, the eight examples, cache
checks, nREPL, 8 focused compiler tests, 31 CLI tests, 265 standard and
42 experimental tracked tests and both 18-test REPL runs. Both used
LLVM 22.1.8 on macOS 15.5 arm64. The full December compiler suite then
exposed two issues that these shorter runs missed.

1. Odin rejected `transmute(rawptr)` on unspecialized procedures imported
   through `kvist:arr`. The REPL already filtered generic declarations
   in the session. [Context registration](../src/odin/kvist/emit_program.odin)
   now applies the same eligibility test. Concrete functions still get
   runtime slots. Generic definitions remain available for specialization.
2. A minimal Odin host loading distinct copies of a library importing
   `core:os` exhausted the eight thread-local cleaner slots on load eight.
   `nm -m` showed a weak external table in the executable and each
   library. Darwin merged their storage. Passing `-use-single-module`
   to the [library build](../src/cli/kvist/reload_execution.odin) kept each
   table local. Both Odins then loaded 13 actual REPL generations with
   the expected ABI. Darwin's native artifact cache moved to version 2
   to avoid loading libraries built with the previous flags.

The same issue affected [reload_step_demo](../examples/reload/reload_step_demo/).
The generated host had invalid Odin field declarations. After fixing them,
the unmodified December library build stopped at generation eight. Using
the REPL's Darwin linker settings for reload modules too, both versions
preserved state through 14 generations. September also needs the existing
entry point alias. A live rebuild exposed a separate race. Removing the
previous module before renaming its replacement let the host observe a
missing file. Publication now replaces the old module in one rename.

The native matrix now exercises 12 distinct native expressions in one
REPL with a generic context and links both the reload module and host.
The five cross-compilation checks still stop at object files.

### Imported callbacks with December Odin

After the runtime fixes, one of 1,207 compiler tests still failed with
December Homebrew. Its `core:slice` declares `sort_by` as a group with
a runtime member and a conditional constant member. It also makes
`stable_sort_by` an alias of that group. September uses two procedures.
Kvist had stopped diagnosing a `proc(string, string) -> bool` argument
passed with an integer slice.

The [import reader](../src/odin/kvist/emit_calls.odin) follows simple
package-local aliases and compares the parameter types of every member
before applying context to a call. The conditional member participates
regardless of the host optimization mode. An unresolved member, alias
cycle or disagreement leaves the call to Odin. The focused matrix now
includes both the [real callback errors and a two-file fixture](../tests/compiler_imports_test.odin)
covering both member orders with and without the directory cache.

### Verification after the fixes

With source revision `20f66c6b`, both the default build on December
Homebrew and the five-flag build on September Homebrew passed all 1,208
compiler tests and 31 CLI tests with warnings treated as errors.
Feature-specific tests can return early in default builds. The optimized
December CLI with all five flags also passed the expanded native matrix.
This included 10 focused compiler tests, 31 CLI tests, 265 standard and
42 experimental tracked tests, the 12-generation REPL check, reload
linking, the nREPL adapter and both 18-test REPL runs.

The last five-target run used `b705655c` with December Homebrew and all
flags before the callback reader change. Native Windows execution and
the official archive's LLVM compatibility remain open.

### Linux execution

A separate smoke test used the December macOS compiler to generate
Linux arm64 objects. Host LLD linked them with Ubuntu 24.04.5 libraries
and a temporary AArch64 startup stub calling `__libc_start_main`.
The resulting CLIs ran on LinuxKit 5.10.76 arm64 in an offline Ubuntu
container. The default CLI emitted hello and the orders report. The
experimental CLI emitted the derived record and enum program. After the
same host build and link step, all three executables ran on Linux arm64
and printed the expected results (`hello from kvist`, four lines of
`922`, and `{:id 7 :name "Ada"}` followed by `Write`). This manual check
leaves the native Linux toolchain and installer to qualify separately.

On Ubuntu 24.04.4 amd64 under QEMU, the August pin built the default
CLI and the December archive built the experimental CLI. The
[December Linux amd64 archive](https://github.com/odin-lang/Odin/releases/tag/dev-2026-12)
matched SHA-256 `ba6a84b22abf05827792352b859a573ddca5c25c7fd1743ca9194609b11fec01`.
The December CLI emitted the hello and derived packages and a separate
`odin run` produced the expected outputs. Both CLIs failed to start Odin
from `kvist run`. The December ordinary REPL suite passed 17/18 with
the same process failure during toolchain discovery.

An isolated August Odin program reproduced `os.process_exec` returning
`Unsupported` even for `/bin/echo`. A direct `linux.pidfd_open` on the
current PID returned `ENOSYS` under this emulator. The arm64 probe on
the same kernel succeeded on both calls. Use a Linux runner with working
process handles to assess REPL and LLVM compatibility.

### 32-bit limits

With September Odin, `odin check src/cli/kvist -target:linux_i386` and
the equivalent Windows i386 check both rejected the f64 bit pattern
`4609434218613702656` assigned to an `int` in the
[REPL plan tests](../src/odin/kvist_repl_plan/plan_test.odin).
Windows i386 also warned that thread-local storage is disabled. The
[plan emitter](../src/odin/kvist/semantic_expr.odin) also converts the
64-bit float representation to a host `int` for `Push_F64`. A native
32-bit CLI would need a lossless operand before enabling that path.
The matrix currently covers 64-bit targets only. The separate
[build-time integer check](../experiments/buildtime/README.md#target-integer-width)
uses a 64-bit CLI and checks generated code for Linux i386 and amd64.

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
this focused comparison. Check the remaining editor integrations, installer and pinned consumers
under the candidate.
Repeat on Linux and run the existing Windows subset. Decide how to supply
the required LLVM API in CI before changing pins. No global toolchain or
workflow configuration changed in this trial.
