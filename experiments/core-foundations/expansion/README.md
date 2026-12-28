# P66. Collect an expansion or stop partway through it

A sensor delivers blocks of samples. Sometimes the caller needs all
samples in a native array. For a preview, it may only want three. Both
calls below use the same callback and clean up its temporary storage.

```clojure
(import "../sequences" :refer [mapcat])

(defn samples [n: int] -> []int
  (let [items (make []int n)]
    (dotimes [i n] (set! items[i] n))
    items))

(let [xs ([]int [2 0 3])
      all (mapcat samples xs)
      preview (comp (mapcat samples) (take 3))]
  (println all (transduce preview + 0 xs)))
```

The result array contains `[2 2 3 3 3]`. The preview sums `2 2 3` to 7,
then stops in the middle of the last buffer. The two calls traverse the
source independently. An eager call always collects its result.

## How the library chooses the destination

The [Kvist macro](../sequences/sequences.kvist) asks for the result
and element types of a declared unary procedure or typed function literal.
It expands the two-argument call to `(into [dynamic]int (mapcat samples) xs)`
in the example above. A Data result selects a Data destination. A native
array of Data values still selects a native destination. The compiler's
ordinary transform path validates the callback and owns temporary storage.

For a selector such as `.values` or an overload group, the item type is
needed to discover the result. These cases still use
[collect.expand](../../core-expansion/collect/collect.kvist) with a
borrowed slice. The experimental macro adds no implicit standard name.
The existing `arr.mapcat` also expects borrowed slices.

A fresh `[]string` made with the default allocator contains descriptors.
Deleting the slice releases the descriptors. The backing bytes must
remain live independently. A callback that mixes fresh and borrowed
slices cannot share a single cleanup action. Kvist rejects that case
and known fresh slices whose elements require unsupported cleanup.
Opaque foreign storage and custom allocators still require an explicit
owner. See the [ownership guide](../../../docs/ownership.md).

## Verification

```sh
python3 experiments/core-foundations/expansion/verify.py
```

Pass `--compiler PATH` to use an existing extension compiler. The optional
`--ro-agent-ops PATH` reads the `copy-input` declaration from
`src/client_policy/main.kvist` in a local checkout. All edits run in a
temporary directory. A same-size edit with a restored timestamp replaces
the allocating body with a borrowed return, then restores it. Tracked
runs verify that both consumers release their buffers exactly when needed.
An independent direct call through `identity` uses `:defer` for a freshly
allocated native slice. Its caller owns that slice.

The [tracked suite](main.kvist) checks a reduction-only interval at 244
combinations of source length and demand. It checks the number of offered
items as well as the accepted prefix. Other tests cover empty expansions,
a captured argument, fixed and dynamic arrays, Data, field selectors and
an overload with two receiver types.
