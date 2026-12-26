# Odin compatibility trial, 25 December 2026

**Keep the August CI pin.** The [first upgrade trial](implementation-plan.md#odin-compatibility)
found one source incompatibility with December and a separate limitation in
both official macOS archives. A small adapter restores the CLI build on all
three toolchains. The December release still needs a working LLVM integration
and the remaining platform and consumer checks before promotion.

## Environment and results

Kvist base `af1aa33b9cb2`, macOS 15.5 arm64, Apple M1 Pro. Each column
used its own Odin root, PATH, temporary directory, Kvist cache and binary.
The release assets report `-nightly` in their embedded versions. The SHA-256
digest of each archive matched its GitHub release metadata.

| Check | [August archive](https://github.com/odin-lang/Odin/releases/tag/dev-2026-08) | September Homebrew | [December archive](https://github.com/odin-lang/Odin/releases/tag/dev-2026-12) |
|---|---|---|---|
| `odin version` | `dev-2026-08-nightly:902106f` | `dev-2026-09:a2fb372b7` | `dev-2026-12-nightly:709b1cf` |
| LLVM backend | 20.1.8 | 22.1.8 | 20.1.8 |
| Original CLI, `-o:speed` | Pass | Pass | 3 errors |
| Same source plus adapter, `-o:speed` | Pass | Pass | Pass, 14 warnings |
| Focused compiler / CLI tests | 4/4 and 22/22 | 4/4 and 22/22 | 4/4 and 22/22 |
| REPL tests, ordinary / mandatory toolchain LLVM | 17/17 and 16/17 | 17/17 and 17/17 | 17/17 and 16/17 |
| Tracked ownership suites / array package | 215/215 and 8/8 | 215/215 and 8/8 | 215/215 and 8/8 |
| Hello, SOA, orders report, CSV/INI, text encoding | Pass | Same output | Same output |

All rows after the original CLI build use the same patched source. A temporary
PATH wrapper traced the `odin build .../generated.odin -file` subprocess for
hello to the selected executable in every run. Restoring August after December
and building again with a fresh temporary directory and cache produced a
working CLI, the expected `src/kvist` package root and `hello from kvist`.

## Findings

- **Library API.** With December, `_, _, ok := strconv.unquote_string(text)`
  followed by `if !ok` gives `Operator '!' is only allowed on boolean expressions`.
  The third return value changed from a success flag to an error union.
  The compatibility adapter used in this trial switched on that type at
  compile time. The REPL now uses the [Kvist reader](../src/odin/kvist/reader.odin)
  to decode the same escape sequences as native code and macros, preserving
  the allocation flag. The [REPL regression](../tests/compiler_repl_test.odin)
  checks borrowed UTF-8, an allocated escape and a malformed escape.
- **LLVM integration.** With `KVIST_TEST_REQUIRE_ODIN_LLVM=1`, only
  `incremental_llvm_uses_the_installed_odin_toolchain` failed on both
  archives. Their `libs/libLLVM.dylib` links to
  `@executable_path/libs/libzstd.1.5.7.dylib` according to `otool -L`.
  An external loader failed to resolve that dependency. A process-local
  `DYLD_LIBRARY_PATH` let the loader open the library, but the strict test
  still failed. `nm -gU` confirmed that both LLVM 20 libraries lack
  `LLVMParseIRInContext2` and `LLVMOrcCreateNewThreadSafeContextFromLLVMContext`.
  [Kvist requires both symbols](../src/odin/kvist_repl/incremental_llvm.odin).
  Homebrew LLVM 22 exports both. Test a December build linked against a
  compatible LLVM before deciding whether to support the older C API.
- **Worker lifetime.** December warns that calls in 11 REPL tests and three
  CLI sites may retain a stack-local worker through
  [`worker_direct_result_owner`](../src/odin/kvist_repl/runtime.odin).
  Audit callback lifetime and worker teardown before suppressing warnings.
  These runs did not establish a runtime failure.

## Repeat the focused checks

Use the selected compiler first on PATH, with a fresh run directory per
toolchain. Run from a disposable checkout. Keep test executables in the
checkout root so they discover `src/kvist`. An initial run placing the
compiler test binary under the extracted toolchain failed to resolve
`kvist:core` on all three versions.

```sh
unset KVIST_ROOT ODIN_ROOT
run_dir=$(mktemp -d)
export TMPDIR="$run_dir/" KVIST_CACHE_DIR="$run_dir/cache"
odin version
odin root
odin report
odin build src/cli/kvist -o:speed -out:./kvist
./kvist root
odin test tests -define:ODIN_TEST_THREADS=1 \
  -define:ODIN_TEST_NAMES=tests.repl_unquote_odin_string,tests.compile_hello_program,tests.compile_defstruct_program,tests.compile_repl_semantic_plan_uses_expanded_and_typed_forms
odin test src/cli/kvist -define:ODIN_TEST_THREADS=1
odin test src/odin/kvist_repl -define:ODIN_TEST_THREADS=1
for example in language/hello packages/soa collections/orders-report \
  interop/core/core-encoding-formats interop/core/core-text-encoding
do
  ./kvist run "examples/$example.kvist"
done
./kvist test examples/coverage/packages/arr-package-tests.kvist --track-memory
for suite in ownership-transfer ownership-data-matrix ownership-data-api ownership-data-edge
do
  ./kvist test "examples/coverage/packages/${suite}-tests.kvist" --track-memory --ownership-audit
done
KVIST_TEST_REQUIRE_ODIN_LLVM=1 odin test src/odin/kvist_repl -define:ODIN_TEST_THREADS=1
```

This trial leaves Linux, Windows, the full compiler suite, editor protocols,
reload, Darwin initialization, cross-version cache reuse, downstream consumers,
intervening releases and upstream HEAD open. See the
[remaining promotion checks](implementation-plan.md#verification-and-release).
