# Forwarding a unary callback

This experiment uses the extension compiler. Run `python3 experiments/core-foundations/verify.py` from the repository root.

A caller supplies an item type and a function. The library passes that function
through another procedure before applying it to the items.

```clojure
(defn twice [x: $Number] -> Number (+ x x))
(defn total [$f: (fn [x: $Item] -> int) xs: []Item] -> int
  (transduce (map f) + 0 xs))
(defn sum-by [$f: (fn [x: $T] -> int) xs: []T] -> int
  (total f xs))

(sum-by twice ([]int [1 2 3]))               ;; 12
(sum-by .points ([]Row [(Row 2) (Row 5)]))  ;; 7
```

The tests import `sum-by` from [aggregation](aggregation/aggregation.kvist).
They also forward functions through a single-value call and an eager `map`.
The same overload group selects a row projection for rows and an increment
for integers, including in a saved `distinct-by` and `map` pipeline.

The compiler checks the following facts at different stages.

- A library signature query can inspect a concrete declaration. The query
  has no item to bind a generic input to.
- Eager calls, transform steps and static forwarders have an item type.
  For a generic function they can bind a single borrowed input to a plain
  value or `Data`. Its result can repeat that type or be a fixed scalar.
  An item of type `Data` uses the ordinary managed specialization.
- A static forwarder can receive a selector, a unique overload or a local
  capture. The callback may only carry the capture through consumers that
  can prove it stays local. Tests alternate same-signature callbacks so that
  accidental reuse of an earlier function changes the observed result.

Ambiguous overloads, generic views, optional parameters and multiple results
are outside this inference rule. A typed `fn` can express a different
contract when the existing ownership rules allow it. The compiler tests in
[compiler_unary_functions_test.odin](../../../tests/compiler_unary_functions_test.odin)
also cover a forwarder that tries to return a captured function.

## Recompile a consumer after an edit

The [application](app/main.kvist) uses a local `twice` alongside the
[imported generic function and overload group](rules/rules.kvist).
The six sums are `12 9 7 7 297 12`. Changing the generic function
changes only the first and last sums. Changing the integer overload
changes only the second. Replacing its input type with `f64` leaves
no match for `int`. The [integration verifier](../verify.py) checks the
diagnostic and restores the source. All edits preserve file size and
timestamp. Flat and packaged builds must agree with a cold compilation.
