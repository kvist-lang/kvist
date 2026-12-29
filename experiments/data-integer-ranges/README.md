# Checking integer ranges at a Data boundary

The [experimental reader](reader/reader.kvist) compares two error orders
using ordinary Kvist. It leaves the [standard readers](../../docs/data.md#typed-boundaries)
and their native casts unchanged. Run the 16 [tests](main.kvist) with the
standard compiler.

```sh
kvist test experiments/data-integer-ranges/main.kvist --track-memory --ownership-audit
```

A batch contains a vector of samples with a `u8` level and an `i8` delta.
It also has optional `u16` retries and an optional native `int` sequence.
Data represents an integer as an `i64`. Narrowing it before checking loses
the information needed to distinguish `0` from `256` in a level.

| Input `level`, `delta` | Standard strict reader | Checked reader |
|---|---|---|
| `0, -128` or `255, 127` | Preserves both values | Preserves both values |
| `-1, 128` | Returns `255, -128` | Reports `-1` outside `u8` |
| `256, -129` | Returns `0, 127` | Reports `256` outside `u8` |
| Missing required field or wrong kind | Rejects the sample | Rejects the sample |

## Which failure should win?

**Use traversal order for a checked reader.** Check each integer's kind and
range together when the reader reaches it. This follows the existing field
and array order and lets the reader stop at the first incompatible value.
For example, a later malformed sample cannot hide an earlier overflow.

```clojure
(import r "./reader")
(import data "kvist:data")

(defn main []
  (let [source: Data {:samples [{:level 256 :delta 0} {:level 1 :delta false}]}
        [issue valid?] (r.validate source .Strict .Traversal)
        [batch failure ok] (r.decode source .Strict .Traversal)]
    (assert (not valid?))
    (assert (not ok))
    (assert (data.equal? issue.path '[:samples 0 :level]))
    (assert (data.equal? issue.path failure.path))
    (assert (= issue.target u8))
    (assert (= issue.value 256))
    (assert (= (cap batch.samples) 0))))
```

The comparison mode `.Shape-First` runs the existing typed validator on
the whole batch before the same checked walk. It reports the wrong kind
at `[:samples 1 :delta]` in this example. Both orders accept the same
messages. They differ on error priority and how far they read before
returning. No public names or switches are proposed here.

| Conditions, in reader order | `.Traversal` | `.Shape-First` |
|---|---|---|
| Overflow in row 0, wrong kind in row 1 | Row 0 range | Row 1 kind |
| Overflow in level, missing delta in the same row | Level range | Delta kind |
| Missing level, overflow in delta | Level kind | Level kind |
| Strict, unknown key and overflow in the same row | Unknown key | Unknown key |
| Strict, overflow in row 0 and unknown key in row 1 | Row 0 range | Row 1 key |
| Open, overflow and an extra key | Range | Range |

Key policy is independent of the order. `.Strict` checks each map's keys
in insertion order on entry, before its declared fields. A string key
`"level"` differs from the keyword `:level`. `.Open` ignores extra keys at
every depth. Both modes visit fields in declaration order and rows in
index order. Absent `:retries` and `:sequence` use 3 and 0. Present `nil`
fails the kind check.

## Agreement and cleanup

Both entry points call `walk!`. Validation passes a nil destination and
constructs no native batch. Decoding builds a private batch and moves it
to the caller only on success. If a late field fails, the generated
cleanup releases the partial array, and the caller receives a zero batch
with no backing storage. The tests observe a two-row prefix inside
`walk!` before checking the public result of the experiment under memory
tracking. They also read an unknown key from an error path after the
input and its dynamically allocated key have left scope.

A `Problem` carries the path and reason. A shape failure records the two
Data kinds. A range failure records the target type and original signed
integer. A strict key failure preserves the offending key in the path.
The tests pair eight possible rows in all 64 orders under both key
policies. For each of these 128 inputs and policies they compare validation
and decoding in both orders and use the standard typed validator as an
independent check on the shape-first answer.

## Check the original integer on the target

`(r.fits? u8 n)` uses the target's `size-of T` and signedness. For targets
narrower than 64 bits it computes an exclusive upper bound of 2 raised to
the number of value bits. The lower bound is zero for unsigned integers
and the negative of that limit for signed ones. For widths of 64 bits
and above, every Data integer fits a signed target. An unsigned target
still rejects negative input. This avoids computing `2^63` in an `i64` or
testing a conversion by casting back from `u64`, which would accept `-1`.

The predicate tests include `uint`, `i128` and `u128`. The standard typed
reader continues to support `int`, `i8` through `i64` and `u8` through
`u64` for integer fields.

Run the [width probe](width/main.kvist) with Odin, `wasm-ld` and Node
with WASI support. The script accepts an optional path to the Kvist CLI.

```sh
experiments/data-integer-ranges/verify-width.sh
```

The [script](verify-width.sh) compiles one Kvist source, runs its generated
Odin on the host, checks it for Linux i386 and executes it for WASI wasm32.
On an arm64 host the outputs are `8 checked` and `4 checked`. It tests the
32-bit signed endpoints, one step outside each, and both Data endpoints.
Each case validates and decodes a real `:sequence` field after a valid
sample. The four out-of-range cases on wasm32 also check the empty
failure result, the path, the original integer and the target type.

## Where a production check belongs

A generated reader can keep its current strategy of validating first and
constructing only after success. **Error priority and allocation strategy
are separate decisions.** The validator can report the first failure in
traversal order even if construction occurs in a second pass.

In [emit_data_decode.odin](../../src/odin/kvist/emit_data_decode.odin), place
the same range check immediately after the kind check in
`emit_decode_struct_value` for present fields and in
`emit_decode_dynamic_array_field` for scalar elements. These sites already
have the field or index path and the guard for an omitted default.
`decode_field_parts` identifies integer targets, but changing its cast alone
would miss validation, which discards the constructed expression.

The [generator comparison](generated/README.md) exercises both sites on
private copies of the current compiler. It extends the handwritten example
to scalar arrays, path prefixes, defaults and records that own nested
buffers, strings and Data. It also runs native `int` field and array checks
on a 32-bit target. The private copy accepts `:integers :checked` per
call. [Mixed-policy tests](generated/mixed/main.kvist) and
[cache checks](generated/README.md#diagnostics-and-cache-checks) cover
independent opt-in, old positional errors and imported readers.
