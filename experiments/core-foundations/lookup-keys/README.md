# P79. Choose a lookup by its key

A product in position `1` can have SKU `7`. A numeric index and a
product identifier answer different questions about the same stock.
The [query package](query/query.kvist) declares one operation for
each question. Both operations must agree on the table's value type.

```clojure
(defstruct SKU [code: int])

(defprotocol Lookup
  (at [xs: $Self index: int] -> [value: (result Self) ok: bool])
  (by-sku [xs: $Self key: SKU] -> [value: (result Self) ok: bool]))
```

The [stock adapter](catalog/catalog.kvist) returns a `Product` from
either operation. The `resolve` function tries a SKU first and falls
back to an index. For policies that work with either operation, pass
the operation as a static callback.

```clojure
(defn get-or [$read: (fn [xs: C key: K] -> [item: V found: bool])
              xs: (Lookup $C $V) key: $K fallback: V] -> V
  (let [[value found] (read xs key)]
    (if found value fallback)))
```

With the products from the [example](app/main.kvist) in stock, these
calls return a product with three units and a product with eight units,
respectively.

```clojure
(q.get-or q.at stock 1 fallback)
(q.get-or q.by-sku stock (q.SKU 1) fallback)
```

`C` comes from the receiver. Its adapter declares `V`, just as in
[P75](../lookup/README.md). The caller supplies `K` separately. The
compiler selects the adapter by receiver, then checks that the selected
operation accepts `K` and returns the expected tuple. A wrong key fails
at the supplied argument, even when the table is empty.

```clojure
(q.get-or q.by-sku (zero c.Stock) 1 fallback)
;; by-sku argument 2 (key) expected SKU, got int
```

Here `argument 2` refers to `by-sku`. The diagnostic points to `1` in
the caller. The same check applies when calling `q.by-sku` directly.
The compiler can check known scalar and record arguments in a wrapper.
Expressions with unresolved types still rely on Odin's checker.

## What this establishes

- One algorithm can take both operations through the existing `$read`
  syntax. The generated Odin passes a concrete adapter as a compile-time
  argument. `lifetimes --calls` names that adapter at the operation's
  source position.
- `score-by` uses `(try (read xs key))` before calling a second static
  function. The [tests](main.kvist) use one overload group for `Product`
  and `int`, including an adapter that returns a nonzero payload on
  failure. A miss propagates `false` with the zero score.
- The protocol requires every adapter to support both operations.
  Each operation has a fixed key type. Whether receivers should each
  declare their own key type remains open. This trial introduces no
  associated key syntax or automatic core name.
- Passing these operations as callbacks requires a static parameter and
  plain results in every slot. The callback type cannot express how a
  caller should release or borrow an owned result.

## Verify

Run `python3 experiments/core-foundations/lookup-keys/verify.py` or
supply `--compiler PATH` to use an extensions build. The [verifier](verify.py)
runs four tracked tests in debug and optimized builds. It checks six
wrong keys in flat and packaged callers with the cache enabled and
disabled, then restores the valid program. It compares the inspected
adapter names to the emitted Odin and checks the output
`0 false 0 false -1 3 8 true 8 true`.
