# Checking integer ranges at a Data boundary

Run the nine [Kvist tests](main.kvist) with the standard compiler.

```sh
kvist test experiments/data-integer-ranges/main.kvist --track-memory --ownership-audit
```

A sample has an unsigned level and a signed delta. Data stores integers
as signed 64-bit values. The application needs an exact conversion to
`u8` and `i8`.

| Input `level`, `delta` | Current strict reader | Checked example |
|---|---|---|
| `0, -128` or `255, 127` | Preserves both values | Preserves both values |
| `-1, 128` | Returns `255, -128` | Rejects the sample |
| `256, -129` | Returns `0, 127` | Rejects the sample |
| Missing field, extra key or wrong kind | Rejects the sample | Rejects the sample |

## Check the original integer

`(fits? u8 n)` compares an `i64` payload with the range of an integer
type before any cast. The generic function uses the target's `size-of T`
and signedness. For targets narrower than 64 bits it computes an exclusive
upper bound of 2 raised to the number of value bits. The lower bound is
zero for unsigned integers and the negative of that limit for signed ones.
For widths of 64 bits and above, every signed input fits a signed target.
An unsigned target still rejects negative inputs. This avoids computing
`2^63` in an `i64` or testing a conversion by casting back from `u64`,
which would accept `-1`.

The tests check both endpoints and one step outside for 8, 16 and 32 bits.
At 64 and 128 bits the tests use the limits of the Data representation.
Native `int` and `uint` have separate expectations for 32-bit and 64-bit
targets. These are predicate tests. The current typed reader accepts
`int`, `i8` through `i64` and `u8` through `u64`. The experiment does
not add `uint`, `i128` or `u128` to its supported field types.

## Keep validation and decoding in agreement

```clojure
(let [source: Data {:samples [{:level 8 :delta 0} {:level 256 :delta 1}]}
      [issue valid?] (validate-batch source)
      [batch failure decoded?] (checked-batch source)]
  (assert (not valid?))
  (assert (not decoded?))
  (assert (= issue.path '[:samples 1 :level]))
  (assert (= issue.path failure.path)))
```

`validate-batch` runs `data.validate-strict` on the complete input before
reading integer payloads. Shape errors therefore take priority, even if
an earlier sample is out of range. Given a valid shape, the first failing
sample wins, with `:level` checked before `:delta`. The optional
`:retries` field uses its native default of 3 when absent. An explicit
`nil` fails the shape check and `65536` fails the `u16` range check.

`checked-batch` calls that validator before decoding. On failure it returns
the same path and reason without constructing the sample array. This
keeps the example small at the cost of walking valid input more than
once. Its local `Problem` preserves the path of a shape error and omits
the detailed expected and actual kinds available in `data.Decode-Error`.

## Where a production check belongs

Keep the [documented key policy](../../docs/data.md#typed-boundaries)
independent of integer fidelity. Changing the existing readers would
turn previously accepted messages into failures. A checked option should
apply equally to open and strict records.

Both readers already generate their checks in
[emit_data_decode.odin](../../src/odin/kvist/emit_data_decode.odin).
Use the same integer predicate immediately after the kind check in
`emit_decode_struct_value` for present fields and in
`emit_decode_dynamic_array_field` for scalar elements. These sites already
have the field or index path and the guard for an omitted default.
`decode_field_parts` identifies integer targets, but changing its cast alone
would miss validation, which discards the constructed expression.

A range failure needs the target type and the source integer alongside
the path. Reporting an expected and actual kind of `.Int` would hide the
reason. Keep the unchecked constructors behind successful validation so
a bad late element cannot leave a partially allocated target. Decide
whether to preserve shape-first error ordering or report the first error
in traversal order before choosing a public API.
