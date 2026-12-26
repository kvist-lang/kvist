# Reserving native selection results

`filter`, `remove`, `keep` and `keep-indexed` can accept anything from zero
to every input. The [implementation](../../../src/kvist/coll/algorithms.kvist)
allocates on the first match. For a known native input, it reserves the
remaining length if all possible results fit in 8 KiB. Larger results
start with 2 KiB worth of whole output elements, at least one element.
A reducer with no length hint uses native append growth. There is no
preliminary traversal or repeated callback. One-to-one `map` and
`map-indexed` still reserve exactly the known input length.

On growth, the current input index divided by the number of previous
matches estimates the stride. Dividing the input length by that stride
and rounding up estimates the final length. Capacity at least doubles
until the buffer could hold all remaining results. This handles a sparse
prefix followed by a dense tail. A dense prefix followed by rejections
can still leave most of a large buffer unused.

## Reproduce

From the Kvist root, run the [probe](measure.kvist) with the
[comparison script](measure.py). It builds a compiler unless given
`--experimental /path/to/kvist`. Each variant uses a private library copy
and cache. The [focused tests](main.kvist) also check clustered matches,
changing density, original indices, callback counts, different input
and output types and retained Data nodes after their source is gone.

```sh
python3 -B experiments/static-extensions/capacity/measure.py > /tmp/kvist-capacity.txt
odin build src/cli/kvist -define:KVIST_EXPERIMENTAL_EXTENSIONS=true -out:/tmp/kvist-selection
/tmp/kvist-selection test experiments/static-extensions/capacity/main.kvist --track-memory --ownership-audit
```

The probe covers 0, 32, 1,024 and 8,193 inputs and rows of one, two
and eight native integers. Stride zero rejects every row. Other strides
accept every 64th, eighth, second or first row starting at index zero.
Each measurement checks the returned values in order and zero live
bytes after freeing the result. The script checks that all four
operations give the same allocation counts and sizes for the same
selection, along with exact one-to-one reservations in every variant.

## Results

Measured on macOS arm64 with Odin `dev-2026-09:a2fb372b7`.
Cells show **allocator requests / total bytes requested / peak live bytes**
for 1,024 rows of 16 bytes. Only the operation uses the tracked allocator.
The numbers exclude input setup, reporting and stack space. They measure
allocation behavior only. The full-reservation variant reproduced all
264 measurements from the unmodified library at `9364dd41`.

| Policy | No matches | Every eighth | All rows |
|---|---:|---:|---:|
| Full reservation | 1 / 16384 / 16384 | 1 / 16384 / 16384 | 1 / 16384 / 16384 |
| Double from 2 KiB | 0 / 0 / 0 | 1 / 2048 / 2048 | 4 / 30720 / 16384 |
| Estimate from 512 bytes | 0 / 0 / 0 | 2 / 2560 / 2048 | 2 / 16896 / 16384 |
| Estimate from 2 KiB | 0 / 0 / 0 | 1 / 2048 / 2048 | 2 / 18432 / 16384 |
| Estimate from 8 KiB | 0 / 0 / 0 | 1 / 8192 / 8192 | 2 / 24576 / 16384 |

The 2 KiB starting size fits the 128 results of the
[Ro selection workload](../applications/README.md#allocation-measurements)
in one request. Dense 16-byte rows cost one extra allocation and 2 KiB
more requested bytes. With 1,024 eight-byte rows the small-buffer rule
keeps one 8 KiB allocation for any nonempty result, including sparse
ones. Empty input and zero matches both cost zero.

For 8,193 rows of 64 bytes each, selecting every 64th used two requests,
10,304 total bytes and 8,256 peak bytes. Full reservation used 524,352
bytes. Selecting all rows used two requests and 526,400 total bytes,
with the same peak as full reservation. Doubling from 2 KiB took ten
requests and 1,570,880 total bytes for those same dense inputs.
