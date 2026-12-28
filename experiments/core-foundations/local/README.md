# P63. Compose a function in a lexical binding

A rule used in just one procedure can live next to its input. In this
experiment the library supplies `comp` and Kvist resolves the signatures
of the procedures visible at the binding.

```clojure
(import "../functions" :refer [comp])

(defn add [x: int] -> int (+ x 1))
(defn twice [x: int] -> int (* x 2))

(defn total [xs: []int] -> int
  (let [score (comp twice add)]
    (transduce (map score) + 0 xs)))
```

On `[1 2 3]` the three scores are 4, 6 and 8. The same local rule
works in `(score 2)`, `(map score xs)` and as an argument to a static
callback parameter. An equivalent handwritten calculation is
`(fn [x: int] -> int (twice (add x)))`. The [tests](main.kvist)
compare the two and check that the input expression runs once.

The compiler emits a local Odin procedure constant with a fresh name.
This matters for `(let [twice (comp twice add)] ...)`. The initializer
uses the outer `twice`. In the body, `twice` names the composition.
A later local with the same spelling cannot change a saved transform.

Use a simple unannotated `let` binding. Inputs to the composition must
be package procedures with explicit unary signatures, including imported
ones. A local variable or parameter shadowing an input is rejected. For
a dynamic scalar threshold, [bind a leading argument](../runtime/README.md)
with `partial`. For other captures use a typed `fn` directly in a
supported callback position.

Run `python3 experiments/core-foundations/local/verify.py` from the
repository root or pass `--compiler PATH` for an existing extensions
build. The [verifier](verify.py) checks memory tracking, a same-size
package edit with a restored timestamp, rejected REPL redefinition
and direct evaluation of a local rule using a retained procedure.
