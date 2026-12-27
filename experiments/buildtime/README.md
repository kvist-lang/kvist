# Evaluating a typed Kvist helper during a build

The [M7 experiments](../../docs/implementation-plan.md#m7--execute-ordinary-kvist-at-build-time)
compare two standalone ways to compute an integer with a third path
[inside the compiler](#computing-integers-inside-a-generator). All three
use the [same ordinary Kvist procedure](helper/score.kvist).

```clojure
(defn score [n: int] -> int
  (let [scaled (* n 3)]
    (+ scaled 7)))
```

Run from the repository root with Odin and Python 3.10 or newer. The
[verifier](verify.py) builds a Kvist CLI unless given `--kvist /path/to/kvist`.
It copies the two fixed fixture files into a temporary directory with
a private cache. Only run this on trusted source. The native worker has
normal host privileges.

```sh
odin test experiments/buildtime/driver
python3 -B experiments/buildtime/verify.py
```

## What runs

1. The [driver](driver/main.odin) reads and parses one file directly. It
   requires one `score` procedure with one `int` parameter and one `int`
   result. For each input it binds a known local and asks the existing
   [semantic analyzer](../../src/odin/kvist/semantic_expr.odin) for typed
   expressions. Every expression must be a constant integer literal,
   local, `let` or checked arithmetic operation. Each call has a separate
   temporary allocation scope. Only the integer escapes.
2. The [host worker](worker/main.kvist) imports the same file and runs
   the procedure natively. The verifier supplies only predetermined,
   in-range arguments to arithmetic. Native overflow is outside this
   comparison. Each process returns one decimal integer per argument.
3. The verifier checks exact output against six expected results and
   emits a temporary package of typed Kvist constants, including
   `(def answer4: int 49)` for input 14. One application imports only the
   constants. Its generated Odin must contain no reference to the helper.
   A separate memory-tracked Kvist test imports both packages and compares
   each constant with a direct runtime call.
4. The same checks run on a warm cache, after changing 7 to 8 in the
   helper, after disabling the compile cache and after restoring 7. The
   verifier compares the consumer's generated packages and source maps
   byte for byte across equivalent builds.

The driver diagnoses invalid declarations, self calls, unsupported effects,
references to interactive state, arithmetic failures and missing input.
A failed batch publishes no partial values. It accepts only the native
target. The worker tests include malformed arguments and a zero deadline
to exercise subprocess cancellation and recovery. The
[boundary test](driver/main_test.odin) repeats eleven arithmetic cases
64 times under Odin memory tracking.

## Limits

The driver uses the resident analyzer in a separate command. Each process
starts with an empty session. It has no live REPL, import loader, macro
evaluation or result cache. The script records the executable fingerprint,
helper fingerprint, host and Odin version for each run. The procedure
has no external dependencies. A full build integration would need to
track transitive dependencies, enforce a trust policy and establish
target semantics across architectures. The opt-in compiler experiment
evaluates a restricted subset directly inside a derivation.

## Measurement on 26 December 2026

One local run on macOS arm64 with Odin `dev-2026-09:a2fb372b7` and the
Kvist sources at `c0fa2dbc` produced the following elapsed times. The
single call includes the first process launch. The batch is the median
of five new processes, each evaluating 192 inputs. Both columns include
process creation, text I/O and validation of the returned integers.

| Path | First call | Batch of 192 |
|---|---:|---:|
| Semantic driver | 197.38 ms | 10.23 ms |
| Compiled Kvist worker | 375.46 ms | 6.81 ms |

Building the separate driver took 9.78 s. Building the worker with the
already-built CLI took 1.06 s on a cold cache and 0.80 s after the helper
edit. The driver reread its edited input and returned six new values in
16.20 ms. Other builds were running concurrently. Process startup varied
substantially, and the two paths have different setup costs. These
observations establish the comparison method. They are insufficient for
choosing a default execution strategy.

For inputs `[-13 -1 0 1 14 42]` all paths agreed on
`[-32 4 7 10 49 133]`. Each output increased by one after the edit and
returned to its previous value after restoration.

## Comparing typed macros with the earlier generators

The integer, dependency and string verifiers each run with either of
two independent compiler builds. Use `--typed` to enable only
`KVIST_EXPERIMENTAL_TYPED_MACROS`. Omit it to run the control with
`KVIST_EXPERIMENTAL_DERIVATION` and `KVIST_EXPERIMENTAL_BUILD_CALL`.
Each verifier accepts `--compiler /path/to/kvist` for a matching prebuilt CLI.

```sh
for experiment in integers dependencies strings; do
  python3 -B experiments/buildtime/$experiment/verify.py --typed
  python3 -B experiments/buildtime/$experiment/verify.py
done
```

## Computing integers inside a generator

The [integer example](integers/main.kvist) calls `helper.score` in a macro
and again at runtime. It also computes how many batches are needed to
process the fields of a struct. Width zero disables batching.

```clojure
(defn batches [total: int, width: int] -> int
  (if (or (<= total 0) (<= width 0))
    0
    (+ 1 (/ (- total 1) width))))

(defmacro batch-count [T f width]
  (let [count-at-build (build-call batches (count (struct-fields T)) width)]
    `(defn ~f [] -> int ~count-at-build)))

