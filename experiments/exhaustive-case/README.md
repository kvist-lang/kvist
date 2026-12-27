# Exhaustive enum cases

The [language reference](../../docs/language.md#case) describes the
standard behavior. A value `case` can omit its final default when Kvist
can prove that each variant of a known enum appears exactly once.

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

A single trailing expression still supplies a default. The keyword
`:else` in test position is an ordinary literal.

```clojure
(case status .Done "done" "other")
(case key :else 1 2)
```

## Coverage boundary

The [core macro](../../src/kvist/core/core.kvist) binds the subject once
and keeps all labels in a compiler check inside the last arm. The
[emitter](../../src/odin/kvist/exhaustive_case.odin) checks the list
against the resolved declaration. Earlier arms use ordinary conditionals.
A static assertion checks the variant count again after Odin resolves the
actual type. A final comparison guards against invalid discriminants entering
through casts or foreign code. Such a value panics before the last body.
Use a trailing default to handle unknown values explicitly.

- Use literal `.Variant` labels and a subject whose type the compiler
  can resolve. The [tests](main.kvist) cover calls, indexed values, struct
  fields, explicitly typed globals, conversions and callbacks. Bind an
  ambiguous expression to a typed local first.
- A type alias, including a `distinct` alias, can refer to a Kvist enum in
  the current package or an imported one. A local declaration or a generic
  type parameter that shadows the package type prevents the proof.
  [Compiler tests](../../tests/compiler_exhaustive_case_test.odin) cover a
  local enum with one extra variant and a generic parameter that would
  otherwise borrow a package enum's variants.
- Explicit discriminants must be distinct integer literals representable
  by the compiler's `int`. Odin permits aliases. If two names have the same
  numeric value, a conditional cannot distinguish them.
- Keep a default for foreign enums, function-local enum declarations,
  computed discriminants, type payload cases and unions. No assumption is
  made about nil union states.

## Compatibility

Existing cases with a default keep their earlier expansion. Other
non-enum value cases must still have a default. A short final partition
once turned the last label into a test with a nil result and made its
body the default. The [regression](../../tests/compiler_language_test.odin)
covers this failure with a Data result.

To build a compiler that requires explicit defaults during migration,
pass `-define:KVIST_EXPERIMENTAL_EXHAUSTIVE_CASE=false` to Odin. The
original flag name remains available. Its default is now `true`.
Projects that need to compile on older Kvist versions can retain
explicit defaults.

The [migration verifier](verify_migration.py) builds both compilers,
shares a cache between them and checks rejection and recovery with flat
and separate package output. With `--repos` it also compares generated
Odin, source maps and diagnostics on pinned Kimen, Vev and Ro snapshots.
The snapshots use the local repositories under the supplied directory
and the local `temporal-sdk-odin` checkout. No application is launched.

```sh
python3 -B experiments/exhaustive-case/verify_migration.py
python3 -B experiments/exhaustive-case/verify_migration.py --repos ..
```

## Run the checks

From the repository root, run the [verifier](verify.py). Supply
`--compiler /path/to/kvist` to reuse an existing standard compiler.

```sh
python3 -B experiments/exhaustive-case/verify.py
```

Seven memory-tracked tests run on a cold and a warm cache. The verifier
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

Use `--compiler /path/to/kvist` for an existing standard compiler.
