# Testing Kvist with several Odin versions

Keep the August CI pin. The [incremental REPL](#llvm-discovery-on-macos)
now works with both the macOS August archive (LLVM 20) and the
September Homebrew build (LLVM 22). The [Linux arm64 archive](#linux-arm64-with-a-system-llvm)
needs a separate shared library for incremental execution.
Record the distribution and LLVM version when comparing results.

## Results on 2 January 2027

The [conditional expiry change](review-2027-01-01.md#conditional-expiry-through-helpers)
at `da1fa249` passed 1,791 tests in each of the standard and six-flag
builds with September Homebrew Odin on macOS 15.5 arm64. Linux and
Windows amd64 checks used cross-compilation only.

Two full matrix runs passed, including the REPL and nREPL checks.

| Odin and configuration | Focused compiler tests | CLI tests | Tracked suites |
| --- | ---: | ---: | --- |
| August archive, standard | 414 | 33 | 62 standard |
| September Homebrew, all six flags | 432 | 33 | 62 standard and 39 experimental |

The August archive (`902106f`, LLVM 20.1.8) passed 432 focused compiler
tests, 33 CLI tests and 62 tracked standard suites with all six flags.
The experimental `open-transforms` test stopped in Odin's
`src/name_canonicalization.cpp(709)` with `Panic: weird entity` naming a
generated local procedure. The particular procedure varied between runs.

To isolate the failure, build the CLI at `b3478901` and `da1fa249` with
the August compiler and the six flags in
[`EXPERIMENTAL_FLAGS`](../scripts/test_odin_matrix.py). Run both binaries
from the same source directory with separate caches and the same library.
Select the desired Odin installation using `PATH`.

```sh
kvist test experiments/open-transforms/main.kvist \
  --track-memory --ownership-audit --generated "$out/app.odin"
```

Both revisions reproduced the panic on August. September Homebrew
(`a2fb372b7`, LLVM 22.1.8) passed all 64 tests with each binary.
With matching output basenames, the 19 generated Odin files were
byte-identical between Kvist revisions. Keep the August experimental
configuration unqualified.

## Results on 31 December 2026

The candidate `bba8a185` and the next review have separate results.
The macOS host was an M1 Pro running Sequoia 15.5. The Linux runs used
native arm64 Odin in Ubuntu 24.04.5 under LinuxKit with Clang installed.
These checks do not cover a native Windows or Linux amd64 runner.

| Kvist | Host and distribution | Result |
| --- | --- | --- |
| `bba8a185` | macOS, Homebrew September `a2fb372b7`, LLVM 22.1.8 | Installation, 1,612 compiler tests, 33 CLI tests, 51 tracked suites, nREPL and both REPL configurations passed. |
| `1a52d1cd` | macOS, Homebrew September | 1,616 compiler tests, 33 CLI tests, 53 tracked suites, nREPL and both REPL configurations passed. |
| `76e112f2` | macOS, Homebrew September | After the inline reducer change, installation, 237 focused compiler tests, 33 CLI tests, 53 tracked suites, nREPL and both REPL configurations passed. |
| `76e112f2` | Linux, December 12a archive | With a single-module CLI, the skip case printed `2`, the billing report matched and all 55 tracked tests passed across transform exits, steps, optional maps and the grouped pipeline. |
| `bba8a185` | macOS, August archive `902106f`, LLVM 20.1.8 | Installation, 231 focused compiler tests and 33 CLI tests passed. The backend stopped on `collection-contracts/pipeline` in the matrix and three direct runs. |
| `bba8a185` | Linux, August archive `902106f`, LLVM 20.1.8 | Installation passed. The backend stopped on `examples/collections/frost-spells.kvist`. |
| `8e6e42ec` | macOS, August archive | The six library step tests, two optional map tests and billing example passed. The pipeline failure persisted. |
| `8e6e42ec` | Linux, August archive | The optimized installation passed, including both new suites, lookup of the installed `xf.step` macro and the billing report. |
| `8e6e42ec` | Linux, December 12a archive `0cb00f8`, LLVM 20.1.8 | A single-module CLI printed `5` for the static overload and the expected three billing lines. All 6 step, 2 optional map and 13 pipeline tests passed with tracked memory. |

With the December Homebrew bottle on macOS, the five-switch build of
`8e6e42ec` passed the static callback control, 250 focused compiler tests,
33 CLI tests and all 53 standard suites. Object checks passed for Linux
amd64, arm64 and i386, Windows amd64 and Darwin amd64. The expanded
run then stopped in the experimental `open-transforms` suite. Odin
reported a missing local procedure in `llvm_backend_general.cpp(4577)`.
Three single-module attempts on the generated suite from `1a52d1cd`
also failed. This prevents qualifying that distribution for the full
experimental configuration.

Both August stops reported `src/llvm_backend_const.cpp(2093)` and
`values[i] == nullptr`. In separate runs, both August archives and the
December Linux archive passed the 18 ordinary REPL tests and failed
only `incremental_llvm_uses_the_installed_odin_toolchain` when LLVM
discovery was mandatory. The ordinary REPL can use a fallback.

Single-module compilation is insufficient for August. Three successive
single-module builds of the macOS pipeline control each failed a runtime
assertion. In one case the reader made six pulls and reached invalid input
after the writer should have stopped it at four pulls. Linux reported invalid LLVM indices on the
same suite. Keep the execution checks alongside the object checks.

On Linux arm64, a default December debug build at `bba8a185` failed at
link time. The linker reported a thread-local definition of
`kvist::active_derivation` and a non-thread-local reference from another
object. The following build worked on both revisions and also ran the
frost example on the candidate.

```sh
odin build src/cli/kvist -use-single-module -warnings-as-errors -out:./kvist
./kvist run examples/collections/frost-spells.kvist
./kvist test experiments/collection-contracts/pipeline/main.kvist --track-memory --ownership-audit
```

A pin change needs a distribution with a working native build, these
application checks and mandatory LLVM discovery on the intended runners.
Keep the August and December failures visible until that combination
is verified.

### Local integration on 31 December

Homebrew September on macOS arm64 passed both configurations at
`4760c689`. The standard build ran 253 focused compiler tests and
the expanded build ran 268. Both passed 33 CLI tests, 55 tracked suites,
nREPL and mandatory LLVM discovery. The expanded build also passed 39
experimental suites. The eight API suites from Vev `49dd60de` passed
all 47 tests with memory tracking in both ordinary and optimized builds.

### Local reduction types on the August compiler

At `4760c689`, [the emitter](../src/odin/kvist/emit_reduction_transforms.odin)
gives each reduction state a distinct name using a counter and the
emitted package ID. On macOS arm64, the August, September and December
12a compilers each passed three runs of all 13 tracked pipeline tests
and produced the same four lines for `frost-spells`. The August build
also emitted the expected object headers for that example on Linux
arm64 and amd64, Windows amd64 and Darwin amd64. Execution was on
macOS arm64 only.

This control reproduces the August failure without Kvist. Place the
two files in a new directory and run `odin run .`.

```odin
// fold/fold.odin
package fold
step :: proc(f: proc(^$T) -> int, s: ^T) -> int { return f(s) }
```

```odin
// main.odin
package main
import "fold"
reduce :: proc(ptr: ^$T) -> int {
    return (proc(p: ^T) -> int {
        State :: struct { n: int, weight: int, other: ^T }
        read :: proc(s: ^State) -> int { return s.n + s.other.value }
        s := State{10, 0, p}
        return fold.step(read, &s)
    })(ptr)
}
main :: proc() {
    x := (proc() -> int {
        State :: struct { value: int }
        s := State{32}
        return reduce(&s)
    })()
    assert(x == 42)
}
```

August `902106f` fails at `llvm_backend_const.cpp(2093)` with
`values[i] == nullptr`. Renaming the three uses of `State` inside
`reduce` to `Inner` makes the program pass. September `a2fb372b7`
passes both versions.

### LLVM discovery on macOS

At `4760c689`, only mandatory LLVM discovery failed on the August
macOS archive. At `90e44b49`, the [REPL](../src/odin/kvist_repl/incremental_llvm.odin)
selects the context and parser APIs by exported symbols. LLVM 20 lends
the parser a context owned by ORC and consumes the IR buffer even on
failure. LLVM 22 can wrap a context and leave buffer cleanup to the
caller. The mandatory test rejects malformed IR, then compiles and
runs two definitions through the selected library.

The macOS archive stores LLVM under `libs` and links zstd relative to
the executable. Kvist adds that directory to the worker's fallback
search path before launch. The worker reports JIT availability to
the controller. Running `kvist repl` needs no shell setup. The
[comparison script](../scripts/test_odin_matrix.py) also exercises
the normal CLI and verifies both definitions use `incremental-native`.
For a standalone test executable, supply the loader path at launch.

```sh
root=$(odin root)
DYLD_FALLBACK_LIBRARY_PATH="${DYLD_FALLBACK_LIBRARY_PATH:+$DYLD_FALLBACK_LIBRARY_PATH:}$root/libs" \
  KVIST_TEST_REQUIRE_ODIN_LLVM=1 "$root/odin" test src/odin/kvist_repl \
  -warnings-as-errors -define:ODIN_TEST_THREADS=1
```

| macOS arm64 at `90e44b49` | Result |
| --- | --- |
| August archive, standard | 253 focused compiler tests, 33 CLI tests, 55 tracked suites, nREPL and both REPL runs passed. All 15 additional CLI REPL tests passed. |
| September Homebrew, expanded | 268 focused compiler tests, 33 CLI tests, 55 standard and 39 experimental suites, nREPL and both REPL runs passed. |
| December 12a archive | All 18 tests passed with mandatory discovery. |

The August cross-compilation checks passed for Linux arm64 and amd64,
Windows amd64 and Darwin amd64. They check object files only.

### Linux arm64 with a system LLVM

The August arm64 archive contains a statically linked compiler and no
shared LLVM library. Mandatory discovery of Odin's own library still
fails on the unmodified archive. For an ordinary REPL, the Ubuntu
24.04.5 arm64 package `libllvm20` provides a compatible library.
To select it explicitly in that environment, run

```sh
KVIST_LLVM_LIBRARY=/usr/lib/aarch64-linux-gnu/libLLVM.so.20.1 \
  ./kvist repl examples/language/hello.kvist
```

At `90e44b49` all 18 ordinary REPL tests passed in a Linux arm64
container with that setting. The CLI executed two incremental definitions
returning 28 and 42. The frost example and 13 tracked pipeline tests
also passed. A separate macOS control with LLVM unavailable used
`native-compile` and returned the same result.

## Overloads with constant callbacks

The [entity update control](../experiments/static-extensions/overloaded-callback/main.kvist)
reduces a Vev operation to `(change 2 add 3)`. It should print `5`. The
following standalone Odin reproduces the same behavior without Kvist.

```odin
package main
import "core:fmt"
num  :: proc(n: int,  $op: proc(n: int,  x: $A) -> int,  x: A) -> int  { return op(n, x) }
flag :: proc(b: bool, $op: proc(b: bool, x: $A) -> bool, x: A) -> bool { return op(b, x) }
change :: proc{num, flag}
add :: proc(n: int, x: int) -> int { return n + x }
main :: proc() { fmt.println(change(2, add, 3)) }
```

On macOS arm64, both programs fail in the unselected `flag` member
with Odin `902106f` and `a2fb372b7`. The diagnostic is
`A parameter must be a valid constant type, got invalid type`. Both
print `5` with `0cb00f889`. A direct call to `num` preserves static
specialization on the older toolchains. Use `op:` in both members
when a runtime callback is acceptable.

Run `./kvist run experiments/static-extensions/overloaded-callback/main.kvist`
to check this case alone. Include `--require-static-overloads` when
qualifying a future Odin upgrade with `scripts/test_odin_matrix.py`.
This check requires native execution. The existing August pin cannot
satisfy it.

## Forwarding constant procedures

On 27 December, Homebrew Odin `dev-2026-09:a2fb372b7` on macOS arm64
could reuse a constant callback from a different specialization. This
standalone Odin program should print `1 2 2`. We observed both `1 1 2`
and `2 2 2` across builds. Optimization alone did not fix it.

```odin
package main
import "core:fmt"

call :: proc(s: ^$S, $f: proc(^S) -> int) -> int { return f(s) }
forward :: proc(s: ^$S, $f: proc(^S) -> int) -> int { return call(s, f) }
one :: proc(s: ^int) -> int { return 1 }
two :: proc(s: ^int) -> int { return 2 }

main :: proc() {
    x := 0
    fmt.println(forward(&x, one), forward(&x, two), call(&x, two))
}
```

For direct calls forwarding a constant procedure parameter to another
constant procedure parameter, [Kvist](../src/odin/kvist/emit_static_forwarding.odin)
emits a local nominal type for each forwarded parameter. A private copy
of the callee takes those types as compile-time arguments. This distinguishes
specializations with identical input types. The public signatures and runtime
arguments stay unchanged. [Code generation tests](../tests/compiler_static_forwarding_test.odin)
check which arguments need tags. [Core tests](../examples/coverage/packages/core-collection-tests.kvist)
exercise opposite predicates and combinations of local and forwarded
functions. Recheck the standalone program before retiring this workaround.

A separate limitation concerns recursion. A non-tail call of the form
`(+ 1 (nested s f (- depth 1)))` that forwards a procedure's own `$f`
back into itself stalled the checker on this toolchain. The equivalent
Odin control also failed to finish within a bounded check. Use an
ordinary typed parameter `f: (fn [n: ^int] -> int)` for that pattern.
The core tests exercise this form. No claim is made about other releases.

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
The mandatory integration check loads LLVM from the selected Odin
toolchain. On macOS with bundled libraries, it invokes the selected
compiler directly because the shell wrapper clears loader variables.
Ordinary REPL execution can use a fallback.

One deliberate exception to cache isolation exercises the invoice
program across toolchain changes. The script compiles it twice against
a shared cache and once with caching disabled. It compares all generated
files and source maps within each configuration, requires a hit on the
second run and reports the first lookup separately.

## Checking an installation

Run `./scripts/test_install.sh` to test the current working tree. To
repeat the check from a committed archive with a particular Odin, use

```sh
python3 scripts/test_odin_matrix.py --installed --nrepl /path/to/odin
```

This builds a standard optimized installation with a space in the
prefix. A consumer outside the source tree runs the Data, core,
transform, map and ownership examples without `KVIST_ROOT`. Lookup
must point into the installed library. The script also checks the
source location of an invalid borrow and compares anchored, single
file and directory package selection. Each run uses a temporary
directory and removes its installation afterwards. Use `--installed`
with the native standard configuration only.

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
  --target linux_i386 --target windows_i386 \
  /path/to/pin/odin /path/to/candidate/odin
```

For each target the harness builds the CLI and the generated orders
report as separate single-module objects, checks the compiler test
package with `odin check` and treats warnings as errors. It inspects
each ELF, Mach-O or COFF header to catch a wrong output architecture.
This exercises code generation without a target linker or SDK. Linking,
execution and platform-specific library discovery need separate checks.

The native matrix runs the [exhaustive enum case suite](../experiments/exhaustive-case/main.kvist),
[native pattern comparison](../experiments/native-match/README.md),
[native map tests](../experiments/core-foundations/native-maps/README.md)
and [integer range examples](../experiments/data-integer-ranges/README.md)
with memory tracking and ownership checks. It also tests the v9 REPL
plan and v3 program codecs independently of the REPL worker. Repeat the command with
`--experimental` to enable typed macros, derivation, build-call, static
extensions, macro hygiene and external owner contracts together. The native matrix also checks
the [typed macro package](../experiments/typed-macros/README.md). The target checks then also build the record
and enum example and the generated integer functions. For native tests
use the same option with the normal matrix command.

```sh
python3 scripts/test_odin_matrix.py --experimental --release --nrepl \
  /path/to/odin
```

The six defines apply to the CLI, its tests and the compiler tests.
The native run checks both derived programs and adds seven tracked
Kvist suites for collection extensions, protocol overloads, record
conversion, build-time dependencies, string operations, macro hygiene
and interpolated bindings.

## Results on 30 December 2026

Kvist `6e2d76d7`, macOS 15.5 arm64, Apple M1 Pro. Each run used a
fresh source archive and a separate cache. All five builds passed
168 focused compiler tests, 33 CLI tests, 470 tracked Kvist tests
across 28 suites, nREPL and all 18 ordinary REPL tests.

| Distribution | Embedded revision | LLVM | Isolated installation | Mandatory LLVM |
|---|---|---|---|---:|
| August release | `902106f` | 20.1.8 | Passed | 17/18 |
| December release | `709b1cf` | 20.1.8 | Passed | 17/18 |
| December Sequoia bottle | `709b1cf51` | 22.1.8 | Skipped | 18/18 |
| [`dev-2026-12a` release](https://github.com/odin-lang/Odin/releases/tag/dev-2026-12a) | `0cb00f8` | 20.1.8 | Passed | 17/18 |
| [`2026-12a` Sequoia bottle](https://github.com/Homebrew/homebrew-core/blob/1326d82452770089c6ea35c9fc1f5a8eec976a36/Formula/o/odin.rb) | `0cb00f889` | 22.1.8 | Passed | 18/18 |

Both `2026-12a` builds still print `dev-2026-12` in the version string,
with `-nightly` on the archive. The revision identifies the patch.
The three older assets matched the [recorded digests](#results-on-26-december-2026).
These two additional SHA-256 digests matched the release metadata
and pinned formula respectively.

| macOS arm64 asset | SHA-256 |
|---|---|
| `odin-macos-arm64-dev-2026-12a-christmas.tar.gz` | `01f5c5149b86472ada5637d78bd8f21d65ff33c50039516bcc6358f321c138a1` |
| `2026-12a` Sequoia bottle | `1525d00b8834f3f29cee4191bd9955dbd9d0c4f102fb3e7d7070e50c4f26454f` |

The bottles were extracted to a temporary Cellar and relocated as
in the 26 December trial. The system installation was unchanged.
The [matrix](../scripts/test_odin_matrix.py) used `--nrepl` for all
five distributions and `--installed` for the four marked above.
The release archive runs all exited unsuccessfully at
`incremental_llvm_uses_the_installed_odin_toolchain`. A new
`nm -gU` check found neither of the [required LLVM functions](../src/odin/kvist_repl/incremental_llvm.odin)
in any of the three bundled libraries. Both symbols are present
in the installed LLVM 22.1.8 library used by the two bottles.

The August release and both `2026-12a` builds also passed three application
checks. [Ro Agent Ops](../experiments/core-foundations/first-success/verify.py)
ran the same 21 tests for the original loop, `find` and `some`, plus
their memory probes. The [Vev contact](../experiments/data-integer-ranges/generated/vev/verify.py)
returned the expected range error and produced byte-identical JSON
reports with 498 warnings at 373 positions. Both [typed Kimen tests](../experiments/buildtime/applications/verify.py)
passed with 13 upstream warnings.

Finally, ten fresh builds of the [standalone forwarding example](#forwarding-constant-procedures)
with `-file -thread-count:2 -warnings-as-errors` produced `1 1 2`
seven times and `2 2 2` three times on August. The four December
distributions returned `1 2 2` in all 40 builds. Keep the Kvist
workaround while August is supported. A pin change still needs
the mandatory LLVM check in the distribution that CI will use.

### Recheck after sharing call analysis

The [eighth candidate](release-candidate-plan.md#eighth-candidate-work)
added two focused tests. On the same host both the August release and
the `2026-12a` Sequoia bottle passed the isolated installation, 170
compiler tests, 33 CLI tests, 470 tracked tests in 28 suites, nREPL,
the ordinary REPL and all three application checks. The Vev JSON
matched `6e2d76d7` byte for byte in both runs. August again failed
only the mandatory LLVM case (17/18). The bottle passed 18/18.

The bottle also cross-compiled the CLI, compiler tests and generated
packages for Linux amd64 and arm64, Windows amd64 and Darwin amd64 and
arm64. Only the macOS arm64 host executed the native tests. Keep the
CI pin unchanged until we can reproduce the required LLVM support
in the intended CI installation.

## Results on 27 December 2026

Kvist `59250def`, macOS 15.5 arm64 host. The August and December release
archives and September Homebrew installation have the revisions and LLVM
versions listed below. All five 64-bit targets passed the object and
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
The cross-compilation checks still stop at object files.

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

The five-target run at `b705655c` used December Homebrew and all
flags before the callback reader change.

At `0bf0dee4`, the default December Homebrew build and the September
Homebrew build with all experiments enabled each passed 1,221 compiler
tests and 31 CLI tests with warnings treated as errors. The August pin
passed 187 focused compiler tests with experiments enabled, plus three
v9 plan and three v3 program tests. The September default compiler passed
750 generated ownership checks across 15 properties.

```sh
./scripts/test_pbt_compiler.sh --tag ownership --num-tests 50 --text
```

The September default matrix at `1f07f44c` passed 13 focused compiler
tests. The December experimental run passed all seven object and type
checks at that revision. Its native tests exposed the Unicode assumption
below. Repeating the native run at `fdc473f1` passed all 14 focused
compiler tests. Both native runs passed 31 CLI tests, 277 tracked Kvist
tests, both three-test codec suites, nREPL and both 18-test REPL runs
including mandatory LLVM. The experimental run added 39 tracked tests.
Each native run reported the seven expected ownership warnings. The
fifth string example was added and tested separately after these runs.

Native Windows execution and the official archive's LLVM compatibility
remain open.

### Unicode case conversion

A test initially assumed that converting `ß` to uppercase always grew the
UTF-8 encoding from two bytes to three. The December experimental matrix
caught the change. On the same macOS arm64 host, the August and September
compilers converted `ßɑı` to `ẞɑI`. December Homebrew produced `ßⱭI`.
The [budget test](../tests/compiler_build_strings_test.odin) now uses the
actual byte lengths returned by that distribution, checks both the exact
limit and one byte less, and confirms that failure consumes no budget.
All four string compiler tests passed on the three distributions.

The five [tracked string tests](../experiments/buildtime/strings/main.kvist)
also passed on each distribution when the Kvist compiler and runtime
program used matching Odin versions. Mixing toolchains can yield different
constants and runtime strings. Rebuild Kvist when updating Odin and check
derived identifiers or persistent keys before migrating them.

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

The [version 9 plan format](../src/odin/kvist_repl_plan/plan.odin) still
encodes `1.5` as `f:4609434218613702656`. The compiler, decoder and worker
now keep those bits in an `i64` field. The previous conversion through
`int` lost the upper half on a 32-bit host. Numeric fields in both v9
plans and [v3 programs](../src/odin/kvist_repl_program/program.odin) now
check the destination width before narrowing. Invalid inputs such as
`sl:4294967296` cannot wrap to local slot zero on i386. The separate
[build-time integer check](../experiments/buildtime/README.md#target-integer-width)
uses a 64-bit CLI and checks generated code for Linux i386 and amd64.

On 27 December, the September compiler passed both i386 targets with
default settings at `5114ba8f` and all five experiments at `63f68f86`.
The August pin and December Homebrew also passed both experimental target checks at
`63f68f86`. The matrix checked the CLI and generated objects for ELF32
with `EM_386` or COFF with `IMAGE_FILE_MACHINE_I386`. It also ran
`odin check` on the compiler tests. Six negative controls rejected
truncated headers, swapped formats and mismatched 64-bit targets.
August and September report disabled thread-local storage on Windows
i386. The warning does not change the exit status even with
`-warnings-as-errors`. December Homebrew emitted no such warning.
Windows execution remains unverified.

A separate Linux i386 run used `63f68f86`, the September compiler,
host LLD, Ubuntu glibc 2.39 for i386 and QEMU user emulation on LinuxKit.
A 32-bit driver called the [compiler and worker](../tests/compiler_repl_test.odin)
in one process. `0.1`, `-0.1` and `(+ 1.5 2.25)` evaluated to `0.1`,
`-0.1` and `3.75`. Negative zero and a NaN payload survived plan round
trips. The i386 CLI compiled hello and the orders report with
`--packages`. Both had a cache miss followed by a hit. The host then
built and linked the emitted orders program for i386. It printed four
lines of `922` under QEMU. This leaves native toolchain discovery,
process spawning and LLVM integration to verify separately.

The first cached package build crashed in `runtime.map_reserve_dynamic`.
A standalone Odin program inserting string keys into a nil
`map[string]u64` reproduced it on i386 with the September build. The
August and December compilers passed the same probe. Initializing the
[package hash tables](../src/odin/kvist/package_artifacts.odin) with
`make` before the first write worked on all three.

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

## Checking generated test procedures

On macOS arm64 with Odin `dev-2026-09:a2fb372b7`, an optimized build of
the [open transform suite](../experiments/open-transforms/README.md)
intermittently reported a declaration cycle for a local procedure,
followed by missing `context` errors. The failing example passes a
statically selected callback to a buffered stage. The generated caller
and callee have distinct names and the callee is declared first.

The [verifier](../experiments/open-transforms/verify.py) uses
`-no-threaded-checker`, matching [kvist test](../src/cli/kvist/compile_commands.odin).
It still runs with `-o:speed`, warnings as errors and tracked allocations.
This setting controls compiler checking. The separate
`-define:ODIN_TEST_THREADS=1` controls test execution. Recheck parallel
compilation across repeated builds on the next Odin candidate.

In a separate run with the five-flag compiler, the arm64 linker reported
undefined local procedure symbols including `__proclit$anon-1.kvist_step-2`
during `kvist test`. The same compiler and source passed the full verifier
on retry and all ten additional tracked test builds. The cause is unresolved.
Keep this observation separate from the checker diagnostic above.

On 27 December 2026 a subsequent build of the expanded suite terminated
without diagnostics. The macOS report recorded SIGSEGV inside
`llvm::Value::getName` during `lb_llvm_function_pass_per_module`.
Another run reported an undefined `__proclit$anon-178` at link time.
Both occurred with the threaded checker already disabled.

On Darwin arm64, `kvist test` now also passes `-thread-count:1` to Odin.
The optimized verifier uses the same limit. A failed test command is
never retried automatically because the tests may already have run.
A silent Odin failure now prints the exit or signal code. Ten builds
of the same generated suite passed for each of one thread, eight threads
and a single module. This is a precaution on the affected host. Recheck
both symptoms under concurrent load before removing the limit.

### Core integration on 29 December 2026

The five-flag [core integration verifier](../experiments/core-foundations/verify.py)
hit a second occurrence of `llvm::Value::getName` in
`lb_llvm_function_pass_per_module`. On macOS 15.5 arm64, Odin
`dev-2026-09:a2fb372b7` with LLVM 22.1.8 exited on SIGSEGV during
`odin run flat.odin -file -warnings-as-errors`. The input was the
[core selection program](../experiments/core-foundations/app/main.kvist).
The macOS crash report identified the Odin process. The verifier had
already checked its generated call sites.

Compiling the same Kvist source with and without the cache yielded
byte-identical Odin. Five subsequent direct runs of that generated file
each printed `1.3.5`. The original temporary file had already been
removed when the verifier exited. These repeats establish a working
control and leave the trigger unresolved.

On Darwin arm64 the verifier now passes `-no-threaded-checker` and
`-thread-count:1` to direct `odin run` and `odin test` commands, matching
the precaution in `kvist test`. Other hosts keep their previous settings.
A failed invocation still fails the verifier. Include repeated parallel
builds of this program when evaluating the next Odin toolchain.

The original five-flag verifier passed when run again manually. With
the host-specific settings both the extensions-only and five-flag
integration suites passed, including the flat and package executions.
