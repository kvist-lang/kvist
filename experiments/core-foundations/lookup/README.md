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

- Standard Kvist accepts an associated item followed by a boolean presence flag. The adapter supplies
  a concrete plain value on a concrete receiver. In the extensions build, other fields retain the
  [ordinary named result checks](../results/README.md).
- In the extensions build, sibling methods must agree on the associated item. An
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
`--compiler PATH` to reuse a binary. The default is now a standard build. The [verifier](verify.py)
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

## Borrowed text in an associated slot

30 December 2026 · Vev API trial, experimental extensions

A typed attribute can select the result type of a lookup on an
`EntityView`. The immediate obstacle already appears with one concrete
receiver and a literal. This is a rejected example.

```clojure
(package main)
(import "kvist:protocols" :refer [extend-type])

(defprotocol Field
  (read-field [a: $Self] -> [value: (result Self) found: bool]))

(defstruct Title [id: int])
(defn read-title [a: Title] -> [value: string found: bool]
  (return "title" true))

(extend-type Title Field (read-field read-title))

(defn main []
  (let [[title _] (read-field (Title 1))]
    (println title)))
```

Both `01def979` and the ninth candidate reject the adapter at
`read-title` with `associated result 1 (value) must be a concrete plain value, got string`.
The [adapter check](../../../src/odin/kvist/experimental_operations.odin)
runs before the caller can use any evidence about the text.

The Vev trial subsequently reported a working cross-package form.
A small `get` macro expands to `(read-field (entity item) a)`. The
`entity` protocol method resolves the view to a concrete `v.Entity`.
Ordinary overloads of `read-field` accept `v.Text` or `v.Number` and
return text or an integer alongside the presence flag. This keeps
the protocol dispatch and the concrete overload in separate calls.
The trial used Kvist throughout. It does not establish that the
associated result carries the required lifetime proof.

An ordinary reader with named results now distinguishes these cases.
Use `kvist lifetimes FILE` for the definition and `kvist lifetimes FILE --calls`
for the corresponding caller arguments.

| First result | Lifetime detail | Caller obligation |
| --- | --- | --- |
| `"title"` | Static storage | No cleanup |
| `text`, a string parameter | Borrows the argument | Keep the backing allocation live |
| `a.text`, a direct string field | Borrows the argument's field | Keep the field's backing allocation live |
| `(s.clone a.text)` | Requires delete | Release the independent allocation |

A missing row still cannot prove static storage. The
[named result analysis](../../../src/odin/kvist/direct_named_results.odin)
follows a direct field through unchanged arguments and complete tuple
relays. A fallback on a miss can borrow from another argument. See
[the independent reader](../../collection-contracts/text/README.md) and
[the invoice consumer](../../functional-vev/borrowed/README.md).

An attribute can select the result type while a different argument
supplies the bytes. The [ordinary overload comparison](../../collection-contracts/text/README.md#change-only-the-reader)
now follows the source through a concrete struct key, including a cached
implementation edit. The standard compiler still rejects associated
text. A concrete trace of a database read cannot by itself express
the lifetime of an opaque handle.

A [private comparison](text/README.md) now tests the same pair of
adapters behind an ordinary overload and a protocol. It follows
direct input strings through a constrained wrapper and a cached
implementation change. A projected field still loses information
through the wrapper and remains rejected in the trial.

The [associated reader comparison](text/README.md) now checks direct
string arguments and literals against this baseline. It also records
a counterexample when the adapter returns a field of its receiver.
Keep the following checks for any future extension.

1. Prove each exit of the selected implementation. Start with literals
   and unchanged input text. Then add a direct field projected from
   live storage. Reject a changed descriptor, an unknown origin or
   a path mixing borrowed bytes and a fresh allocation.
2. Keep the source at each use through named arguments, constrained
   wrappers, `try` and a fallback. A fallback can borrow from another
   argument. Reading a value after its actual backing storage is
   released must still be diagnosed.
3. Compare direct and protocol calls, including local lifetime reports,
   emitted cleanup and a cache hit after changing only the adapter body.
   A borrowed result must never generate a delete of its bytes.

Keep the [existing rejection tests](../../../tests/compiler_protocol_lookup_test.odin)
until the evidence survives dispatch. Overloading two generic receivers
and extending a distinct integer type are separate design questions.
