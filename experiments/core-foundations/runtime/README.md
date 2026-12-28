# P69. Save a scalar when creating a function

This experiment imports [partial and constantly](../functions/functions.kvist)
with experimental extensions enabled. A simple local binding evaluates each
bound input once, left to right, including when no one calls the resulting
function. Each trip through a loop constructs a fresh binding.

```clojure
(import "../../functions" :refer [partial constantly])

(defn below? [limit: int x: int] -> bool (< x limit))

(defn score [limit: int weight: int xs: []int] -> int
  (let [keep? (partial below? limit)
        points (constantly (* weight 2))
        rule (comp (filter keep?) (map points))]
    (transduce rule + 0 xs)))
```

`(score 3 5 ([]int [1 2 3 4]))` returns 20. The first two items each
contribute 10. A later `set!` on the local used to create a function
cannot change that function. Calling `(points (read-item))` still runs
`read-item` once on each call, including cleanup of an owned Data result.

Use an unannotated local `let` binding. `partial` requires a named
procedure with a single scalar result and exactly one remaining input.
Each bound scalar must match its parameter. `constantly` accepts a
known numeric or boolean value. The same function can ignore different
input types at different calls. The compiler supplies the saved values
as ordinary parameters to non-escaping callbacks.

Call the function directly, supply it as a callback or save a transform
that uses it. Kvist rejects returning a captured function or assigning
it to a second variable. This also applies to a stored `fn` that calls
the captured function. Pass such a `fn` directly to a supported callback
parameter. Package-level `def` still requires numeric or boolean literals
for the bound arguments.

Kvist checks the bound arguments when constructing the rule. The
remaining input follows ordinary procedure call checking. For example,
Odin reports the type error in `(keep? true)` when the input must be
an integer. In a transform, Kvist can check the input against the
upstream item type before emitting Odin.

The [tests](main.kvist) record evaluation order with a mutable counter and
check that mutation and shadowing leave saved values intact. They exercise
direct calls, eager collections, saved and inline transforms, and a consumer
that accepts typed callbacks. The ignored argument to a constant function
still evaluates at each call.

## Measure allocations

The [score example](score/score.kvist) uses the relative import shown above.
The [Odin test driver](score/main.odin) calls it 10,000 times with four
integers, a weight of 5 and limits cycling from 2 through 5. Each group
of four calls adds 10, 20, 30 and 40. Both debug and optimized builds
must return a total of 250,000 with zero allocations through the default
and temporary allocators during scoring. This measures the scalar
example with a caller-provided slice. Collecting a new result or building
an input can allocate separately.

Run `python3 experiments/core-foundations/runtime/verify.py` from the repository
root, optionally adding `--compiler PATH` for an existing experimental build.
The verifier runs tracked debug and optimized tests, changes and restores an
imported procedure with the file size and timestamp held fixed, and checks
that a rejected REPL edit preserves the last working definition. Twelve
rejected programs cover capture types, arity and escapes.
