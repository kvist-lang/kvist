# Checking integer ranges at a Data boundary

Run the four [Kvist tests](main.kvist) with the standard compiler.

```sh
kvist test experiments/data-integer-ranges/main.kvist --track-memory --ownership-audit
```

A sample has an unsigned level and a signed delta. The wire format stores
integers as signed 64-bit values. The application wants an exact conversion
to `u8` and `i8`. Here is what the two readers do.

| Input `level`, `delta` | Current strict reader | Checked example |
|---|---|---|
| `0, -128` or `255, 127` | Preserves both values | Preserves both values |
| `-1, 128` | Returns `255, -128` | Rejects the sample |
| `256, -129` | Returns `0, 127` | Rejects the sample |
| Missing field, extra key or wrong kind | Rejects the sample | Rejects the sample |

`accepts?` first uses `data.validate-strict` to establish the shape. Only
then can `in-range?` safely read the two payloads with `data.int`. The
conversion in `checked-sample` runs after both checks. The batch example
also checks the second record, where an invalid level would otherwise
be indistinguishable from zero. The tests compare validation with decoding
and run the successful and rejected paths under memory tracking.

## Recommendation

Preserve the [documented key check](../../docs/data.md#typed-boundaries)
for existing callers. A separate checked conversion could reject losses
in both open and strict records. Restricting checks to strict readers
would tie integer fidelity to whether the sender may add fields. Changing
all four readers would silently turn accepted messages into failures.

The example can be used today when a domain owns its schema. It walks a
valid sample more than once, returns only a boolean on failure and
duplicates the field bounds. For a general API, generate the same range
test in validation and decoding before the native cast. Keep validation
free of target allocations, report the first failing path such as
`[:samples 1 :level]` and unwind earlier allocated fields on failure.
Cover target-sized `int` and `uint` on each supported width, wide unsigned
types, defaults and the endpoints of the Data representation before
choosing a public spelling. This experiment adds no reader or compiler
switch.
