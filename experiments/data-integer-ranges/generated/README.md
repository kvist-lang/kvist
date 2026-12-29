# Checked integers in generated readers

Run the comparison from the repository root with Python 3, Git, Odin,
`wasm-ld` and Node with WASI support.

```sh
python3 experiments/data-integer-ranges/generated/verify.py
```

The [driver](verify.py) builds two private copies of `src` with separate
package caches. The first uses the ordinary compiler and library. A
[patch](checked.patch) in the second copy makes the following forms
executable **only in the experiment**.

```clojure
(data.validate Batch source :integers :checked)
(data.decode Batch source :integers :checked)
(data.validate-strict Batch source [:input] :integers :checked)
(data.decode-strict Batch source [:input] :integers :checked)
```

Omit the option to keep native casts. The four source macros forward
their arguments to the existing reader forms. The compiler reads the
literal pair once per call and threads the integer and key policies
through nested records and arrays. The optional path always comes first.
The option generates no runtime arguments or runtime policy branch.

The [12 tests](main.kvist) run under memory tracking and ownership audit
in three configurations. The driver runs the unchanged source against
both builds. It then adds private wrappers that append `:integers :checked`
to the same calls and flips `checked?` for the expected results. Both
the stock compiler and the candidate without the option use native casts.
The [four mixed tests](mixed/main.kvist) call the candidate directly
with both policies in one package.

## Observations

| Input | Native casts in either build | Candidate with `:integers :checked` |
|---|---|---|
| `[0 255 256]` into `[dynamic]u8` with prefix `[:packet :bytes]` | Returns `[0 255 0]` | Both operations fail at `[:packet :bytes 2]`. The formatted error is `at [:packet :bytes 2]: 256 outside u8` |
| `-1` as a `u64` element | Wraps to 18446744073709551615 | Rejects the negative integer |
| `{:delta -129 :retries false}` as one row | Wrong kind in `:retries` | Range error in `:delta` |
| Unknown key and overflow in the same row | Strict rejects the key, open wraps | Strict rejects the key, open rejects the integer |
| Missing defaulted row or scalar | Uses the default | Uses the same default |
| Explicit nil for defaulted integer | Reports nil | Reports nil |

A successful batch retains Data and owns its strings and nested arrays
after the source leaves scope. Mutating a copied row's bytes leaves the
original intact. A late failure returns an empty batch. Its path retains
a dynamically allocated prefix beyond the input's lifetime. The suite
also exercises enum errors, which share path generation with range errors.

The [width probe](width/main.kvist) runs the generated field and scalar
array readers on the host and WASI wasm32. It checks both 32-bit signed
endpoints, one step outside each, and both `i64` endpoints. The checked
32-bit reader rejects four of these values at `[:packet :sequence]` or
`[:numbers 0]`. The ordinary reader applies native casts in all six cases.
The same generated code is checked for Linux i386.

## Error order and compatibility

A reader checks the integer immediately after checking its Data kind.
The same rule applies to present fields and scalar array elements.
Odin evaluates `min(T)` and `max(T)` on the target. All signed Data
integers fit `i64`. For `u64` only the sign matters. The checks respect
the existing presence guards. Decoding constructs native values only
after successful validation. The mixed tests verify that each reader
evaluates its input and path once.

The candidate preserves the seven fields of `data.Decode-Error`. All
three runs exercise the old positional constructor and its formatted
error. A new Kvist helper constructs range failures with both kinds set
to `.Int`, the native target in `expected-type` and the original integer
in `actual-value`. The trial's `data.integer-range-error?` predicate
checks that combination and excludes enum and unknown-key errors. This
keeps simple kind errors distinct, including an artificial `.Int` to
`.Int` mismatch. A hand-built record with the same fields and values
will also satisfy the predicate. Review whether this convention is
sufficient before committing to a public API.

## Diagnostics and cache checks

Each reader rejects seven invalid option lists on the original source
line. The probes cover a missing mode with and without a path, a misspelled
key, an unknown value, a runtime variable, repeated options and a path
after the option. In the trial, a lone `:integers` is an incomplete
option. Use a vector such as `[:integers]` for a path with that key.

The [unchanged caller](imported/main.kvist) invokes four operations in
an [imported package](imported/readers/main.kvist). The verifier replaces
only the literal pairs with equal-length spaces and restores the original
modification time. It checks each operation in isolation, all four
together and a return to the initial source. The first use of each new
configuration misses the package cache. Repeating it or restoring the
initial source hits the cache. For the same input `{:level 256}` only
the checked operations report failure. Every warm flat compilation
matches its uncached output, with exactly one generated `u8` bounds
check per checked operation.

## Recommendation for a public API

Keep the [existing order](../README.md#which-failure-should-win) of keys,
fields and indices. Offer integer checks independently of the strict key
policy. A literal pair lets existing programs retain native casts and
lets a single package opt in where a value crosses a trust boundary.
The trial covers the integer types supported by the current generated
readers. It does not add new target types or change the standard compiler.
