# A traversal from two independent operations

The [clock](main.kvist) computes timestamps from a start and a period.
The [station reader](columns/columns.kvist) assembles a sample at a time
from two equally sized columns. Each type registers its own count and
index operations. Each explicitly registers its traversal. The clock calls an ordinary
generic procedure shared with a native slice. The station reader uses
the [library macro](../../../src/kvist/coll/indexed.kvist).

```sh
./kvist test experiments/collection-contracts/indexed/main.kvist --track-memory --ownership-audit
./kvist compile experiments/collection-contracts/indexed/main.kvist
```

In the generated Odin, look for `scan__kvist_mapping_` and
`col__reduce_rows`. Each source reads its size once. The clock loop
calls `timestamp` directly. The first hot
station is the second sample. Both `find` and a saved transformation read
exactly two rows. A zero quota bypasses the reducer entirely. An empty
source still gets one size check.

## Why a source macro?

The two operations are available on the concrete receiver in each
adapter. A separate `Access` registration would require extensions.
A four-argument library function can instead take the size explicitly.
The clock and slice adapters both call this procedure. The caller
supplies a bound within the source's index range.

```clojure
(defn scan [step: (fn [acc: $A x: T] -> [value: A done?: bool])
            init: A n: int xs: (ops.Indexed $C $T)] -> A
  (loop [acc init i 0]
    (if (< i n)
      (let [[value done?] (step acc (ops.nth xs i))]
        (if done? value (recur value (+ i 1))))
      acc)))

;; In reduce-clock, T is int while A remains generic.
(scan step init (count xs) xs)
```

On Kvist `8d044e1f`, the clock call failed with
`cannot infer all type arguments for generic mapping`. The compiler
now selects the receiver and item in Kvist and keeps the independent
accumulator parameter for Odin. A caller can name its own type variable
differently. The slice test uses the same helper with an `int` sum and
an `i64` sum that stops early.

The three-argument macro keeps the bound and the reader on the same
receiver. An effectful callback factory, seed and source each run once
in that order. Local names such as `nth` do not capture the reader.
