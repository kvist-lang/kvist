# P82. Give a library just the method it uses

A ranking knows how to fetch a product by position. A price list
knows how to look up the price by SKU. Requiring both to implement
both operations would make each promise something it cannot provide.

The [store](store/store.kvist) supplies two small protocols. Each
adapter implements only its own method. They have different receivers,
keys and results. The [policy](policy/policy.kvist) imports neither
protocol.

```clojure
(defn get-or [$read: (fn [xs: $C key: $K] -> [item: $V found: bool])
              xs: C key: K fallback: V] -> V
  (let [[item found] (read xs key)]
    (if found item fallback)))
```

The function signature introduces `C`, `K` and `V`. The remaining
parameters use those same types. The [caller](app/main.kvist) supplies
the concrete receiver, key and fallback. Together they identify the
signature needed for `$read`.

```clojure
(let [top (get-or s.at (s.Ranking products) 0 (zero s.Product))
      prices (s.Prices products)]
  (get-or s.by-sku prices top.sku -1))
```

| Method | Receiver | Key | Value | Implementation |
|---|---|---|---|---|
| `s.at` | `Ranking` | `int` | `Product` | `ranked` |
| `s.by-sku` | `Prices` | `SKU` | `int` | `price` |

The first call returns a product with SKU 17. The second finds its
price of zero. A third lookup misses and returns −1. The [tests](main.kvist)
also pass an ordinary function that returns `80 false`. The same
policy discards the 80.

## When to use a protocol parameter

Use a protocol parameter when the algorithm calls methods itself or
needs to name the associated value without an example of its type.
For instance, [P79](../lookup-keys/README.md) can try a SKU and then an
index on the same stock. Both methods agree on what an entry is.

Use a static function parameter when the algorithm only needs a
function of a particular signature. This policy also needs a fallback,
so the caller already supplies `V`. `kvist requirements` reports no
protocol requirement in the policy. `kvist lifetimes --calls` on the
application identifies the selected method at each use. The emitted
Odin passes a procedure constant. There is no runtime method table.

Standard Kvist supports this example. For one read prefer
`(or-else (s.by-sku prices key) -1)`. Its fallback runs only on a miss.
The generic policy is useful for comparing readers. Its fallback is
an ordinary eager argument. See [the Vev comparison](../../functional-vev/fields/README.md).

Pass methods positionally to static parameters. Every return
slot must be a plain value. For buffers or managed results, see the
[explicit ownership contracts](../lookup-ownership/README.md).

Run `python3 experiments/core-foundations/verify.py` to check the two
tracked tests, emitted calls, inspection and output. The verifier also
tries a missing implementation, a wrong key and a wrong fallback type
in both flat and package builds, then restores the valid caller.
