# P81. Read a generic interface before choosing an adapter

What does `render-by` require from its input? The [report](report/report.kvist)
takes a static lookup method, a source, a key and an output buffer.
Its body asks `out.render` to print the returned item.

```clojure
(defn render-by [$read: (fn [xs: C key: K] -> [item: V found: bool])
                 xs: (q.Lookup $C $V) key: $K storage: []byte] -> [found: bool status: out.Result]
  (let [[item ok] (read xs key)]
    (if ok
      (return true (out.render item storage))
      (return false (zero out.Result)))))
```

Build an [extensions compiler](../README.md) and inspect the library
from the repository root. There is no product type or printer in this
file. No application is required.

```sh
kvist=/tmp/kvist-foundations
base=experiments/core-foundations
"$kvist" requirements "$base/combined/report/report.kvist"
"$kvist" requirements "$base/lookup-output/report/report.kvist"
"$kvist" requirements "$base/requirements/report/report.kvist"
```

| Declaration | Declared in signature | Inferred from body | Evidence |
|---|---|---|---|
| `write-later` | `T` needs `Comparable` | `T` needs `Printable` | `Printable.print-to` on the result of `ops.later` |
| `forward` | `T` needs `Comparable` | `T` needs `Printable` | `write-later -> Printable.print-to` |
| `render-entry` | `C` needs `Lookup` | `V` needs `Printable` | `out.render` on the value returned by `q.relay` |
| `render-by` | `C` needs `Lookup` | `V` needs `Printable` | `out.render` on the first result of `read` |

The status flag has no printing requirement. The key `K` must match the
selected method. No protocol is needed to represent that equality.
In Emacs, use `C-c g r` on a declaration and `RET` to visit the relevant
signature or call. See [tooling](../../../docs/tooling.md#protocol-requirements)
for the report format and limits.

## Check the choice at an application call

The [tests](main.kvist) store products with SKUs 8 and 0, carrying
21 and 34 units respectively. Looking up index 0 and SKU 0 must choose
different products. Both calls use the same printer.

```clojure
(let [bytes (zero [4]byte)
      [first left] (report.render-by q.at stock 0 bytes[:])
      [second right] (report.render-by q.by-sku stock (q.SKU 0) bytes[left.written:])]
  (println first second left.written right.written (string bytes[:])))
```

Run `"$kvist" lifetimes "$base/requirements/main.kvist" --calls`.
The two `selected` rows name `at-index` and `find-sku` at the method
arguments. Each `report.render-by` call has an `implementation` row for
`print-units`. The first test writes `2134`. The second checks that a
miss leaves a sentinel byte alone and that a short write reports one
byte of progress and a writer error.

Run `python3 experiments/core-foundations/requirements/verify.py`.
The [verifier](verify.py) compares declaration evidence with generated
Odin and resolved calls. It also checks two packages with the same
protocol name, unsaved imports, a sibling helper, UTF-8 columns and
a malformed editor snapshot. Add `--compiler PATH` to reuse a build.
