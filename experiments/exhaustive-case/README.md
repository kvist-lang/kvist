# Exhaustive enum cases

The [M8 trial](../../docs/implementation-plan.md#m8--deliver-individual-language-features)
lets a value `case` omit its final default when the compiler can prove that
each variant of a Kvist enum appears exactly once. Enable it with
`-define:KVIST_EXPERIMENTAL_EXHAUSTIVE_CASE=true`. It works independently
of the other experimental flags.

```clojure
(defenum Status [Pending In-Progress Done])

(defn label [s: Status] -> string
  (case s
    .Pending "wait"
    .In-Progress "working"
    .Done "done"))
```

Adding `Cancelled` and `Held` to the declaration now reports
`non-exhaustive case for Status, missing .Cancelled, .Held` at the
`case` call. An unknown or repeated variant points to its label.

A single trailing expression still supplies a default. This form also
works in standard builds. The keyword `:else` in test position is an
ordinary literal.

```clojure
(case status .Done "done" "other")
(case key :else 1 2)
```

## Coverage boundary

The [core macro](../../src/kvist/core/core.kvist) binds the subject once
and keeps all labels in a compiler check inside the last arm. The
[emitter](../../src/odin/kvist/experimental_exhaustive_case.odin) checks
that list against the resolved enum declaration, including declarations
from imported Kvist packages. Earlier arms use normal conditionals. A
final comparison guards against invalid native discriminants entering
through casts or foreign code. Such a value panics before the last body.
Use a trailing default to handle unknown values explicitly.

- Use literal `.Variant` labels and a subject whose type the compiler
  can resolve. The [tests](main.kvist) cover a procedure call, a struct
  field, a typed parameter and explicit integer values. Bind an ambiguous
  expression to a typed local first.
- Explicit discriminants must be distinct integer literals representable
  by the compiler's `int`. Odin permits aliases. If two names have the same
  numeric value, a conditional cannot distinguish them.
- Keep a default for foreign enums, function-local enum declarations,
  computed discriminants, type payload cases and unions. This trial
  makes no assumptions about nil union states.
- Standard builds reject missing defaults. A short final partition
  previously turned the last label into a test with a nil result and
  made its body the default. The [regression](../../tests/compiler_language_test.odin)
  covers this failure with a Data result.

## Run the checks

From the repository root, run the [verifier](verify.py). Supply
`--compiler /path/to/kvist` to reuse a compiler built with the flag.

```sh
python3 -B experiments/exhaustive-case/verify.py
```

Four memory-tracked tests run on a cold and a warm cache. The verifier
renames an imported variant while preserving file size and modification
time, adds two missing variants, then restores the working program. In
a live REPL, adding a variant alone reports an error at the existing
function and leaves the previous definition callable. Submitting both
the enum and its updated function together succeeds.

## Checking Vev's sort order

The [application verifier](../static-extensions/applications/verify_enum.py)
copies Vev revision `2dce405c` from a local checkout into a temporary
directory. It runs the existing `value-kind-rank` on all 13 kinds in
Vev's sort order, then removes only the trailing `99` from the copy
and requires the same ranks 0 through 12. That order differs from the
enum's declaration order.

Adding `Decimal` to the copied enum must report the missing `.Decimal`
at the original `case` in `src/vev/core.kvist`, line 1168. Removing
the new variant must restore all 13 ranks. The verifier runs offline
with a private cache and leaves the checkout unchanged.

```sh
python3 -B experiments/static-extensions/applications/verify_enum.py --repos ..
```

Use `--compiler /path/to/kvist` for an existing experimental build.
