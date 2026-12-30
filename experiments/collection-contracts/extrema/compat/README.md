# Compatibility of the ranking operations

Run from the repository root with a standard compiler and Odin on the path.

```sh
python3 -B experiments/collection-contracts/extrema/compat/verify.py --compiler ./kvist
```

The [public API tests](main.kvist) use the same `arr.min-by`,
`arr.max-by`, `data.min-by` and `data.max-by` calls across both
implementations. A key can borrow a string that stays alive for the
whole scan. A selected Data item has its own reference and can outlive
the input. Empty input, nil, zero, ties, signed and floating-point keys,
function parameters and captured locals all have explicit checks.

The [direct call](coll/main.kvist) isolates a cleanup problem. When
the key captures a local, generic specialization discovers the type
of a fresh Data argument late. The caller must keep the source alive
for the scan and release it once afterwards. With the earlier compiler
and the new library, this example leaked eight allocations. The test
also reads the selected row after that release.

## Comparing generated code

The [driver](verify.py) builds and runs four small programs, checks
the native ones for accidental Data dependencies and tests the suites
with memory tracking in debug and optimized modes. To run the existing
APIs against an earlier checkout, pass `--public-only`, the path to its
compiler and `--library /path/to/checkout/src/kvist`.

These are flat Odin source bytes including comments, measured on
30 December 2026. Both count controls use the same input as the
corresponding ranking example. All four native builds omitted the
Data runtime.

| Program | Baseline (`83aff354`) | Shared rule |
| --- | ---: | ---: |
| `arr.count` | 21,915 | 22,642 |
| `arr.min-by` | 22,033 | 22,760 |
| `data.count` | 126,578 | 128,328 |
| `data.min-by` | 126,660 | 128,410 |

Selecting an item adds 118 bytes over the array count control and
82 bytes over the Data count control in both revisions. Sharing the
rule increases the emitted package code by 727 bytes for the array
examples and 1,750 bytes for the Data examples, including programs
that only call `count`. These sizes do not measure runtime or binary
size.
