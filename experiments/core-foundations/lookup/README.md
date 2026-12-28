# P75. Infer the value of a lookup

An empty table cannot supply a sample value. Its declaration still
tells a caller what type to expect when a key succeeds. The [query
package](query/query.kvist) uses the existing `(result Self)` marker
in a named result slot.

```clojure
(defprotocol Lookup
  (lookup [xs: $Self key: int] -> [value: (result Self) ok: bool]))

(defn get-or [xs: (Lookup $C $V) key: int fallback: V] -> V
  (let [[v ok] (lookup xs key)]
    (if ok v fallback)))
```

The receiver determines `C`. The selected adapter's first result type
determines `V`. Neither a fallback value nor a callback can choose it.

| [Adapter](catalog/catalog.kvist) | Key | Value | Empty result |
|---|---|---|---|
| `Counts` | Zero-based index | `int` | `0 false` |
| `Stock` | SKU | `Product` | Zero-initialized product and `false` |

These two empty lookups return `42` and a product with `-1` units.
An existing counter of zero returns zero.

```clojure
(q.get-or (zero c.Counts) 0 42)
(q.get-or (zero c.Stock) 7 (c.Product 0 -1))
```

The [tests](main.kvist) also pass an overload group to `score`. The same
group doubles a counter and reads a product's units. Selection works on
both empty inputs before the body decides whether to call the function.
For a missing key, `checked` and `relay` propagate the false status with
`try`. The latter calls another generic procedure whose type variables
have different names.

## What the compiler checks

- A named tuple may have one associated item slot. The adapter supplies
  a concrete plain value on a concrete receiver. Other fields retain the
  [ordinary named result checks](../results/README.md).
- Sibling methods of a protocol must agree on the associated item. An
  adapter that supplies a view, `Data` or a managed record in this slot
  fails when linked. The separate ownership contracts for those types
  still require explicit result types.
- A fallback of the wrong type reports the argument and the value type
  selected for the receiver. A callback must accept the same item.
- This experiment uses a fixed `int` key and `bool` status. It leaves
  independent key and error types open. It adds no automatic name.

A function that uses `V` in its signature must bind it with
`(Lookup $C $V)`. A misspelled or unbound bare type may reach Odin's
checker. When only the status matters, `(Lookup $C)` suffices.
See [membership](../membership/README.md) for this case and
[entry formatting](../lookup-output/README.md) for a second protocol
selected from `V`.

## Verify the receiver and its callers

Run `python3 experiments/core-foundations/lookup/verify.py`. Pass
`--compiler PATH` to use an existing extensions build. The [verifier](verify.py)
runs five tracked tests in debug and optimized builds and checks the
[consumer](app/main.kvist) in flat and packaged modes. It compares the
selected call and the two specialized wrappers with emitted Odin.

Changing the empty counter's value type from `int` to `i64` preserves
file size and timestamp. The wrapper must change its concrete result
while the product lookup stays unchanged. Switching the item to `Data`
must reject the adapter. Restoring `int` restores the working consumer.
Each of the four states is compiled twice with caching enabled and once
with caching disabled in both modes. The successful programs all print
`0 false 0 false 5 true`.
