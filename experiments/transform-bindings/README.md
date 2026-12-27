# Reusable transforms

The [billing example](../../examples/collections/reusable-transforms.kvist)
uses one rule to sum every paid order and to show recent payments. The
rule leaves the source, result type and stopping point to each caller.

```clojure
(def paid-totals (comp (filter paid?) (map order-total)))

(let [top (comp paid-totals (take (quota)))
      total (transduce top + 0 orders)
      payments (into [dynamic]int top orders)]
  (println total payments))
```

Here `quota` runs once when `top` is bound. Each consumer gets the same
limit and its own counter. Use `def` or `def-` for static configurations
and `let` for local inputs. Existing `(deftransform top (take (quota)))`
evaluates `quota` for each use. A transform name belongs in a transform
position such as `comp`, `transduce`, `into`, `arr.into!` or `for :transform`.
It cannot escape as a runtime value.

## Run the checks

From the repository root, run `python3 -B experiments/transform-bindings/verify.py`.
To reuse a local build, append `--compiler ./kvist`.

* [The main suite](main.kvist) tracks memory while testing captures,
  shadowing, repeated steps, eager calls and imports from [billing](billing/billing.kvist).
  Rebinding a captured scalar or managed `Data` leaves its earlier value
  in the pipeline. A captured pointer still refers to its original target.
  The scalar reduction checks for zero allocations across binding and two uses.
  A handwritten loop checks 3,360 combinations of input length, predicate
  threshold, offset and limit against all four consumers of a local rule.
* [Sampling](stride.kvist) checks that a computed stride runs once and
  each consumer restarts its countdown. The [push comparison](push/stride.kvist)
  checks results and exact reads for 3,600 combinations of length, stride
  and quota, including zero and negative values.
* [The verifier](verify.py) compares emitted Odin for an inline pipeline,
  `def` and `deftransform`. It replaces a transform in a live REPL and
  refines the new definition locally. It checks ordinary calls to a user-defined
  `comp` and makes sure it cannot shadow `comp` in a separate package.
  Finally it edits a copy of the imported package, changes an
  export to private, then restores it. Cached and clean builds must agree.
* [The push suite](push/main.kvist) uses a source implementing only
  `Reducible`. It counts pulls across repeated uses, zero demand and
  early termination with `reduced`. Only this suite requires experimental
  extensions.

```sh
work=$(mktemp -d)
export KVIST_ROOT="$PWD/src/kvist"
odin build src/cli/kvist -define:KVIST_EXPERIMENTAL_EXTENSIONS=true -out:"$work/kvist"
"$work/kvist" test experiments/transform-bindings/push/main.kvist --track-memory --ownership-audit
```

The [Odin matrix](../../scripts/test_odin_matrix.py) runs the example
and the main suite by default. Pass `--experimental` for the push suite. See the [collection architecture](../../docs/collection-architecture.md)
for the wider plan.
