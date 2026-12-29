# Checking installed function composition

The [ordinary program](main.kvist) computes a score, filters the inputs
and reuses the calculation in an eager map and a saved transform.
It prints `6 8 true 18`. A programmer can write this today.

```clojure
(defn score [n: int] -> int (twice (add n)))
(defn inside? [n: int] -> bool (and (positive? n) (small? n)))
(defn outside? [n: int] -> bool (not (inside? n)))
(def saved (comp (filter inside?) (map score)))
```

The [check](verify.py) stages the [installed core package](../../../src/kvist/core/functions.kvist)
and replaces just the three procedures in both builds.

```clojure
(import fun "kvist:core")
(def score (fun.comp twice add))
(def inside? (fun.every-pred positive? small?))
(def outside? (fun.complement inside?))
```

The saved step stays unchanged. Ordinary function composition runs
right to left. The transform visits `filter` before `map`. Referring
`comp` explicitly allows both uses in the same file.

```sh
kvist run experiments/core-foundations/installed-composition/main.kvist
python3 experiments/core-foundations/installed-composition/verify.py
```

The verifier builds both compilers by default. Use `--standard-compiler`
and `--compiler` to supply existing standard and extensions binaries.
It compares flat and package builds, follows `lookup` to the installed
file and changes `add` without changing the source length or timestamp.
Updating and restoring the operand must agree with cold compilation.
The [tracked tests](../composition/main.kvist) check single evaluation
and the order in which predicates stop.

The REPL check keeps a working procedure through a failed redefinition
and a later `comp` shadow. The [supported helpers](../../../docs/packages.md#composing-functions)
use named unary scalar functions. The wider [functions trial](../functions/functions.kvist)
still explores other shapes and compiler queries.
