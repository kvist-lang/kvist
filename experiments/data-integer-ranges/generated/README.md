# Checked integers in generated readers

Run the comparison from the repository root with Python 3, Odin,
`wasm-ld` and Node with WASI support.

```sh
python3 experiments/data-integer-ranges/generated/verify.py
```

The [driver](verify.py) builds an isolated copy of the standard compiler
with a private package cache. The [public reader API](../../../docs/data.md#checked-integers)
supports all four calls.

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
in both modes. The driver runs the unchanged source and then adds private
wrappers that append `:integers :checked` to the same calls and flip
`checked?` for the expected results. The [six mixed tests](mixed/main.kvist)
use both policies in one package.

## Observations

| Input | Native casts | With `:integers :checked` |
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

The seven fields of `data.Decode-Error` are unchanged. Both runs exercise
the old positional constructor and formatted diagnostic. The reader
sets both kinds to `.Int`, stores the target name in `expected-type` and
preserves the original Data integer in `actual-value`. The enum and
unknown-key flags stay false.

`data.integer-range-error?` treats errors as values. It checks those
fields and whether the original integer really falls outside the named
target on this platform. An equivalent record reconstructed by a caller
counts as the same error. A representable integer, an unknown target,
or a kind mismatch alone cannot produce a range error. Rechecking the
range occurs only when classifying or formatting an error.

## Diagnostics and cache checks

Each reader rejects seven invalid option lists on the original source
line. These include a missing mode after a path, a misspelled key,
an unknown mode, runtime variables, repeated options and a path after
the option. A single third operand retains its old meaning as a Data
path, even when spelled `:integers`. Use a vector such as `[:integers]`
for a prefix that the reader can extend with fields and indices.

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

## Datalog boundary

With a local Vev clone containing commit `2dce405cecddb41ad7b87f5dd9276ca31c97fc1e`
and Git, run this optional check from the repository root.

```sh
python3 -B experiments/data-integer-ranges/generated/vev/verify.py --vev "$HOME/Projects/vev"
```

The [driver](vev/verify.py) stages only the pinned Kvist and Odin sources
in a temporary directory. It uses the existing transaction and typed
contact check from the [Datalog benchmark](../../../benchmarks/data_consumers.kvist)
unchanged. An [imported reader](vev/reader/main.kvist) then adds a score
of 256 to a query result and checks both strict operations against a `u8`
field. The [caller](vev/main.kvist) uses the existing formatter after
the reader returns and reports `at [:contacts 0 :score]: 256 outside u8`.
The pinned application has pre-existing ownership warnings. The driver
rejects warnings in the new files.

Pass `--ownership-report FILE` for a breakdown by warning category,
confidence and source position. The [Vev triage notes](vev/README.md)
include two small Kvist tests that run without the application.
