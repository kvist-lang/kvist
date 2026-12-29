# Checked integers in generated readers

Run the comparison from the repository root with Python 3, Git, Odin,
`wasm-ld` and Node with WASI support.

```sh
python3 experiments/data-integer-ranges/generated/verify.py
```

The [driver](verify.py) copies the current `src` tree into two temporary
directories and builds both compilers with separate package caches. The
first build is the ordinary compiler. In the second directory only, a
[patch](checked.patch) makes all four typed reader operations check
integer ranges. The only difference in the test inputs is the expected
behavior recorded in the fixture's `checked?` constant. It has no effect
on code generation for the readers.

The patch runs immediately after an integer kind check, once for fields
and once for array elements. Odin evaluates `min(T)` and `max(T)` on the
target. Signed 64-bit inputs always fit `i64`. For `u64` only the sign
matters. The checks share the existing presence guards and error paths.
Decoding still constructs native values only after validating the entire
input. The patch adds an `out-of-range?` marker to its private
`data.Decode-Error` and reuses `expected-type` and `actual-value`.

## Observations

The [11 tracked tests](main.kvist) run on both builds. Examples from the
comparison are below.

| Input | Standard compiler | Checked copy |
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

## Recommendation for a public API

Keep the [existing order](../README.md#which-failure-should-win) of keys,
fields and indices. Offer integer range checks independently of strict
key checking. One possible API adds a trailing literal pair to each
existing macro, after any optional path.

```clojure
;; Proposed only. Neither build implements this syntax.
(data.validate Batch source :integers :checked)
(data.decode Batch source :integers :checked)
(data.validate-strict Batch source [:input] :integers :checked)
(data.decode-strict Batch source [:input] :integers :checked)
```

This leaves every existing argument count and return tuple intact.
Resolve the option once during expansion and carry it with the key
policy through nested readers. Existing calls should retain native casts.
Before promotion, review compatibility for positional constructors of
`Decode-Error` and verify that cached callers are invalidated when only the
integer policy changes. The trial uses isolated builds and does not test
two policies in a single package.