(defstruct Row [id: int, name: string, active?: bool])
(derive batch-count Row pairs 2)
(derive batch-count Row disabled 0)
```

The [typed version](integers/typed/main.kvist) uses `comptime` for a
single value and a macro when the caller needs a new declaration.
Both can call ordinary Kvist helpers directly.

```clojure
(def a (comptime (helper.score -13)))

(defmacro batch-count [f: Symbol T: Type width: int]
  (let [count-at-build (batches (count (type.fields T)) width)]
    `(defn ~f [] -> int ~count-at-build)))

(batch-count pairs Row 2)
(batch-count disabled Row 0)
```

The resulting functions return the literals `2` and `0`. Neither executes
a division at runtime. The [verifier](integers/verify.py) checks the six
score expansions, compares them with runtime calls, changes the helper
without changing its size or modification time and compares generated
code and source maps with a fresh build. It checks an arithmetic failure
in the imported file, rejects a target query in an unused branch and
redefines a helper twice in a running REPL. A failed edit leaves the
previous derived procedure callable.

The [guard example](integers/guards/guards.kvist) uses three potential
zero divisors. The verifier specializes it for every pair in the range
−6 through 6 and compares all 169 constants with direct execution. The
same helper plan runs with different branch choices in one compilation.

## Sharing a field-name function

A [Kvist library](fields/library/fields.kvist) calls an ordinary typed
function from its generator. A runtime reader can call exactly the same
function. For instance, both paths map `user-id` to `id`.

```clojure
(defn wire-key [field: string] -> string
  (if (= field "user-id") "id"
    (if (= field "active?") "is-active" field)))

(defmacro- entry [field]
  (let [key (name (first field))]
    (forms (keyword (build-call wire-key key)) (symbol (str "row." key)))))
```

For the [test type](fields/tests/main.kvist) the generator emits the
following body. There is no runtime call to `wire-key` in the encoder.

```clojure
{:id row.user-id :name row.name :is-active row.active?}
```

The same library also derives a smaller public view. This ordinary
predicate calls the key policy before deciding which fields to keep.

```clojure
(defn public-field? [field: string] -> bool
  (let [key (wire-key field)]
    (or (= key "id") (= key "name"))))

(defmacro- public-entry [field]
  (if (build-call public-field? (name (first field)))
    (entry field)
    (forms)))
```

For the test type, `(derive fields.public-encoder User public-view)`
emits `{:id row.user-id :name row.name}`. The generated encoder never
reads `active?`. If only the translation of `user-id` changes to `pk`,
the same predicate now selects just `name`. The verifier checks both
expansions and runs the predicate on the original inputs at runtime.

## Which helpers can run

The [compiler experiment](../../src/odin/kvist/experimental_build_call.odin)
requires both `KVIST_EXPERIMENTAL_DERIVATION` and
`KVIST_EXPERIMENTAL_BUILD_CALL`. It accepts an ordinary `defn` or
`defn-` with one to four positional parameters and one expression.
Each parameter and the result must be `int`, `bool` or `string`. The
macro receives an integer, boolean or copied string. A macro argument
can supply matching literal syntax. An arbitrary expression in caller
syntax is never executed as a helper argument.

Allowed expressions include scalar literals, parameters, simple immutable
`let` bindings, equality, inequality, `if`, `and`, `or`, `not` and direct
calls to other eligible helpers. Integers support ordered comparisons,
`+`, `-`, `*`, `/` and `%`. Signed division truncates toward zero.
An attempted overflow or zero divisor fails expansion with locations for
the request and operation. Integer range is the compiler host's `int`
range. Tests cover 64-bit hosts. The [width check](#target-integer-width)
also accounts for narrower targets. Target properties such as `size-of`
are unavailable.

A helper can use private functions in its own package and public functions through
imports. An unresolved library call cannot pick up a coincidentally
named function in the importing application. Calls through variables,
recursion, cleanup directives, mutation, host properties and recent REPL
results are excluded.

Before evaluation the compiler visits every call site and both branches
of each conditional. It prepares dependencies first, checks each body
with the existing semantic analyzer and keeps a typed plan for each
helper in this declaration snapshot. A cycle reports the call chain.
The evaluator uses forward jumps to skip the unselected arm of `if`
and the remaining operands of a settled `and` or `or`. Arguments and
`let` initializers are eager. A guard can skip a division by zero, but
cannot hide an unsupported call, cycle or type error from the checker.
The [integer tests](../../tests/compiler_build_integer_test.odin)
exercise these distinctions and the signed range boundaries.

| Limit | Scope |
|---|---|
| 512 expression nodes | One helper body |
| 64 levels below the root | One expression tree |
| 32 helper frames | Longest call chain |
| 4,096 expression visits | One `build-call`, including repeated calls and both branches |
| 1 MiB of case conversions | Sum of the larger input or output byte count of each executed conversion in a `build-call` |

The evaluator shares a single scratch buffer across nested calls.
Even a previously prepared dependency consumes its full cost at
each call site. See the [boundary tests](../../tests/compiler_build_call_test.odin).
No native worker runs in this mode. Ordinary source macros retain
their existing compile-time capabilities, including dependency-tracked
`read-file`. These restrictions apply to the helper's expanded body.

## Working with strings

The [string example](strings/main.kvist) imports `kvist:str` as `s`. The
compiler can call the same function with a literal during derivation and
with a runtime argument in an ordinary procedure.

```clojure
(defn topic [key: string] -> string
  (if (and (s.starts-with? key "api-") (s.ends-with? key "!"))
    (s.trim-suffix (s.trim-prefix key "api-") "!")
    key))
```

The [typed generators](strings/typed/labels.kvist) call `topic` directly.
The [control](strings/derive.kvist) uses `(build-call topic key)`.
The [verifier](strings/verify.py) pairs each with the same helper definitions
and five runtime tests under memory tracking and ownership auditing.
The nested expression `(comptime (span-width (topic "api-øfåfø!") "f"))`
and both generators must produce `4`. The verifier then widens a slice
past the end of a string, checks the locations of the call and the slice,
and restores the source to recover the cached result.

`(comptime (topic "api-Ås!"))` returns a copy of `"Ås"`. Length, search
and slicing use bytes. A single byte from `"Ås"` is only part of the
first UTF-8 character. An out-of-bounds slice fails at expansion if
execution reaches it. The tests also cover embedded zero bytes, empty
needles and a skipped slice on an empty string.

The evaluator recognizes the expanded length and slice forms used by
`count`, `empty?` and `slice`. Five searches require a resolved, unshadowed
import of `core:strings` — `has_prefix`, `has_suffix`, `contains`, `index`
and `last_index`. The same import check applies to `trim_space`,
`trim_left_space`, `trim_right_space`, `equal_fold`, `to_lower` and
`to_upper`. The `kvist:str` wrappers are ordinary typed procedures.

```clojure
(defn normalized [key: string] -> string
  (s.lower (s.trim key)))
```

`(build-call normalized "  ÅPEN  ")` produces `"åpen"`. Build Kvist and
its generated program with the same Odin distribution when Unicode
case conversion must agree. The evaluator uses the tables compiled into
Kvist. Runtime calls use the tables linked into the generated program.
[The toolchain comparison](../../docs/odin-compatibility.md#unicode-case-conversion)
records an example that changes between Odin releases.

A trimmed string or slice can
refer to a previous conversion even after the helper that created it
returns. The evaluator keeps each converted buffer until the macro has
copied its result and frees all buffers on failure as well. At runtime
the caller still owns the result of `s.lower` and borrows the result of
`s.trim`. The [Ro and Kimen verifier](applications/README.md) compares
existing application functions at both stages.

The [Vev example](../static-extensions/applications/README.md#using-existing-vev-functions-during-compilation)
uses the same support to check a fixed attribute before generating code.

```sh
odin build src/cli/kvist -out:/tmp/kvist-build-call \
  -define:KVIST_EXPERIMENTAL_DERIVATION=true -define:KVIST_EXPERIMENTAL_BUILD_CALL=true
KVIST_ROOT="$PWD/src/kvist" /tmp/kvist-build-call test experiments/buildtime/strings/main.kvist --track-memory --ownership-audit
```

## Target integer width

The final target can be selected after Kvist has emitted Odin. In the
`build-call` control, when an input, evaluated literal or intermediate
result exceeds the signed 32-bit range, Kvist attaches
`#assert(size_of(int) >= 8, ...)` to the generated procedure. The assertion
covers nested calls and each step of a fold. Arithmetic in a skipped branch
adds no requirement.

The [integer verifier](integers/verify.py) squares 46340 and 46341 in
an imported generator and compares each square with zero. Both results
are `true` on a 64-bit host. Only the second square exceeds 2147483647.
Odin accepts both on `linux_amd64` and rejects the second on `linux_i386`.
Restoring the first input removes the assertion. The test checks flat
and separate package output. This is a conservative limit. Expansion
still uses the host's checked arithmetic and cannot emulate a wider target.

The typed evaluator currently requires every evaluated integer to fit in
a signed 32-bit integer. The verifier checks that the imported library
rejects `(comptime (positive-square? 46341))` at the call, even though
the final result would be boolean. Restoring 46340 must compile for both
targets.

## Verification

Run the [verification script](fields/verify.py) from the repository root.

```sh
python3 -B experiments/buildtime/fields/verify.py
```

It checks the runtime function and generated Data under memory tracking,
changes `id` to `pk` with the same file size and modification time,
compares warm and fresh generated code and source maps, rejects an
unsupported call in an unselected branch and restores the original build.
A balanced tree and a nested chain exercise the node and depth limits
independently. In a live REPL the check replaces only `wire-key`.
The same call to the derived encoder prints `{:id 7}` before the change
and `{:pk 7}` afterwards. The public projection changes from `{:id 7}`
to `{}` because its predicate still compares against `id`.

The [three-package verifier](dependencies/README.md) changes a transitive
dependency while preserving size and modification time. It also checks
cycle errors, private imports and name collisions. The
[record codec](../derivation/records/README.md) uses a shared policy
for both sides of a strict Data boundary.

```sh
python3 -B experiments/buildtime/dependencies/verify.py
python3 -B experiments/derivation/records/verify.py
```

## Scratch storage

The [macOS benchmark](fields/bench_scratch.py) creates 512 fields.
Each helper calls its predecessor twice, starting with an identity
function. The tenth wrapper costs 4,093 expression visits per field.
The script checks that all fields reach the macro, disables the compiler
cache and records the peak memory footprint of three frontend runs.

```sh
python3 -B experiments/buildtime/fields/bench_scratch.py /path/to/before /path/to/after
```

On 26 December 2026, macOS arm64 with Odin `dev-2026-09:a2fb372b7`,
the medians in bytes for debug builds with all four experiments enabled
were as follows.

| Wrapper | Per-field buffer (`46321c95`) | Shared buffer (`fb82824f`) |
|---|---:|---:|
| First | 14,959,488 | 13,943,872 |
| Tenth | 53,282,112 | 14,517,376 |

A per-field allocation can outlive an evaluation in a temporary arena.
Reusing the largest buffer for the declaration snapshot reduced the
peak in the deep test. These measurements concern compilation of a
synthetic input. They do not estimate memory use of the emitted program.
