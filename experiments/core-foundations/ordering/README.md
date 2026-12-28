# P53. Ordering values through Comparable

The [operations](ops/ops.kvist) declare one experimental protocol. The
[Version model](../model/model.kvist) has no protocol dependencies. The
[adapter](versions/versions.kvist) imports both and supplies the order.

```clojure
(defprotocol Comparable
  (compare [a: $Self b: Self] -> int))

(defn later [a: (Comparable $T) b: T] -> T
  (if (< (compare a b) 0) b a))
```

In the experimental compiler, a value operation introduces `$Self` once.
Each later parameter of type `Self` has to match that receiver. Only the
first value selects the implementation. A second `$Self` would introduce
the same variable twice. The generic function uses the corresponding
`$T` and `T` convention. This trial leaves result types as before.
`(result Self)` still names an associated item type.

## Using the adapter

From a sibling of `tests` under `ordering`, import the adapter explicitly.

```clojure
(package main)
(import model "../../model")
(import ops "../ops")
(import versions "../versions")

(defn main []
  (let [current (model.Version 1 9 5)
        proposed (model.Version 2 0 0)
        [lo hi] (ops.ordered-pair proposed current)
        selected (ops.later current proposed)]
    (println (ops.ordered? current proposed) lo.major hi.major selected.major)))
```

This prints `true 1 2 2`. The adapter compares major, minor and patch in
order, branching on each unequal field. Subtracting two signed integers
could overflow. The algorithms use only the sign of the result.

| Operation | Contract |
|---|---|
| `compare` | Negative when the first value precedes the second, positive when it follows, zero on a tie. |
| `ordered?` | True for an ascending or tied pair. |
| `ordered-pair` | Return two values in ascending order. Preserve input order on a tie. |
| `later` | Select the larger value. Keep the first value on a tie. |

A comparator must give a consistent total order on its keys. The
compiler checks the signature and the available adoptions. The adapter
author is responsible for sign symmetry and transitivity. The
[tests](tests/main.kvist) check all pairs and triples of an ordered sample
covering both integer limits and each version field. A second adapter
orders jobs by priority alone. Distinct serial numbers keep ties
observable, and results of `-7` and `42` exercise both signs. Native
equality, ordering operators and map keys retain their own semantics.

## Reproduce

From the repository root, run

```sh
python3 experiments/core-foundations/ordering/verify.py
```

Use `--compiler PATH` to reuse a CLI built with
`-define:KVIST_EXPERIMENTAL_EXTENSIONS=true`. The verifier runs the tests
under memory tracking in debug and optimized builds, then checks
`lifetimes --calls` against generated Odin. A direct call resolves to
`compare-versions`. Each consumer specializes to a concrete procedure,
and `ordered-pair` forwards to the specialization of `ordered?`.

A temporary copy changes the comparator body while preserving file size,
timestamp and signature. The verifier checks the result in warm and
uncached package builds. It also removes or duplicates the adapter,
breaks its second parameter or return type, and tries mixed operands at
each entry point. Known mismatches point to the offending argument in
Kvist. As elsewhere in the compiler, expressions whose types cannot be
inferred locally may require Odin's final type check.
