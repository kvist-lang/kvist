# P77. Print the value of an entry

The [report](report/report.kvist) asks one protocol for a value and a
second protocol to print it. The caller provides the destination bytes.

```clojure
(defn render-entry [source: (q.Lookup $C $V) key: int storage: []byte] -> [found: bool status: out.Result]
  (let [[item ok] (q.relay source key)]
    (if ok
      (return true (out.render item storage))
      (return false (zero out.Result)))))
```

`Lookup` applies to `C`. The printer must accept `V`, the associated
value of that receiver. A table can support lookup without making any
promise about how to print an entry. Only this report needs both.

The [application](app/main.kvist) formats a version and a product in
adjoining parts of a buffer. A third call looks up a missing product.
The output is `true true false 0 1.2.3 42/17`.

| Input | Selected lookup | Value type | Selected printer |
|---|---|---|---|
| Release list, major version 1 | [by-major](adapters/adapters.kvist) | `Version` | [print-version](../printing/version/version.kvist) |
| Inventory, SKU 42 | [by-sku](../lookup/catalog/catalog.kvist) | `Product` | [product](adapters/adapters.kvist) |
| Inventory, missing SKU | `by-sku` | `Product` | `product` is selected at compile time. The miss skips it at runtime. |

## Two independent outcomes

A miss leaves the bytes alone and returns `false` with zero progress.
An entry with SKU and units both zero is present. With room for two
bytes it produces `0/`, a count of two and `.Short-Buffer`. With room
for three it produces `0/0` and `.None`. A caller can decide how to
handle a short write without treating the key as missing.

Run `python3 experiments/core-foundations/verify.py`. The [tests](main.kvist)
use empty input, existing zero values, missing keys and five buffer
sizes. The [verifier](../verify.py) checks flat and packaged output,
changes the product formatter with file size and timestamp preserved,
removes the version printer, then restores the application. It also
checks the two implementations reported for each call by
[call inspection](../../../docs/tooling.md#inspect-individual-calls).
