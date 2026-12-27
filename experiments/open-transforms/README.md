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

Ordinary `def`, `let` and `comp` already work for built-in steps.
[The grouping implementation](batch/batch.kvist) is an experimental
Kvist library. Its macro expands to a private compiler interface under
`KVIST_EXPERIMENTAL_EXTENSIONS`. The grouping steps stay in the example library.

## Run the experiment

From the repository root, with Odin on the path, run the complete
[verification](verify.py) or build the example separately.

```sh
python3 -B experiments/open-transforms/verify.py

work=$(mktemp -d)
odin build src/cli/kvist -warnings-as-errors \
  -define:KVIST_EXPERIMENTAL_EXTENSIONS=true -out:"$work/kvist"
export KVIST_ROOT="$PWD/src/kvist" KVIST_CACHE_DIR="$work/cache"
"$work/kvist" run experiments/open-transforms/example/main.kvist
"$work/kvist" test experiments/open-transforms/main.kvist \
  --track-memory --ownership-audit
```

The verifier changes the grouping width while preserving file size and
modification time. Then it renames the library step to `groups-of` with
the same compiler binary. Cold and warm builds must agree on generated
code and results. Pass `--stock /path/to/kvist` to check the diagnostic
from a compiler built without extensions.

## How the step runs

The private descriptor supplies four named procedures and one integer.
A global `def` needs a static argument. A local `let` can evaluate a
configuration expression once. Each consumer gets fresh state.

| Procedure | Role |
|---|---|
| Start | Initialize state from the integer configuration. |
| Feed | Process one input and offer zero or more values. |
| Finish | Offer pending values while the consumer wants them. |
| Close | Release resources once for each opened stage, in reverse order. |

The [basic contract](batch/batch.kvist) returns a value and an emission
flag from feed and finish. A single call can offer at most one value.
The stage can return a plain value, owned Data or a [temporary view](views.md)
that the next step immediately converts to a plain value.

A second contract gives the stage a **statically selected callback**.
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

A third contract gives a single-offer stage an extra typed error result.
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
emits direct calls and one traversal for a slice, native array or
reduction-only source. Supported consumers are `transduce`, `into` and
`arr.into!`. Fallible steps require a checked reduction. The experiment
excludes iterator traversal, map sources and `for :transform`.

## Choosing a group representation

The [allocation probe](measure/main.kvist) sums the first 32 odd integers
from a reduction-only source. All eight plans returned 1,024 after reading
63 values. An optimized Odin run on 27 December 2026 gave these results.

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
reference for explicit lifecycle handling in a library. Before adopting a
public interface, compare a common failure model across emitting steps,
borrowed groups and collection sinks. The three private contracts above
are deliberately separate experiments.
