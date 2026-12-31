# A library step in an ordinary transform

The [billing package](billing/billing.kvist) defines one rule for paid
orders. It subtracts refunds, groups the amounts in pairs and sums each
group. The last group may have just one order.

```clojure
(import "../batch" :refer [partition-all])

(def report
  (comp (filter paid?)
        (map order-total)
        (partition-all 2)
        (map sum)))
```

The [application](example/main.kvist) imports `report` and chooses the
source and result. A second use starts with an empty group.

```clojure
(import "../billing" :as bill :refer [report])

(into [dynamic]int report orders)            ; [145, 50]
(transduce report + 0 orders)                ; 195
(transduce (comp report (take 1)) + 0 orders) ; 145
```

The standard compiler runs this example. [The grouping implementation](batch/batch.kvist)
uses the provisional [`xf.step` interface](../../docs/transforms.md#write-a-stateful-library-step).
The [distance library](distance/distance.kvist) uses the same interface
to check odometer readings in pairs. The [consumer](standard/main.kvist)
uses `xf.checked` to report a reversed pair or a trip left open at EOF.
Neither library requires compiler registration.

The [telemetry program](telemetry.md) applies one rule to a native array
and a buffered stream. It combines two independent error types and
[stops on a failed write](writer.md) while reporting exactly how many
bytes the destination accepted.

## Run the experiment

From the repository root run the billing application and both libraries'
tests with an ordinary compiler.

```sh
./kvist run experiments/open-transforms/example/main.kvist
./kvist test experiments/open-transforms/standard/main.kvist --track-memory --ownership-audit
```

The complete [verification](verify.py) builds both compilers. To run the
additional experimental suite separately, use the extensions build.

```sh
python3 -B experiments/open-transforms/verify.py

work=$(mktemp -d)
odin build src/cli/kvist -warnings-as-errors \
  -define:KVIST_EXPERIMENTAL_EXTENSIONS=true -out:"$work/kvist"
export KVIST_ROOT="$PWD/src/kvist" KVIST_CACHE_DIR="$work/cache"
"$work/kvist" test experiments/open-transforms/main.kvist \
  --track-memory --ownership-audit
```

The verifier changes the grouping width while preserving file size and
modification time. Then it renames the library step to `groups-of` with
the same compiler binary. Cold and warm builds must agree on generated
code and results. Pass `--stock /path/to/kvist` to reuse a standard
compiler for these checks, the demand and lifecycle tests, and the two
libraries above. Pass `--compiler /path/to/kvist` for the extended suite.

## How the step runs

The private descriptor supplies four named procedures and one
[configuration value](config.md). The type comes from the parameter of
the start function. A band with two thresholds is one such value.
A global `def` needs a static argument. A local `let` can evaluate a
configuration expression once. Each consumer gets fresh state.

| Procedure | Role |
|---|---|
| Start | Initialize state from the configuration. |
| Feed | Process one input and offer zero or more values. |
| Finish | Offer pending values while the consumer wants them. |
| Close | Release resources once for each opened stage, in reverse order. |

The [basic contract](batch/batch.kvist) returns a value and an emission
flag from feed and finish. A single call can offer at most one value.
The stage can return a plain value or owned Data. The extensions build
also accepts a [temporary view](views.md) that the next step immediately
converts to a plain value.

A second, experimental contract gives the stage a **statically selected callback**.
[The stream package](stream/stream.kvist) implements both `interpose`
and `reverse-blocks` this way. One input can produce many outputs and
finish can offer an entire partial block.

```clojure
(def separated (stream.interpose 10))
(into [dynamic]int (comp separated (take 4)) ([]int [1 2 3 4]))
;; [1, 10, 2, 10]
```

The third input triggers the second separator. The consumer stops there
and never receives 3. A callback result of `true` means stop. The producer
should stop work immediately. Subsequent offers cannot reach the sink.
Feed can also return `true` on its own to seal the stage. Only downstream
stages may still finish. When the quota starts at zero no stage opens.

Both contracts support a typed error result, including for a borrowed
window or a [decoder that emits a whole run](checked/runs.kvist).
A [checked consumer](failure.md#separate-errors-from-items) converts
that error into its own accumulator type. Failure cancels all remaining
offers and completion. Close still runs.

## Validation

[Demand tests](demand.kvist) vary the input length and three limits
around two buffers in 7,560 combinations. [Lifecycle tests](lifecycle.kvist)
trace empty input, early reduction and stops inside `mapcat`. The
[emission tests](emissions.kvist) check 13,005 combinations of interleaving,
reversal and limits against independently calculated values and source
reads. They include both producer and consumer stops and retained Data.

The [lowering](../../src/odin/kvist/emit_reduction_transforms.odin)
emits direct calls and one traversal for a slice, native array,
[iterator](iterator.md) or reduction-only source. Supported consumers are `transduce`, `into` and
`arr.into!`. Fallible steps require a checked reduction. The experiment
excludes map sources and `for :transform`. The [combined test](combined.kvist)
compares three sources and three checked consumers in 624 cases. It
includes failure after a completed group, a final short group and
successful stops inside the decoder.

## Choosing a group representation

The [allocation probe](measure/main.kvist) sums the first 32 odd integers
from a reduction-only source. All thirteen plans returned 1,024 after reading
63 values. An optimized Odin run on 28 December 2026 gave these results.

| Plan | Allocations | Live bytes at return |
|---|---:|---:|
| Built-in filter and take | 0 | 0 |
| Library subtotals, one running sum | 0 | 0 |
| Library blocks of four, then map a sum | 0 | 0 |
| Library partition-all into Data, then map a sum | 17 | 0 |
| Runtime width, reused buffer and immediate projection | 1 | 0 |
| Interpose zeros between successive integers | 0 | 0 |
| Reverse each group of four | 1 | 0 |
| Checked sums of four with a separate error channel | 0 | 0 |
| Every second item with `take-nth` | 0 | 0 |
| Checked windows and immediate projection | 1 | 0 |
| Expand each odd reading to a record and decode it | 0 | 0 |
| Decode, validate and dispatch two error types | 0 | 0 |
| Decode into a fixed 32-byte writer, then sum the bytes | 0 | 0 |

A [fixed block](batch/blocks.kvist) copies four integer slots and a length
by value. A [collecting sink](blocks.kvist) can keep each block after the
buffer resets. A Data vector supports runtime group sizes and independent
retention. These counts cover this particular reduction. Collecting into
a dynamic array also needs space for that result.

Use a [reusable buffer](views.md) when the consumer only needs a summary
of each group. The buffer is sized at runtime and freed at the end of
the run. A retained result needs independent storage. These measurements
count allocations and source reads. They do not compare execution times.

The [Kvist-only composer](../library-transducers/README.md) remains the
reference for explicit lifecycle handling in a library. The
[owned group trial](../owned-groups/README.md) compares independent
native arrays with borrowed views and retained Data. A public interface
still needs to describe cleanup and error conversion across library
boundaries.
