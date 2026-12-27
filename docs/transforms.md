# Transforms

Use a transform when several steps can share one traversal. In the
[invoice example](README.md#add-up-paid-invoices), only the total matters.

```clojure
(transduce (comp (filter .paid) (map .amount)) + 0 rows)
```

The compiler generates one loop with a running sum. If you also need
the paid invoices for a second report, keep the result of an
[eager filter](sequences.md) instead. Kvist has no lazy sequence runtime.

A named transform lets several consumers reuse the same steps.

```clojure
(deftransform paid-totals
  (filter paid?)
  (map order-total)
  (filter positive?))
```

A transform is compile-time syntax, not a runtime value.

## Using A Transform

Collect results with `into`:

```clojure
(let [totals (into [dynamic]int paid-totals orders) :defer]
  ...)
```

Reduce without collecting:

```clojure
(transduce paid-totals + 0 orders)
```

Run a loop:

```clojure
(for [total orders :transform paid-totals]
  (println total))
```

Append to an existing dynamic array:

```clojure
(arr.into! totals paid-totals orders)
```

Inline transforms use `comp`:

```clojure
(into [dynamic]string
  (comp
    (filter .active?)
    (map .name))
  users)
```

A single step can appear directly in any transform position.

## Steps

Supported steps are:

```clojure
(map f)
(map-indexed f)
(mapcat f)
(filter pred)
(remove pred)
(keep f)
(keep-indexed f)
(take n)
(take-while pred)
(drop n)
(drop-while pred)
(distinct)
(distinct-by f)
```

`distinct` and `distinct-by` are available for `Data` pipelines. Native
pipelines should use `arr.distinct` or `arr.distinct-by`.

Callbacks can be named functions, typed inline `fn` forms, or field selectors
where supported:

```clojure
(let [minimum 40]
  (into [dynamic]int
    (comp
      (map (fn [order: Order] -> int order.amount))
      (filter (fn [amount: int] -> bool (> amount minimum))))
    orders))
```

`keep` and `keep-indexed` callbacks return two values, `[value ok]`.
Only successful results pass to the next step. A temporary Data result
is released even when the callback returns `false` or a later step stops.

`map-indexed` and `keep-indexed` receive the zero-based index and the
item. The counter advances for each input reaching that step. Earlier
filters can skip an input. Rejecting a result still advances the counter.

```clojure
(defn select-index [i: int, x: int] -> [position: int, ok: bool]
  (return i (= 0 (% x 2))))

(transduce (comp (drop 1) (keep-indexed select-index) (take 2))
  + 0 ([]int [0 1 2 3 4 5 6]))
```

After `drop`, the first item is `1` at index zero. The two even items
are at indices `1` and `3`, so the sum is `4`. See the
[tracked tests](../examples/coverage/packages/transform-exit-tests.kvist).
The same names accept a second argument for an
[eager collection call](packages.md#selecting-successful-results).

## Early termination

`take` evaluates its limit once. A zero or negative limit allows a `defiter`
source to open and runs its declared disposal once, without calling `:next`.
Only values reaching the step count against its limit. The last admitted
value finishes all downstream processing, even if a filter rejects it or a
`mapcat` expands it. No further source pulls or upstream callbacks run.

A reducer's `reduced` ends the whole reduction. A `break` in a transformed
`for` exits that loop, including all generated `mapcat` loops. A nested
user-written `for` or `while` keeps its own `break` target. Placing `take`
or `take-while` after `mapcat` remains unsupported.

## Sources

Transforms accept:

- fixed arrays, slices, and dynamic arrays;
- maps, which feed values by default;
- `Data` lists, vectors, sets, and nil;
- `defiter` calls;
- bounded array producers such as `arr.range` and `arr.repeat`.

Use `map.entries` when a transform needs both keys and values:

```clojure
(transduce
  (map (fn [entry: (map.entry string int)] -> int
         (+ (count entry.key) entry.value)))
  + 0
  (map.entries scores))
```

Map loops can keep the key while transforming the value:

```clojure
(for [key total scores :transform (filter positive?)]
  (println key total))
```

## Outputs

`into` can create owned dynamic arrays, maps, sets, or vector `Data`.

For a source with a known length, `into` limits its initial reservation
to that length and any smaller nonnegative `take` quota. A later `mapcat`
can expand each item, so the result grows on demand instead.

Map output expects `(map.entry K V)` values:

```clojure
(into map[string]int
  (map normalize-entry)
  (map.entries source))
```

`transduce` accepts `+`, `min`, `max`, a named two-argument reducer, or a typed
inline reducer. Inline reducers can stop early with `reduced`:

```clojure
(transduce paid-totals
  (fn [sum: int, total: int] -> int
    (let [next (+ sum total)]
      (if (>= next 100)
        (reduced next)
        next)))
  0
  orders)
```

## Ownership

`into` returns an owned collection. `arr.into!` mutates its target.
`transduce` returns its accumulator. Transform callbacks may borrow their
inputs; managed intermediate `Data` values are cleaned up when rejected or
replaced by later steps.

Use a direct `for` loop when the pipeline needs unusual state or when it reads
more clearly.

See [the transform examples](../examples/collections/data-transforms.kvist) and
[the iterator example](../examples/collections/log-source.kvist).
