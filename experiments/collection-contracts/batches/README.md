# Writing bounded batches

The [batch package](../../../src/kvist/batch/batch.kvist) sends full groups to a synchronous
writer and leaves a short final group in the caller's buffer. This lets
the caller check a file or a journal before publishing that last group.
One traversal works with any `coll.Reducible`.

```clojure
(import b "kvist:batch")
(import w "../rows/weather")

(defn write! [total: ^int items: []int] -> b.Decision
  (mut! total^ += (reduce + 0 items))
  .More)

(defn sum-file [path: string] -> [sum: int ok: bool]
  (let [report (w.Report) file (w.File path (addr report))
        buffer (zero [32]int) scratch (slice buffer 0)
        total 0 r (b.consume! write! (addr total) scratch file)]
    (when (!= report.status .End) (return 0 false))
    (b.finish! write! (addr total) scratch (addr r))
    (return total (= r.status .Drained))))
```

Here the writer accepts every group. When a writer can stop or fail, check
`r.status` as well as the reader's status. The two report different events.

| Writer result | Batch status | What happens next |
| --- | --- | --- |
| `.More` | `.Drained` when traversal ends | Check the source. On success, call `finish!` with the same writer, output, scratch and report. |
| `.Stop` | `.Stopped` | The writer accepts this batch and requests no more input. |
| `.Fail` | `.Failed` | The writer may have accepted part of this batch. Preserve its progress or discard the output according to the application's policy. |

An empty scratch slice returns `.NoSpace` before opening the reader. A
nonempty buffer sets the batch width. Once `consume!` returns, `pending`
counts the items waiting in `scratch[:pending]`. The source may have
reported an error while filling that group. On error skip `finish!`.
A consumer that needs atomic results must also discard any earlier writes.

`finish!` offers a nonempty tail once and clears its count even when
the writer stops or fails. Another call with the same report does nothing.
A buffer too small to hold the pending items sets `.NoSpace` and leaves
the count intact. Keep the original buffer and report together. The
count alone cannot identify the storage.

## Transform before writing

A [saved transform](../../../docs/transforms.md#sending-transformed-items-in-batches)
feeds the same writer through `batch.transduce!`. The [tests](transforms.kvist)
cover a fresh quota on each use, a stop inside `mapcat`, a failed file
read, a captured writer and a buffered Data item that outlives the
source. A demand check exercises 26,880 combinations of source length,
expansion quota, buffer width, stop index and writer outcome. Each item
expands into a pair. The reference calculation checks the number of
inputs needed even when only the first half of a pair is accepted.
The [application comparison](../../functional-vev/journal/transformed.kvist)
also checks for corruption beyond a selected prefix.

## Ownership and progress

The writer borrows each slice until it returns. Copy any values you need
to keep. Each item must remain valid until the batch is delivered.
The [weather adapter](../rows/README.md) converts bytes to integers
before the next read can overwrite them. If a writer fails on the third
row of a width-two transfer, the reader has already supplied four rows.
The fourth remains in scratch. The writer records exactly how many it
accepted. The library neither retries nor requests a fifth row.

For managed items, use `(make [dynamic]Data width)` and pass a slice.
The owned array retains each occupied slot and releases it on overwrite or
scope exit. For a fixed array of owned references, clear every slot
at the end, including those beyond the last short group.

```clojure
(defer (data.clear-slots! (slice buffer 0)))
```

This releases the references and leaves the caller's storage in place.
Use it only with writable slots that own their contents. See
[Data buffers](../../../docs/data.md#reusing-a-data-buffer).

## Run the checks

```sh
./kvist test experiments/collection-contracts/batches/main.kvist --ownership-audit --track-memory
```

The [tests](main.kvist) cover 114 length and width combinations, batch
order and storage identity, cancellation, invalid input, partial writes
and a managed tail that outlives its source. A [compressed signal](../signal/signal.kvist)
of one million readings stops after five batches of four, exactly 20
offers with no allocations through `context.allocator`. A five-row file
takes six reader calls including the end marker. The file check compares
the allocation count with a direct sum over the same file. Both measured
zero here, excluding fixture setup. The comparison allows platform-specific
costs for opening and closing a file.
