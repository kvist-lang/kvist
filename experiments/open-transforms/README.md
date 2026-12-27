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
`KVIST_EXPERIMENTAL_EXTENSIONS`. No new name enters `kvist:core`.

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

| Procedure | Input | Result |
|---|---|---|
| Start | Integer configuration | Initial state |
| Feed | State pointer and one plain value | Value and an emission flag |
| Finish | State pointer | Value and an emission flag |
| Close | State pointer | No result |

Feed and finish can each offer at most one plain value or owned Data
result. An offered value goes through the rest of the composition.
A stop cancels earlier pending offers. A downstream buffer can still
finish unless demand there has also been met. Close runs in reverse
order for every opened stage. A zero quota skips all four calls.

[Demand tests](demand.kvist) vary the input length and three limits
around two buffers in 7,560 combinations. [Lifecycle tests](lifecycle.kvist)
also trace completion on empty input, early reduction and stops inside
`mapcat`. The [lowering](../../src/odin/kvist/emit_reduction_transforms.odin)
emits direct calls and one traversal for a slice, native array or
reduction-only source. Supported consumers are `transduce`, `into` and
`arr.into!`. The experiment excludes iterator traversal, map sources
and `for :transform`.

## Choosing a group representation

The [allocation probe](measure/main.kvist) sums the first 32 odd integers
from a reduction-only source. Each version returned 1,024 after reading
63 values. An optimized Odin run on 27 December 2026 gave these results.

| Plan | Allocations | Live bytes at return |
|---|---:|---:|
| Built-in filter and take | 0 | 0 |
| Library subtotals, one running sum | 0 | 0 |
| Library blocks of four, then map a sum | 0 | 0 |
| Library partition-all into Data, then map a sum | 17 | 0 |

A [fixed block](batch/blocks.kvist) copies four integer slots and a length
by value. A [collecting sink](blocks.kvist) can keep each block after the
buffer resets. A Data vector supports runtime group sizes and independent
retention. These counts cover this particular reduction. Collecting into
a dynamic array also needs space for that result.

The [Kvist-only composer](../library-transducers/README.md) exercises
explicit failure, borrowed groups and managed inputs. This narrower
experiment lets the consumer specialize a named rule. Before publishing
a library interface, resolve how to represent multiple emissions, failure
and lifetimes for groups whose width is only known at runtime.
